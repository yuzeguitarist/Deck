//! The connection from deckclip to the Deck app.

pub mod auth;
pub mod client;
pub mod config;
pub mod error;
#[cfg(target_os = "macos")]
mod peer;
mod transport;

pub use client::{DeckClient, Exchange, Message};
pub use config::Config;
pub use error::DeckError;
