//! Drawing in the terminal.

mod color;
mod panel;
mod picture;
mod screen;
mod session;
mod style;
mod window;

use std::sync::OnceLock;

pub use color::{Color, Ground, Ink};
pub use panel::{keys_line, Panel, Place};
pub use picture::Picture;
pub use screen::{Cursor, Screen};
pub use session::{colors, Session, Theme};
pub use style::{harmless, width, Follows, Line, Style};

/// Whether the terminal opens links written with OSC 8. macOS's own Terminal shows their text only.
pub fn links_are_clickable() -> bool {
    static CLICKABLE: OnceLock<bool> = OnceLock::new();
    *CLICKABLE.get_or_init(|| {
        cfg!(test)
            || !matches!(
                std::env::var("TERM_PROGRAM").as_deref(),
                Ok("Apple_Terminal")
            )
    })
}
