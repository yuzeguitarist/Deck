//! What deckclip and Deck say to each other over Deck's local socket.

pub mod codec;
pub mod message;

pub use message::*;

/// The protocol version both sides speak. deckclip ships inside Deck, so there is only one.
pub const PROTOCOL_VERSION: u32 = 2;
