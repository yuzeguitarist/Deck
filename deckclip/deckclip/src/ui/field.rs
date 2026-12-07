//! Text being typed, with the keys people know from their shell.

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use unicode_segmentation::UnicodeSegmentation;

use crate::term::{width, Line, Style};

#[derive(Default, Clone)]
pub struct Field {
    text: String,
    /// A byte offset, always between two characters as people see them.
    cursor: usize,
    /// What was last deleted by the word or line, for ctrl+y.
    deleted: String,
    has_lines: bool,
    /// Shows dots, for keys and passwords.
    is_hidden: bool,
}

impl Field {
    pub fn hidden() -> Self {
        Self {
            is_hidden: true,
            ..Self::default()
        }
    }

    /// A field that can have several lines.
    pub fn with_lines() -> Self {
        Self {
            has_lines: true,
            ..Self::default()
        }
    }

    pub fn with(text: &str) -> Self {
        let mut field = Self::default();
        field.insert(text);
        field
    }

    pub fn text(&self) -> &str {
        &self.text
    }

    pub fn is_empty(&self) -> bool {
        self.text.is_empty()
    }

    pub fn cursor(&self) -> usize {
        self.cursor
    }

    pub fn move_to(&mut self, offset: usize) {
        self.cursor = offset;
    }

    pub fn set(&mut self, text: &str) {
        self.text = text.to_string();
        self.cursor = text.len();
    }

    /// Adds text at the cursor. In a field of one line a line break is a space.
    pub fn insert(&mut self, text: &str) {
        let mut text = text.replace("\r\n", "\n").replace('\r', "\n");
        if !self.has_lines {
            text = text.trim_matches('\n').replace('\n', " ");
        }
        self.text.insert_str(self.cursor, &text);
        self.cursor += text.len();
    }

    /// Deletes from `start` to the cursor.
    pub fn delete_back_to(&mut self, start: usize) {
        self.text.drain(start..self.cursor);
        self.cursor = start;
    }

    /// Handles the keys every text field has; false for others.
    pub fn press(&mut self, key: KeyEvent) -> bool {
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        let alt = key.modifiers.contains(KeyModifiers::ALT);
        match key.code {
            KeyCode::Char('a') if control => self.cursor = self.line_start(),
            KeyCode::Char('e') if control => self.cursor = self.line_end(),
            KeyCode::Char('b') if control => self.cursor = self.before(),
            KeyCode::Char('f') if control => self.cursor = self.after(),
            KeyCode::Char('h') if control => self.delete_back_to(self.before()),
            KeyCode::Char('d') if control => self.delete_next(),
            KeyCode::Char('u') if control => self.cut(self.line_start(), self.cursor),
            KeyCode::Char('k') if control => self.cut(self.cursor, self.line_end()),
            KeyCode::Char('w') if control => self.cut(self.word_before(), self.cursor),
            KeyCode::Char('y') if control => self.insert(&self.deleted.clone()),
            KeyCode::Char('b') if alt => self.cursor = self.word_before(),
            KeyCode::Char('f') if alt => self.cursor = self.word_after(),
            KeyCode::Char('d') if alt => self.cut(self.cursor, self.word_after()),
            KeyCode::Backspace if alt || control => self.cut(self.word_before(), self.cursor),
            KeyCode::Backspace => self.delete_back_to(self.before()),
            KeyCode::Delete => self.delete_next(),
            KeyCode::Left if alt || control => self.cursor = self.word_before(),
            KeyCode::Right if alt || control => self.cursor = self.word_after(),
            KeyCode::Left => self.cursor = self.before(),
            KeyCode::Right => self.cursor = self.after(),
            KeyCode::Home => self.cursor = self.line_start(),
            KeyCode::End => self.cursor = self.line_end(),
            KeyCode::Char(c) if !control && !alt => {
                self.text.insert(self.cursor, c);
                self.cursor += c.len_utf8();
            }
            _ => return false,
        }
        true
    }

    /// The field in `room` cells, moved so that the cursor is visible, and the cursor's column.
    pub fn shown(&self, room: usize, style: Style) -> (Line, usize) {
        let shown = |text: &str| {
            if self.is_hidden {
                "•".repeat(text.graphemes(true).count())
            } else {
                text.to_string()
            }
        };
        let before = shown(&self.text[..self.cursor]);
        let mut start = 0;
        let mut column = width(&before);
        for (at, cluster) in before.grapheme_indices(true) {
            if column < room {
                break;
            }
            column -= width(cluster);
            start = at + cluster.len();
        }
        let text = before[start..].to_string() + &shown(&self.text[self.cursor..]);
        (Line::styled(text, style).truncated(room), column)
    }

    fn cut(&mut self, start: usize, end: usize) {
        if start < end {
            self.deleted = self.text.drain(start..end).collect();
            self.cursor = start;
        } else if start > 0 && end == start && self.text[..start].ends_with('\n') {
            // Nothing left on this line; the line break before it is next.
            self.delete_back_to(start - 1);
        }
    }

    fn delete_next(&mut self) {
        let end = self.after();
        self.text.drain(self.cursor..end);
    }

    fn line_start(&self) -> usize {
        self.text[..self.cursor].rfind('\n').map_or(0, |at| at + 1)
    }

    fn line_end(&self) -> usize {
        let rest = &self.text[self.cursor..];
        self.cursor + rest.find('\n').unwrap_or(rest.len())
    }

    fn before(&self) -> usize {
        let before = self.text[..self.cursor].grapheme_indices(true).next_back();
        before.map_or(0, |(at, _)| at)
    }

    fn after(&self) -> usize {
        let next = self.text[self.cursor..].graphemes(true).next();
        self.cursor + next.map_or(0, str::len)
    }

    fn word_before(&self) -> usize {
        let text = self.text[..self.cursor].trim_end();
        text.rfind(char::is_whitespace).map_or(0, |at| {
            at + text[at..].chars().next().map_or(0, char::len_utf8)
        })
    }

    fn word_after(&self) -> usize {
        let rest = &self.text[self.cursor..];
        let word = rest.len() - rest.trim_start().len();
        let end = rest[word..].find(char::is_whitespace);
        self.cursor + end.map_or(rest.len(), |at| word + at)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn press(field: &mut Field, code: KeyCode, modifiers: KeyModifiers) {
        assert!(field.press(KeyEvent::new(code, modifiers)), "{code:?}");
    }

    fn control(field: &mut Field, letter: char) {
        press(field, KeyCode::Char(letter), KeyModifiers::CONTROL);
    }

    #[test]
    fn words_and_characters_are_deleted_whole() {
        let mut field = Field::with("find 剪贴板 👨‍👩‍👧");
        press(&mut field, KeyCode::Backspace, KeyModifiers::NONE);
        assert_eq!(field.text(), "find 剪贴板 ");
        control(&mut field, 'w');
        assert_eq!(field.text(), "find ");
        control(&mut field, 'y');
        assert_eq!(field.text(), "find 剪贴板 ");
        control(&mut field, 'u');
        assert!(field.is_empty());
    }

    #[test]
    fn typing_happens_at_the_cursor() {
        let mut field = Field::with("ac");
        press(&mut field, KeyCode::Left, KeyModifiers::NONE);
        press(&mut field, KeyCode::Char('b'), KeyModifiers::NONE);
        press(&mut field, KeyCode::End, KeyModifiers::NONE);
        field.insert("d\r\ne\n");
        assert_eq!(field.text(), "abcd e");
    }

    #[test]
    fn keys_for_lines_stay_in_the_line() {
        let mut field = Field::with_lines();
        field.insert("one\r\ntwo\rthree");
        assert_eq!(field.text(), "one\ntwo\nthree");
        field.move_to(5);
        control(&mut field, 'k');
        assert_eq!(field.text(), "one\nt\nthree");
        control(&mut field, 'u');
        control(&mut field, 'u');
        assert_eq!(field.text(), "one\nthree");
        control(&mut field, 'a');
        assert_eq!(field.cursor(), 0);
    }

    #[test]
    fn a_long_text_scrolls_with_the_cursor() {
        let field = Field::with("abcdefgh");
        let (line, column) = field.shown(5, Style::PLAIN);
        assert_eq!((line.text().as_str(), column), ("efgh", 4));
    }

    #[test]
    fn keys_are_not_shown() {
        let mut field = Field::hidden();
        field.insert("sk-123");
        assert_eq!(field.shown(20, Style::PLAIN).0.text(), "••••••");
        assert_eq!(field.text(), "sk-123");
    }
}
