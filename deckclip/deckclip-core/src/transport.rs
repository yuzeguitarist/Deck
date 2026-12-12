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

const COMPACT_THRESHOLD: usize = 64 * 1024;
const MAX_RETAINED_BUFFER: usize = 64 * 1024;

pub struct Reader {
    stream: OwnedReadHalf,
    buffer: Vec<u8>,
    read_pos: usize,
    key: Option<FrameKey>,
}

pub struct Writer {
    stream: OwnedWriteHalf,
    frame_buf: Vec<u8>,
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
        buffer: Vec::with_capacity(4096),
        read_pos: 0,
        key: None,
    };
    let mut writer = Writer {
        stream: write,
        frame_buf: Vec::with_capacity(512),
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
    fn compact_if_needed(&mut self, needed_extra: usize) {
        if self.read_pos == 0 {
            return;
        }
        let unread = self.buffer.len() - self.read_pos;
        if unread == 0 {
            self.buffer.clear();
            self.read_pos = 0;
            if self.buffer.capacity() > MAX_RETAINED_BUFFER {
                self.buffer = Vec::with_capacity(4096);
            }
            return;
        }
        let spare = self.buffer.capacity() - self.buffer.len();
        if self.read_pos >= COMPACT_THRESHOLD || spare < needed_extra {
            self.buffer.copy_within(self.read_pos.., 0);
            self.buffer.truncate(unread);
            self.read_pos = 0;
        }
    }

    /// The next frame; `None` when Deck closed the connection.
    pub async fn next<T: DeserializeOwned>(&mut self) -> Result<Option<T>, DeckError> {
        let limit = if self.key.is_some() {
            MAX_FRAME_SIZE
        } else {
            MAX_HANDSHAKE_SIZE
        };
        loop {
            let unread = &self.buffer[self.read_pos..];
            if let Some(length) = codec::length(unread, limit)? {
                let frame_len = HEADER_SIZE + length;
                if unread.len() >= frame_len {
                    let frame =
                        &self.buffer[self.read_pos + HEADER_SIZE..self.read_pos + frame_len];
                    let body = match &mut self.key {
                        None => frame,
                        Some(key) => match frame.split_at_checked(MAC_SIZE) {
                            Some((mac, body)) if key.check(mac, body) => body,
                            _ => return Err(DeckError::Untrusted),
                        },
                    };
                    let message = serde_json::from_slice(body)?;
                    self.read_pos += frame_len;
                    if self.read_pos == self.buffer.len() {
                        self.buffer.clear();
                        self.read_pos = 0;
                        if self.buffer.capacity() > MAX_RETAINED_BUFFER {
                            self.buffer = Vec::with_capacity(4096);
                        }
                    } else if self.read_pos >= COMPACT_THRESHOLD
                        && self.read_pos * 2 >= self.buffer.len()
                    {
                        let remaining = self.buffer.len() - self.read_pos;
                        self.buffer.copy_within(self.read_pos.., 0);
                        self.buffer.truncate(remaining);
                        self.read_pos = 0;
                    }
                    return Ok(Some(message));
                }
                let missing = frame_len - unread.len();
                self.compact_if_needed(missing);
                self.buffer.reserve(missing);
            } else {
                self.compact_if_needed(256);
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
        let mac_len = if self.key.is_some() { MAC_SIZE } else { 0 };
        let prefix_len = HEADER_SIZE + mac_len;
        self.frame_buf.clear();
        self.frame_buf.resize(prefix_len, 0);
        serde_json::to_writer(&mut self.frame_buf, message)?;
        let payload_len = self.frame_buf.len() - HEADER_SIZE;
        let header = codec::header(payload_len, MAX_FRAME_SIZE)?;
        self.frame_buf[..HEADER_SIZE].copy_from_slice(&header);
        if let Some(key) = self.key.as_mut() {
            let mac = key.sign(&self.frame_buf[prefix_len..]);
            self.frame_buf[HEADER_SIZE..prefix_len].copy_from_slice(&mac);
        }
        let result = self
            .stream
            .write_all(&self.frame_buf)
            .await
            .map_err(|_| DeckError::Closed);
        if self.frame_buf.capacity() > MAX_RETAINED_BUFFER {
            self.frame_buf = Vec::with_capacity(512);
        }
        result
    }
}
