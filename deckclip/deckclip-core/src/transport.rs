//! Frames over Deck's socket, each signed once the handshake is done.

use std::path::Path;

use deckclip_protocol::codec::{self, HEADER_SIZE, MAX_FRAME_SIZE, MAX_HANDSHAKE_SIZE};
use deckclip_protocol::{Hello, Proof, Reply, Welcome, PROTOCOL_VERSION};
use serde::de::DeserializeOwned;
use serde::Serialize;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::unix::{OwnedReadHalf, OwnedWriteHalf};
use tokio::net::UnixStream;

use crate::auth::{FrameKey, Handshake, MAC_SIZE, NONCE_SIZE};
use crate::error::DeckError;

pub struct Reader {
    stream: OwnedReadHalf,
    buffer: Vec<u8>,
    key: Option<FrameKey>,
}

pub struct Writer {
    stream: OwnedWriteHalf,
    key: Option<FrameKey>,
}

/// Connects to the socket at `path`, checks that Deck is behind it and proves deckclip to it.
pub async fn connect(path: &Path, token: &str) -> Result<(Reader, Writer), DeckError> {
    let stream = UnixStream::connect(path).await.map_err(|error| {
        tracing::debug!("cannot connect to {}: {error}", path.display());
        DeckError::NotRunning
    })?;
    #[cfg(target_os = "macos")]
    if !crate::peer::is_deck(&stream) {
        return Err(DeckError::Untrusted);
    }
    let (read, write) = stream.into_split();
    let mut reader = Reader {
        stream: read,
        buffer: Vec::new(),
        key: None,
    };
    let mut writer = Writer {
        stream: write,
        key: None,
    };

    let client: [u8; NONCE_SIZE] = rand::random();
    writer
        .send(&Hello {
            v: PROTOCOL_VERSION,
            nonce: hex::encode(client),
        })
        .await?;
    let welcome: Welcome = reader.next().await?.ok_or(DeckError::Untrusted)?;
    let server: [u8; NONCE_SIZE] = hex::decode(&welcome.nonce)
        .ok()
        .and_then(|nonce| nonce.try_into().ok())
        .ok_or(DeckError::Untrusted)?;
    let handshake = Handshake::new(token, &client, &server);
    if welcome.v != PROTOCOL_VERSION
        || !hex::decode(&welcome.proof).is_ok_and(|proof| handshake.server_is_genuine(&proof))
    {
        return Err(DeckError::Untrusted);
    }
    writer
        .send(&Proof {
            proof: hex::encode(handshake.client_proof()),
        })
        .await?;
    let (outgoing, incoming) = handshake.frame_keys();
    writer.key = Some(outgoing);
    reader.key = Some(incoming);
    // Deck confirms, or hangs up on a proof that is wrong.
    reader.next::<Reply>().await?.ok_or(DeckError::Untrusted)?;
    tracing::debug!("connected to Deck {}", welcome.app);
    Ok((reader, writer))
}

impl Reader {
    /// The next frame; `None` when Deck closed the connection.
    pub async fn next<T: DeserializeOwned>(&mut self) -> Result<Option<T>, DeckError> {
        let limit = if self.key.is_some() {
            MAX_FRAME_SIZE
        } else {
            MAX_HANDSHAKE_SIZE
        };
        loop {
            if let Some(length) = codec::length(&self.buffer, limit)? {
                let end = HEADER_SIZE + length;
                if self.buffer.len() >= end {
                    let frame = &self.buffer[HEADER_SIZE..end];
                    let body = match &mut self.key {
                        None => frame,
                        Some(key) => match frame.split_at_checked(MAC_SIZE) {
                            Some((mac, body)) if key.check(mac, body) => body,
                            _ => return Err(DeckError::Untrusted),
                        },
                    };
                    let message = serde_json::from_slice(body)?;
                    self.buffer.drain(..end);
                    return Ok(Some(message));
                }
                self.buffer.reserve(end - self.buffer.len());
            }
            match self.stream.read_buf(&mut self.buffer).await {
                Ok(0) | Err(_) => return Ok(None),
                Ok(_) => {}
            }
        }
    }
}

impl Writer {
    pub async fn send<T: Serialize>(&mut self, message: &T) -> Result<(), DeckError> {
        let body = serde_json::to_vec(message)?;
        let mac = self.key.as_mut().map(|key| key.sign(&body));
        let mac = mac.as_ref().map_or(&[][..], |mac| &mac[..]);
        let mut frame = Vec::with_capacity(HEADER_SIZE + mac.len() + body.len());
        frame.extend(codec::header(mac.len() + body.len(), MAX_FRAME_SIZE)?);
        frame.extend(mac);
        frame.extend(body);
        self.stream
            .write_all(&frame)
            .await
            .map_err(|_| DeckError::Closed)
    }
}
