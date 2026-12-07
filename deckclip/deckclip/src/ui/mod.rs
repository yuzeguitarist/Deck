//! Parts of the interface that several commands share.

mod answer;
mod field;
mod finder;
mod form;
mod list;
mod menu;

pub use answer::{approval_lines, spinner, tool_line, user_message, AnswerView, TICK};
pub use field::Field;
pub use finder::{choose_chat, choose_clip, Finder};
pub use form::{agree, wait, Form};
pub use list::{Entry, List};
pub use menu::{Choice, Menu};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use crate::term::{Line, Style};
use crate::text::Text;

/// Ctrl+C, which the terminal does not turn into a signal while deckclip draws.
pub fn is_interrupt(key: KeyEvent) -> bool {
    key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL)
}

/// A search field and the column of its cursor. `hint` is shown while it is empty.
fn search_line(query: &Field, hint: &Text, columns: usize) -> (Line, usize) {
    let mut line = Line::styled("⌕ ", Style::DIM);
    let (text, column) = query.shown(columns.saturating_sub(3), Style::PLAIN);
    if query.is_empty() {
        line.push(hint.get(), Style::DIM);
    }
    line.append(text);
    (line.truncated(columns), column + 2)
}
