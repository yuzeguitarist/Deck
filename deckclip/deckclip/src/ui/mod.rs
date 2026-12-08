//! Parts of the interface that several commands share.

mod answer;
mod field;
mod finder;
mod form;
mod glow;
mod list;
pub mod logo;
mod menu;

pub use answer::{approval_lines, duration, preview_lines, tool_line, user_message, AnswerView};
pub use field::{word_at, Field};
pub use finder::{choose_chat, choose_clip, Finder};
pub use form::{agree, wait, Form};
pub use glow::{drop, glowing, FRAME};
pub use list::{scroll_bar, Entry, List};
pub use menu::{Choice, Menu, Step};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};

use crate::term::{Line, Place, Style};
use crate::text::Text;

/// Ctrl+C, which the terminal does not turn into a signal while deckclip draws.
pub fn is_interrupt(key: KeyEvent) -> bool {
    key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL)
}

/// What the mouse did to the list of a dialog.
enum Pointed {
    Nothing,
    Chosen,
    /// A click beside the dialog, which closes it.
    Outside,
}

/// Passes the mouse on to a list that begins `above` rows below the first line of a dialog.
fn point_at<T>(list: &mut List<T>, place: Place, above: usize, mouse: MouseEvent) -> Pointed {
    let (row, column) = (mouse.row.into(), mouse.column.into());
    let inside = place.find(row, column);
    let row_in_list = inside.and_then(|(row, _)| row.checked_sub(above));
    match mouse.kind {
        MouseEventKind::Moved => {
            row_in_list.map(|row| list.point(row));
        }
        MouseEventKind::Down(MouseButton::Left) => {
            if row_in_list.is_some_and(|row| list.point(row)) {
                return Pointed::Chosen;
            }
            if !place.is_around(row, column) {
                return Pointed::Outside;
            }
        }
        MouseEventKind::ScrollDown => list.scroll(true),
        MouseEventKind::ScrollUp => list.scroll(false),
        _ => {}
    }
    Pointed::Nothing
}

/// A search field and the column of its cursor. `hint` is shown while it is empty.
fn search_line(query: &Field, hint: &Text, columns: usize) -> (Line, usize) {
    const BEFORE: usize = 2;
    let mut line = Line::from(" ".repeat(BEFORE));
    let (text, column) = query.shown(columns.saturating_sub(2 * BEFORE), Style::PLAIN);
    if query.is_empty() {
        line.push(hint.get(), Style::DIM);
    }
    line.append(text);
    (line.truncated(columns), column + BEFORE)
}
