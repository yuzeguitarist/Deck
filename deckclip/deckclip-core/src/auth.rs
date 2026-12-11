//! How deckclip and Deck prove to each other that they know the token Deck keeps in a file only its
//! owner can read. The token itself is never sent: each side signs both sides' nonces with it, and
//! every later frame is signed with a key made from all three.

use std::path::Path;

use hmac::{Hmac, Mac};
use sha2::Sha256;

use crate::error::DeckError;

type HmacSha256 = Hmac<Sha256>;

pub const NONCE_SIZE: usize = 32;
pub const MAC_SIZE: usize = 32;

const SERVER_PROOF: &[u8] = b"deck server 2";
const CLIENT_PROOF: &[u8] = b"deck client 2";
const SESSION: &[u8] = b"deck session 2";
const CLIENT_FRAMES: &[u8] = b"client to server";
const SERVER_FRAMES: &[u8] = b"server to client";

pub async fn read_token(path: &Path) -> Result<String, DeckError> {
    let unreadable = |source| DeckError::Token {
        path: path.to_path_buf(),
        source,
    };
    let token = tokio::fs::read_to_string(path).await.map_err(unreadable)?;
    let token = token.trim();
    if token.is_empty() {
        return Err(unreadable(std::io::ErrorKind::UnexpectedEof.into()));
    }
    Ok(token.to_string())
}

/// What both sides know once the nonces are exchanged.
pub struct Handshake {
    token_mac: HmacSha256,
    nonces: [u8; NONCE_SIZE * 2],
}

impl Handshake {
    pub fn new(token: &str, client: &[u8; NONCE_SIZE], server: &[u8; NONCE_SIZE]) -> Self {
        let mut nonces = [0; NONCE_SIZE * 2];
        nonces[..NONCE_SIZE].copy_from_slice(client);
        nonces[NONCE_SIZE..].copy_from_slice(server);
        let token_mac =
            HmacSha256::new_from_slice(token.as_bytes()).expect("HMAC takes keys of any length");
        Self { token_mac, nonces }
    }

    fn keyed_token(&self, label: &[u8]) -> HmacSha256 {
        let mut mac = self.token_mac.clone();
        mac.update(label);
        mac.update(&self.nonces);
        mac
    }

    /// Whether `proof` was made by something that knows the token: Deck.
    pub fn server_is_genuine(&self, proof: &[u8]) -> bool {
        self.keyed_token(SERVER_PROOF).verify_slice(proof).is_ok()
    }

    /// What proves deckclip to Deck.
    pub fn client_proof(&self) -> [u8; MAC_SIZE] {
        self.keyed_token(CLIENT_PROOF)
            .finalize()
            .into_bytes()
            .into()
    }

    /// The keys of the frames deckclip sends and of the ones it receives.
    pub fn frame_keys(&self) -> (FrameKey, FrameKey) {
        let session: [u8; MAC_SIZE] = self.keyed_token(SESSION).finalize().into_bytes().into();
        let session_mac =
            HmacSha256::new_from_slice(&session).expect("HMAC takes keys of any length");
        let derive = |label: &[u8]| -> [u8; MAC_SIZE] {
            let mut mac = session_mac.clone();
            mac.update(label);
            mac.finalize().into_bytes().into()
        };
        (
            FrameKey::new(derive(CLIENT_FRAMES)),
            FrameKey::new(derive(SERVER_FRAMES)),
        )
    }

    #[cfg(test)]
    pub fn proof_of_server(&self) -> [u8; MAC_SIZE] {
        self.keyed_token(SERVER_PROOF)
            .finalize()
            .into_bytes()
            .into()
    }
}

/// Signs or checks one direction's frames. Each frame counts up, so none can be repeated, dropped
/// or swapped without the next check failing.
pub struct FrameKey {
    mac_template: HmacSha256,
    count: u64,
}

impl FrameKey {
    fn new(key: [u8; MAC_SIZE]) -> Self {
        let mac_template =
            HmacSha256::new_from_slice(&key).expect("HMAC takes keys of any length");
        Self {
            mac_template,
            count: 0,
        }
    }

    #[inline]
    fn keyed_frame(&self, body: &[u8]) -> HmacSha256 {
        let mut mac = self.mac_template.clone();
        mac.update(&self.count.to_be_bytes());
        mac.update(body);
        mac
    }

    pub fn sign(&mut self, body: &[u8]) -> [u8; MAC_SIZE] {
        let mac = self.keyed_frame(body).finalize().into_bytes().into();
        self.count += 1;
        mac
    }

    pub fn check(&mut self, mac: &[u8], body: &[u8]) -> bool {
        let genuine = self.keyed_frame(body).verify_slice(mac).is_ok();
        self.count += 1;
        genuine
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    /// The same file checks the Swift side.
    const VECTOR: &str = include_str!("../../../DeckTests/Unit/CLI/Fixtures/handshake.json");

    #[derive(Deserialize)]
    struct Vector {
        shared: String,
        client_nonce: String,
        server_nonce: String,
        server_proof: String,
        client_proof: String,
        bodies: Vec<String>,
        client_macs: Vec<String>,
        server_macs: Vec<String>,
    }

    fn nonce(hex: &str) -> [u8; NONCE_SIZE] {
        hex::decode(hex).unwrap().try_into().unwrap()
    }

    #[test]
    fn matches_the_vector_shared_with_the_app() {
        let vector: Vector = serde_json::from_str(VECTOR).unwrap();
        let handshake = Handshake::new(
            &vector.shared,
            &nonce(&vector.client_nonce),
            &nonce(&vector.server_nonce),
        );
        assert_eq!(
            hex::encode(handshake.proof_of_server()),
            vector.server_proof
        );
        assert_eq!(hex::encode(handshake.client_proof()), vector.client_proof);
        let (mut client, mut server) = handshake.frame_keys();
        for (index, body) in vector.bodies.iter().enumerate() {
            let body = body.as_bytes();
            assert_eq!(hex::encode(client.sign(body)), vector.client_macs[index]);
            assert_eq!(hex::encode(server.sign(body)), vector.server_macs[index]);
        }
    }

    fn handshake() -> Handshake {
        Handshake::new("token", &[1; NONCE_SIZE], &[2; NONCE_SIZE])
    }

    #[test]
    fn only_the_token_proves_the_server() {
        let proof = handshake().proof_of_server();
        assert!(handshake().server_is_genuine(&proof));
        let other = Handshake::new("other", &[1; NONCE_SIZE], &[2; NONCE_SIZE]);
        assert!(!other.server_is_genuine(&proof));
        // Deck's proof cannot be sent back as deckclip's.
        assert_ne!(proof, handshake().client_proof());
    }

    #[test]
    fn frames_cannot_be_repeated_reordered_or_changed() {
        let (mut sender, _) = handshake().frame_keys();
        let first = sender.sign(b"first");
        let second = sender.sign(b"second");

        let (mut receiver, _) = handshake().frame_keys();
        assert!(receiver.check(&first, b"first"));
        assert!(receiver.check(&second, b"second"));
        assert!(!receiver.check(&second, b"second"), "repeated");

        let (mut receiver, _) = handshake().frame_keys();
        assert!(!receiver.check(&second, b"second"), "out of order");

        let (mut receiver, _) = handshake().frame_keys();
        assert!(!receiver.check(&first, b"First"), "changed");
    }
}
