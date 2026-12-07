use std::path::PathBuf;

use deckclip_protocol::codec::CodecError;
use thiserror::Error;

/// Why deckclip could not do something with Deck. The command line words these for people.
#[derive(Debug, Error)]
pub enum DeckError {
    #[error("Deck is not running, or its command line is turned off")]
    NotRunning,

    #[error("cannot read the token Deck shares with deckclip at {path}: {source}")]
    Token {
        path: PathBuf,
        source: std::io::Error,
    },

    /// Deck hung up on the handshake, or did not prove that it is Deck.
    #[error("Deck and deckclip did not recognise each other")]
    Untrusted,

    #[error("Deck closed the connection")]
    Closed,

    #[error("Deck did not answer in time")]
    Timeout,

    #[error("Deck sent something deckclip does not understand: {0}")]
    Protocol(String),

    /// Deck understood the request and refused it. The message is in the person's language.
    #[error("{message}")]
    Refused { code: String, message: String },
}

impl DeckError {
    /// A word for the reason, for scripts and for callers that treat some of them differently.
    pub fn code(&self) -> &str {
        match self {
            DeckError::NotRunning => "NOT_RUNNING",
            DeckError::Token { .. } | DeckError::Untrusted => "UNTRUSTED",
            DeckError::Closed => "CLOSED",
            DeckError::Timeout => "TIMEOUT",
            DeckError::Protocol(_) => "PROTOCOL",
            DeckError::Refused { code, .. } => code,
        }
    }
}

impl From<CodecError> for DeckError {
    fn from(error: CodecError) -> Self {
        DeckError::Protocol(error.to_string())
    }
}

impl From<serde_json::Error> for DeckError {
    fn from(error: serde_json::Error) -> Self {
        DeckError::Protocol(error.to_string())
    }
}
