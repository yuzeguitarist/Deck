use std::path::PathBuf;

/// Where Deck listens, and where it keeps the token it shares with deckclip.
#[derive(Debug, Clone)]
pub struct Config {
    pub socket_path: PathBuf,
    pub token_path: PathBuf,
}

impl Config {
    /// Deck's own paths, or the ones Deck gave an agent it started.
    pub fn from_environment() -> Self {
        let support = app_support_dir();
        let path = |variable: &str, name: &str| {
            std::env::var_os(variable).map_or_else(|| support.join(name), PathBuf::from)
        };
        Self {
            socket_path: path("DECKCLIP_SOCKET", "deckclip.sock"),
            token_path: path("DECKCLIP_TOKEN", "deckclip_token"),
        }
    }
}

/// Deck's Application Support folder.
pub fn app_support_dir() -> PathBuf {
    match dirs::home_dir() {
        Some(home) => home.join("Library/Application Support/Deck"),
        None => std::env::temp_dir().join("Deck"),
    }
}
