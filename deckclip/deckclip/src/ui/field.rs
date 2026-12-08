//! Text being typed, with the keys people know from their shell and from macOS.

use std::ops::Range;

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use unicode_segmentation::UnicodeSegmentation;

use crate::term::{width, Line, Style};

#[derive(Default, Clone)]
pub struct Field {
    text: String,
    /// A byte offset, always between two characters as people see them.
    cursor: usize,
    /// The other end of what is selected.
    anchor: Option<usize>,
    /// What was last deleted by the word or line, for ctrl+y.
    deleted: String,
    has_lines: bool,
    /// Shows dots, for keys and passwords.
    is_hidden: bool,
    /// Undo and redo stacks.
    before: Vec<(String, usize)>,
    after: Vec<(String, usize)>,
    /// Whether the last change was a character typed; more of them are one change.
    is_typing: bool,
}

/// Maximum depth of the undo stack.
const REMEMBERED: usize = 200;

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

    /// Moves the cursor, and the end of the selection with it if it is one that grows.
    pub fn move_to(&mut self, offset: usize, selects: bool) {
        if selects {
            self.anchor.get_or_insert(self.cursor);
        } else {
            self.anchor = None;
        }
        self.cursor = offset;
        self.is_typing = false;
    }

    pub fn selection(&self) -> Option<Range<usize>> {
        let anchor = self.anchor.filter(|anchor| *anchor != self.cursor)?;
        Some(anchor.min(self.cursor)..anchor.max(self.cursor))
    }

    pub fn select(&mut self, range: Range<usize>) {
        self.anchor = Some(range.start);
        self.cursor = range.end;
    }

    /// Puts other text in place of all of it. That can be taken back.
    pub fn set(&mut self, text: &str) {
        self.remember();
        self.text = text.to_string();
        self.cursor = text.len();
        self.anchor = None;
    }

    /// Adds text at the cursor. In a field of one line a line break is a space.
    pub fn insert(&mut self, text: &str) {
        let mut text = text.replace("\r\n", "\n").replace('\r', "\n");
        if !self.has_lines {
            text = text.trim_matches('\n').replace('\n', " ");
        }
        self.remember();
        self.put(&text);
    }

    /// Deletes from `start` to the cursor.
    pub fn delete_back_to(&mut self, start: usize) {
        self.remember();
        self.text.drain(start..self.cursor);
        self.cursor = start;
        self.anchor = None;
    }

    /// Puts text in place of what is selected.
    fn put(&mut self, text: &str) {
        let range = self.selection().unwrap_or(self.cursor..self.cursor);
        self.text.replace_range(range.clone(), text);
        self.cursor = range.start + text.len();
        self.anchor = None;
    }

    fn remember(&mut self) {
        self.is_typing = false;
        self.after.clear();
        if self.before.len() == REMEMBERED {
            self.before.remove(0);
        }
        self.before.push((self.text.clone(), self.cursor));
    }

    fn undo(&mut self) {
        let Some((text, cursor)) = self.before.pop() else {
            return;
        };
        let now = std::mem::replace(&mut self.text, text);
        self.after
            .push((now, std::mem::replace(&mut self.cursor, cursor)));
        (self.anchor, self.is_typing) = (None, false);
    }

    fn redo(&mut self) {
        let Some((text, cursor)) = self.after.pop() else {
            return;
        };
        let now = std::mem::replace(&mut self.text, text);
        self.before
            .push((now, std::mem::replace(&mut self.cursor, cursor)));
        (self.anchor, self.is_typing) = (None, false);
    }

    /// Handles the keys every text field has; false for others.
    pub fn press(&mut self, key: KeyEvent) -> bool {
        if let Some(offset) = self.destination(key) {
            let selects = key.modifiers.contains(KeyModifiers::SHIFT);
            let offset = match (selects, self.selection(), key.code) {
                // An arrow leaves a selection at its end.
                (false, Some(range), KeyCode::Left) if key.modifiers.is_empty() => range.start,
                (false, Some(range), KeyCode::Right) if key.modifiers.is_empty() => range.end,
                _ => offset,
            };
            self.move_to(offset, selects);
            return true;
        }
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        let alt = key.modifiers.contains(KeyModifiers::ALT);
        let command = key.modifiers.contains(KeyModifiers::SUPER);
        match key.code {
            // Terminals disagree about what ctrl and the key for the underscore are.
            KeyCode::Char('_' | '-' | '/' | '7') if control => self.undo(),
            KeyCode::Char('z' | 'Z') if command => {
                if key.modifiers.contains(KeyModifiers::SHIFT) || key.code == KeyCode::Char('Z') {
                    self.redo();
                } else {
                    self.undo();
                }
            }
            KeyCode::Char('a') if command => self.select(0..self.text.len()),
            KeyCode::Char('h') if control => self.delete(self.previous()..self.cursor),
            KeyCode::Char('d') if control => self.delete(self.cursor..self.next()),
            KeyCode::Char('u') if control => self.cut(self.line_start()..self.cursor),
            KeyCode::Char('k') if control => self.cut(self.cursor..self.line_end()),
            KeyCode::Char('w') if control => self.cut(self.shell_word()..self.cursor),
            KeyCode::Char('y') if control => self.insert(&self.deleted.clone()),
            KeyCode::Char('d') if alt => self.cut(self.cursor..self.word_after()),
            KeyCode::Backspace if command => self.cut(self.line_start()..self.cursor),
            KeyCode::Backspace if alt || control => self.cut(self.word_before()..self.cursor),
            KeyCode::Backspace => self.delete(self.previous()..self.cursor),
            KeyCode::Delete if alt || control => self.cut(self.cursor..self.word_after()),
            KeyCode::Delete => self.delete(self.cursor..self.next()),
            KeyCode::Char(c) if !control && !alt && !command => {
                // Words are taken back one by one.
                if !self.is_typing || c.is_whitespace() || self.selection().is_some() {
                    self.remember();
                }
                self.put(c.encode_utf8(&mut [0; 4]));
                self.is_typing = true;
            }
            _ => return false,
        }
        true
    }

    /// Where a key moves the cursor to.
    fn destination(&self, key: KeyEvent) -> Option<usize> {
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        let alt = key.modifiers.contains(KeyModifiers::ALT);
        let command = key.modifiers.contains(KeyModifiers::SUPER);
        Some(match key.code {
            KeyCode::Char('a') if control => self.line_start(),
            KeyCode::Char('e') if control => self.line_end(),
            KeyCode::Char('b') if control => self.previous(),
            KeyCode::Char('f') if control => self.next(),
            KeyCode::Char('b') if alt => self.word_before(),
            KeyCode::Char('f') if alt => self.word_after(),
            KeyCode::Left if command => self.line_start(),
            KeyCode::Right if command => self.line_end(),
            KeyCode::Left if alt || control => self.word_before(),
            KeyCode::Right if alt || control => self.word_after(),
            KeyCode::Left => self.previous(),
            KeyCode::Right => self.next(),
            KeyCode::Home => self.line_start(),
            KeyCode::End => self.line_end(),
            _ => return None,
        })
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

    /// Deletes what is selected, or else `range`.
    fn delete(&mut self, range: Range<usize>) {
        let range = self.selection().unwrap_or(range);
        if !range.is_empty() {
            self.remember();
            self.cursor = range.start;
            self.text.drain(range);
        }
        self.anchor = None;
    }

    /// Deletes the range and stores it in the kill buffer for ctrl+y.
    fn cut(&mut self, range: Range<usize>) {
        let range = self.selection().unwrap_or(range);
        if range.is_empty() && range.start > 0 && self.text[..range.start].ends_with('\n') {
            // Nothing left on this line; the line break before it is next.
            return self.delete(range.start - 1..range.start);
        }
        if !range.is_empty() {
            self.deleted = self.text[range.clone()].to_string();
        }
        self.delete(range);
    }

    fn line_start(&self) -> usize {
        self.text[..self.cursor].rfind('\n').map_or(0, |at| at + 1)
    }

    fn line_end(&self) -> usize {
        let rest = &self.text[self.cursor..];
        self.cursor + rest.find('\n').unwrap_or(rest.len())
    }

    fn previous(&self) -> usize {
        let before = self.text[..self.cursor].grapheme_indices(true).next_back();
        before.map_or(0, |(at, _)| at)
    }

    fn next(&self) -> usize {
        let next = self.text[self.cursor..].graphemes(true).next();
        self.cursor + next.map_or(0, str::len)
    }

    /// Where the word before the cursor begins in a shell, where only spaces end one.
    fn shell_word(&self) -> usize {
        let text = self.text[..self.cursor].trim_end();
        text.rfind(char::is_whitespace).map_or(0, |at| {
            at + text[at..].chars().next().map_or(0, char::len_utf8)
        })
    }

    fn word_before(&self) -> usize {
        let before = self.text[..self.cursor].trim_end();
        match before.len() {
            0 => 0,
            end => word_at(before, end - 1).start,
        }
    }

    fn word_after(&self) -> usize {
        let rest = &self.text[self.cursor..];
        let start = self.cursor + rest.len() - rest.trim_start().len();
        word_at(&self.text, start).end
    }
}

/// The word an offset is in: characters of one kind beside each other.
pub fn word_at(text: &str, offset: usize) -> Range<usize> {
    #[derive(PartialEq)]
    enum Kind {
        Space,
        Word,
        Wide,
        Sign,
    }
    let kind = |c: char| match c {
        '\n' => Kind::Sign,
        _ if c.is_whitespace() => Kind::Space,
        '\u{2E80}'.. if c.is_alphanumeric() => Kind::Wide,
        '_' | '\'' | '’' => Kind::Word,
        _ if c.is_alphanumeric() => Kind::Word,
        _ => Kind::Sign,
    };
    let mut range = 0..0;
    for (at, c) in text.char_indices() {
        let starts = text[..at]
            .chars()
            .next_back()
            .is_none_or(|last| kind(last) != kind(c));
        if starts && at > offset {
            break;
        }
        if starts {
            range.start = at;
        }
        range.end = at + c.len_utf8();
    }
    range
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
        field.move_to(5, false);
        control(&mut field, 'k');
        assert_eq!(field.text(), "one\nt\nthree");
        control(&mut field, 'u');
        control(&mut field, 'u');
        assert_eq!(field.text(), "one\nthree");
        control(&mut field, 'a');
        assert_eq!(field.cursor(), 0);
    }

    #[test]
    fn words_are_characters_of_one_kind() {
        let text = "go to deckclip.app, 打开剪贴板";
        let word = |offset| &text[word_at(text, offset)];
        assert_eq!(word(7), "deckclip");
        assert_eq!(word(0), "go");
        assert_eq!(word(text.len() - 1), "打开剪贴板");
        assert_eq!(word_at("", 0), 0..0);
        let mut field = Field::with(text);
        press(&mut field, KeyCode::Left, KeyModifiers::ALT);
        press(&mut field, KeyCode::Left, KeyModifiers::ALT);
        press(&mut field, KeyCode::Backspace, KeyModifiers::ALT);
        assert_eq!(field.text(), "go to deckclip., 打开剪贴板");
    }

    #[test]
    fn what_is_selected_is_replaced() {
        let mut field = Field::with("one two");
        let shift = KeyModifiers::SHIFT;
        press(&mut field, KeyCode::Left, KeyModifiers::ALT | shift);
        assert_eq!(field.selection(), Some(4..7));
        press(&mut field, KeyCode::Char('x'), KeyModifiers::NONE);
        assert_eq!(field.text(), "one x");
        press(&mut field, KeyCode::Char('a'), KeyModifiers::SUPER);
        press(&mut field, KeyCode::Left, KeyModifiers::NONE);
        assert_eq!((field.cursor(), field.selection()), (0, None));
    }

    #[test]
    fn changes_are_taken_back_and_made_again() {
        let mut field = Field::default();
        for c in "one two".chars() {
            press(&mut field, KeyCode::Char(c), KeyModifiers::NONE);
        }
        control(&mut field, 'u');
        control(&mut field, '_');
        assert_eq!(field.text(), "one two");
        control(&mut field, '_');
        assert_eq!(field.text(), "one");
        let redo = KeyModifiers::SUPER | KeyModifiers::SHIFT;
        press(&mut field, KeyCode::Char('z'), redo);
        assert_eq!(field.text(), "one two");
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
