//! Requests to Deck over one connection. Several can run at once; a request is answered by any
//! number of events and then one result.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use deckclip_protocol::{cmd, Reply, Request};
use serde_json::{json, Value};
use tokio::sync::mpsc::{self, UnboundedReceiver, UnboundedSender};
use tokio::time::timeout;

use crate::auth;
use crate::config::Config;
use crate::error::DeckError;
use crate::transport::{self, Reader, Writer};

/// How long Deck may take for requests that need neither a model nor a person.
const USUAL_PATIENCE: Duration = Duration::from_secs(60);
const CONNECT_PATIENCE: Duration = Duration::from_secs(10);

/// A connection to Deck, made on the first request. Clones share it.
#[derive(Clone)]
pub struct DeckClient {
    config: Arc<Config>,
    link: Arc<tokio::sync::Mutex<Option<Link>>>,
}

/// What Deck sends back for a request.
#[derive(Debug)]
pub enum Message {
    Event {
        name: String,
        data: Value,
    },
    /// The last message.
    Result(Value),
}

/// A request being answered. Dropping it tells Deck to stop working on it.
pub struct Exchange {
    id: u64,
    replies: UnboundedReceiver<Reply>,
    link: Link,
    finished: bool,
}

#[derive(Clone)]
struct Link {
    outgoing: UnboundedSender<Request>,
    waiting: Arc<Waiting>,
}

#[derive(Default)]
struct Waiting {
    next_id: AtomicU64,
    /// Where each request's replies go; `None` once the connection is gone.
    replies: Mutex<Option<HashMap<u64, UnboundedSender<Reply>>>>,
}

impl DeckClient {
    pub fn new(config: Config) -> Self {
        Self {
            config: Arc::new(config),
            link: Arc::default(),
        }
    }

    /// Runs `command` and returns its result, for requests Deck answers on its own.
    pub async fn request(&self, command: &str, args: Value) -> Result<Value, DeckError> {
        timeout(USUAL_PATIENCE, self.request_patiently(command, args))
            .await
            .map_err(|_| DeckError::Timeout)?
    }

    /// Runs `command` however long it takes: a model answers it, or a person.
    pub async fn request_patiently(&self, command: &str, args: Value) -> Result<Value, DeckError> {
        let mut exchange = self.open(command, args).await?;
        loop {
            if let Message::Result(data) = exchange.next().await? {
                return Ok(data);
            }
        }
    }

    /// Starts `command` and hands over its replies as they come.
    pub async fn open(&self, command: &str, args: Value) -> Result<Exchange, DeckError> {
        let link = self.link().await?;
        link.send(command, args).ok_or(DeckError::Closed)
    }

    /// The connection, made anew when there is none or the last one ended.
    async fn link(&self) -> Result<Link, DeckError> {
        let mut current = self.link.lock().await;
        if let Some(link) = current.as_ref().filter(|link| link.waiting.is_connected()) {
            return Ok(link.clone());
        }
        let connect = async {
            let token = auth::read_token(&self.config.token_path).await;
            // Without Deck there may be no token either; a missing Deck is the more useful answer.
            let token = match token {
                Err(_) if !self.config.socket_path.exists() => return Err(DeckError::NotRunning),
                other => other?,
            };
            transport::connect(&self.config.socket_path, &token).await
        };
        let (reader, writer) = timeout(CONNECT_PATIENCE, connect)
            .await
            .map_err(|_| DeckError::Timeout)??;
        let link = Link::start(reader, writer);
        *current = Some(link.clone());
        Ok(link)
    }
}

impl Link {
    fn start(mut reader: Reader, mut writer: Writer) -> Self {
        let (outgoing, mut requests) = mpsc::unbounded_channel::<Request>();
        let waiting = Arc::new(Waiting {
            replies: Mutex::new(Some(HashMap::new())),
            ..Waiting::default()
        });
        tokio::spawn(async move {
            while let Some(request) = requests.recv().await {
                if let Err(error) = writer.send(&request).await {
                    tracing::debug!("cannot send to Deck: {error}");
                    break;
                }
            }
        });
        let routes = waiting.clone();
        tokio::spawn(async move {
            loop {
                match reader.next::<Reply>().await {
                    Ok(Some(reply)) => routes.deliver(reply),
                    Ok(None) => break,
                    Err(error) => {
                        tracing::warn!("connection to Deck lost: {error}");
                        break;
                    }
                }
            }
            routes.disconnect();
        });
        Self { outgoing, waiting }
    }

    fn send(&self, command: &str, args: Value) -> Option<Exchange> {
        let id = self.waiting.next_id.fetch_add(1, Ordering::Relaxed) + 1;
        let replies = self.waiting.expect(id)?;
        let request = Request {
            id,
            cmd: command.to_string(),
            args,
        };
        self.outgoing.send(request).ok()?;
        Some(Exchange {
            id,
            replies,
            link: self.clone(),
            finished: false,
        })
    }
}

impl Waiting {
    fn is_connected(&self) -> bool {
        self.replies.lock().unwrap().is_some()
    }

    fn expect(&self, id: u64) -> Option<UnboundedReceiver<Reply>> {
        let (sender, receiver) = mpsc::unbounded_channel();
        self.replies.lock().unwrap().as_mut()?.insert(id, sender);
        Some(receiver)
    }

    fn deliver(&self, reply: Reply) {
        let mut replies = self.replies.lock().unwrap();
        let Some(replies) = replies.as_mut() else {
            return;
        };
        let id = reply.id;
        let is_result = reply.event.is_none();
        if let Some(sender) = replies.get(&id) {
            let _ = sender.send(reply);
        }
        if is_result {
            replies.remove(&id);
        }
    }

    fn forget(&self, id: u64) {
        if let Some(replies) = self.replies.lock().unwrap().as_mut() {
            replies.remove(&id);
        }
    }

    fn disconnect(&self) {
        *self.replies.lock().unwrap() = None;
    }
}

impl Exchange {
    /// The next message. After the result there is none.
    pub async fn next(&mut self) -> Result<Message, DeckError> {
        let reply = self.replies.recv().await.ok_or(DeckError::Closed)?;
        if let Some(name) = reply.event {
            return Ok(Message::Event {
                name,
                data: reply.data,
            });
        }
        self.finished = true;
        match reply.error {
            None => Ok(Message::Result(reply.data)),
            Some(error) => Err(DeckError::Refused {
                code: error.code,
                message: error.message,
            }),
        }
    }
}

impl Drop for Exchange {
    fn drop(&mut self) {
        if self.finished {
            return;
        }
        self.link.waiting.forget(self.id);
        // The answer to this one goes to no one.
        let _ = self.link.outgoing.send(Request {
            id: 0,
            cmd: cmd::CANCEL.to_string(),
            args: json!({ "id": self.id }),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::{FrameKey, Handshake, MAC_SIZE, NONCE_SIZE};
    use deckclip_protocol::codec::{self, HEADER_SIZE, MAX_FRAME_SIZE};
    use std::path::PathBuf;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{UnixListener, UnixStream};

    /// Deck's side of the connection, as far as these tests need it.
    struct StandIn {
        stream: UnixStream,
        incoming: FrameKey,
        outgoing: FrameKey,
    }

    async fn read_frame(stream: &mut UnixStream) -> Vec<u8> {
        let mut header = [0; HEADER_SIZE];
        stream.read_exact(&mut header).await.unwrap();
        let length = codec::length(&header, MAX_FRAME_SIZE).unwrap().unwrap();
        let mut body = vec![0; length];
        stream.read_exact(&mut body).await.unwrap();
        body
    }

    async fn write_frame(stream: &mut UnixStream, parts: &[&[u8]]) {
        let length = parts.iter().map(|part| part.len()).sum();
        let header = codec::header(length, MAX_FRAME_SIZE).unwrap();
        stream.write_all(&header).await.unwrap();
        for part in parts {
            stream.write_all(part).await.unwrap();
        }
    }

    impl StandIn {
        async fn accept(listener: &UnixListener, token: &str) -> Self {
            let (mut stream, _) = listener.accept().await.unwrap();
            let hello: Value = serde_json::from_slice(&read_frame(&mut stream).await).unwrap();
            let client: [u8; NONCE_SIZE] = hex::decode(hello["nonce"].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap();
            let server = [7; NONCE_SIZE];
            let handshake = Handshake::new(token, &client, &server);
            let welcome = json!({
                "v": 2, "nonce": hex::encode(server), "app": "test",
                "proof": hex::encode(handshake.proof_of_server()),
            });
            write_frame(&mut stream, &[welcome.to_string().as_bytes()]).await;
            let proof: Value = serde_json::from_slice(&read_frame(&mut stream).await).unwrap();
            assert_eq!(proof["proof"], hex::encode(handshake.client_proof()));
            let (incoming, outgoing) = handshake.frame_keys();
            let mut deck = Self {
                stream,
                incoming,
                outgoing,
            };
            deck.send(json!({ "id": 0, "ok": true })).await;
            deck
        }

        async fn receive(&mut self) -> Value {
            let frame = read_frame(&mut self.stream).await;
            let (mac, body) = frame.split_at(MAC_SIZE);
            assert!(self.incoming.check(mac, body));
            serde_json::from_slice(body).unwrap()
        }

        async fn send(&mut self, reply: Value) {
            let body = reply.to_string().into_bytes();
            let mac = self.outgoing.sign(&body);
            write_frame(&mut self.stream, &[&mac, &body]).await;
        }
    }

    struct Folder(PathBuf);

    impl Folder {
        fn new(name: &str) -> Self {
            let path = std::env::temp_dir().join(format!("deckclip-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&path);
            std::fs::create_dir_all(&path).unwrap();
            std::fs::write(path.join("token"), "secret\n").unwrap();
            Self(path)
        }

        fn listen(&self) -> UnixListener {
            UnixListener::bind(self.0.join("sock")).unwrap()
        }

        fn client(&self) -> DeckClient {
            DeckClient::new(Config {
                socket_path: self.0.join("sock"),
                token_path: self.0.join("token"),
            })
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[tokio::test]
    async fn replies_find_their_request_whatever_their_order() {
        let folder = Folder::new("order");
        let listener = folder.listen();
        let client = folder.client();
        let deck = tokio::spawn(async move {
            let mut deck = StandIn::accept(&listener, "secret").await;
            let (first, second) = (deck.receive().await, deck.receive().await);
            for request in [second, first] {
                let reply = json!({ "id": request["id"], "ok": true, "data": request["cmd"] });
                deck.send(reply).await;
            }
        });
        let (one, two) = tokio::join!(
            client.request("one", json!({})),
            client.request("two", json!({}))
        );
        assert_eq!(one.unwrap(), "one");
        assert_eq!(two.unwrap(), "two");
        deck.await.unwrap();
    }

    #[tokio::test]
    async fn events_come_before_the_result_and_refusals_are_errors() {
        let folder = Folder::new("events");
        let listener = folder.listen();
        let client = folder.client();
        let deck = tokio::spawn(async move {
            let mut deck = StandIn::accept(&listener, "secret").await;
            let id = deck.receive().await["id"].clone();
            deck.send(json!({ "id": id, "event": "text", "data": "Hel" }))
                .await;
            deck.send(json!({ "id": id, "event": "text", "data": "lo" }))
                .await;
            let error = json!({ "code": "GONE", "message": "No such chat" });
            deck.send(json!({ "id": id, "ok": false, "error": error }))
                .await;
        });
        let mut exchange = client.open("chat.send", json!({})).await.unwrap();
        let mut text = String::new();
        let error = loop {
            match exchange.next().await {
                Ok(Message::Event { data, .. }) => text += data.as_str().unwrap(),
                Ok(Message::Result(_)) => panic!("refused requests have no result"),
                Err(error) => break error,
            }
        };
        assert_eq!(text, "Hello");
        assert_eq!(error.code(), "GONE");
        deck.await.unwrap();
    }

    #[tokio::test]
    async fn dropping_a_request_cancels_it() {
        let folder = Folder::new("drop");
        let listener = folder.listen();
        let client = folder.client();
        let deck = tokio::spawn(async move {
            let mut deck = StandIn::accept(&listener, "secret").await;
            let id = deck.receive().await["id"].clone();
            let next = deck.receive().await;
            assert_eq!(next["cmd"], cmd::CANCEL);
            assert_eq!(next["args"]["id"], id);
        });
        drop(client.open("clipboard.watch", json!({})).await.unwrap());
        deck.await.unwrap();
    }

    #[tokio::test]
    async fn something_else_at_the_socket_is_not_trusted() {
        let folder = Folder::new("fake");
        let listener = folder.listen();
        let client = folder.client();
        let fake = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            read_frame(&mut stream).await;
            let welcome = json!({ "v": 2, "nonce": "00".repeat(32), "proof": "00".repeat(32) });
            write_frame(&mut stream, &[welcome.to_string().as_bytes()]).await;
            // deckclip hangs up without proving itself or sending the request.
            let mut rest = Vec::new();
            stream.read_to_end(&mut rest).await.unwrap();
            assert!(rest.is_empty());
        });
        let error = client
            .request("ai.save_key", json!({ "key": "sk-secret" }))
            .await
            .unwrap_err();
        assert!(matches!(error, DeckError::Untrusted), "{error:?}");
        fake.await.unwrap();
    }

    #[tokio::test]
    async fn a_new_connection_replaces_one_that_ended() {
        let folder = Folder::new("again");
        let listener = folder.listen();
        let client = folder.client();
        let deck = tokio::spawn(async move {
            for _ in 0..2 {
                let mut deck = StandIn::accept(&listener, "secret").await;
                let id = deck.receive().await["id"].clone();
                deck.send(json!({ "id": id, "ok": true })).await;
            }
        });
        client.request("health", json!({})).await.unwrap();
        // Deck closed the first connection; wait until deckclip has noticed.
        while client
            .link
            .lock()
            .await
            .as_ref()
            .unwrap()
            .waiting
            .is_connected()
        {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        client.request("health", json!({})).await.unwrap();
        deck.await.unwrap();
    }

    #[tokio::test]
    async fn a_missing_deck_is_told_from_a_missing_token() {
        let folder = Folder::new("missing");
        std::fs::remove_file(folder.0.join("token")).unwrap();
        let client = folder.client();
        let error = client.request("health", json!({})).await.unwrap_err();
        assert!(matches!(error, DeckError::NotRunning), "{error:?}");
        let _listener = folder.listen();
        let error = client.request("health", json!({})).await.unwrap_err();
        assert!(matches!(error, DeckError::Token { .. }), "{error:?}");
    }
}
