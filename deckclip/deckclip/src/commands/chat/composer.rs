//! Where a message is written. Clips, files and long pastes are short marks in its text; what they
//! stand for goes along when the message is sent. Earlier messages are a key away.

use std::ops::Range;

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use super::input_layout::InputLayout;
use super::slash;
use super::transcript::Unit;
use crate::deck::Attachment;
use crate::term::{Color, Cursor, Line, Style, Theme};
use crate::text::chat;
use crate::ui::{word_at, Field};

/// A paste longer than this becomes a mark.
const LONG_PASTE: usize = 800;
const MANY_LINES: usize = 12;
/// How much of a name a mark shows.
const LONGEST_MARK: usize = 32;

/// A message as it is written.
#[derive(Default, Clone)]
pub struct Draft {
    pub text: String,
    marks: Vec<Mark>,
}

#[derive(Clone)]
struct Mark {
    /// As it stands in the text.
    name: String,
    attachment: Attachment,
}

pub struct Composer {
    field: Field,
    marks: Vec<Mark>,
    /// Earlier messages, the newest last.
    past: Vec<Draft>,
    /// The earlier message that is shown, and what was written before looking.
    looking_at: Option<(usize, Draft)>,
    /// Whether the last key showed another message, so that the next arrow goes on with that.
    is_looking: bool,
    /// The column the cursor was in when it began to move up or down.
    column: Option<usize>,
    /// The first row that is shown.
    top: usize,
    /// What the mouse began to select, to select more of the same.
    pressed: Option<(Range<usize>, Unit)>,
}

impl Draft {
    pub fn is_empty(&self) -> bool {
        self.text.trim().is_empty()
    }

    /// What the marks that are still in the text stand for.
    pub fn attachments(&self) -> Vec<Attachment> {
        let marks = self.marks.iter();
        let used = marks.filter(|mark| self.text.contains(&mark.name));
        used.map(|mark| mark.attachment.clone()).collect()
    }
}

impl From<&str> for Draft {
    fn from(text: &str) -> Self {
        Self {
            text: text.to_string(),
            marks: Vec::new(),
        }
    }
}

impl Composer {
    pub fn new() -> Self {
        Self {
            field: Field::with_lines(),
            marks: Vec::new(),
            past: Vec::new(),
            looking_at: None,
            is_looking: false,
            column: None,
            top: 0,
            pressed: None,
        }
    }

    pub fn text(&self) -> &str {
        self.field.text()
    }

    pub fn is_empty(&self) -> bool {
        self.field.is_empty()
    }

    pub fn clear(&mut self) {
        self.set(Draft::default());
        self.looking_at = None;
    }

    pub fn set(&mut self, draft: Draft) {
        self.field.set(&draft.text);
        self.marks = draft.marks;
        self.column = None;
    }

    /// Puts other text in place of what is written. Marks that are still in it keep their meaning.
    pub fn replace(&mut self, text: &str) {
        self.field.set(text);
        self.column = None;
    }

    /// Puts a message in front of what is written.
    pub fn put_before(&mut self, draft: Draft) {
        let written = self.draft();
        let text = [draft.text.as_str(), written.text.as_str()].join("\n");
        self.set(Draft {
            text: text.trim().to_string(),
            marks: [draft.marks, written.marks].concat(),
        });
    }

    pub fn draft(&self) -> Draft {
        Draft {
            text: self.field.text().to_string(),
            marks: self.marks.clone(),
        }
    }

    /// Takes the message out to be sent, and keeps it among the earlier ones.
    pub fn take(&mut self) -> Draft {
        let draft = self.draft();
        self.remember(draft.clone());
        self.clear();
        draft
    }

    fn remember(&mut self, draft: Draft) {
        if !draft.is_empty() && self.past.last().is_none_or(|last| last.text != draft.text) {
            self.past.push(draft);
        }
    }

    /// Messages from before this session, the newest last.
    pub fn set_past(&mut self, texts: &[String]) {
        let older: Vec<Draft> = texts.iter().map(|text| text.as_str().into()).collect();
        self.past.splice(0..0, older);
    }

    pub fn past(&self) -> impl Iterator<Item = &Draft> {
        self.past.iter().rev()
    }

    // ─── Adding ───

    /// Adds pasted text: as it is, or as a mark when it is long.
    pub fn paste(&mut self, text: &str) {
        let lines = text.lines().count();
        if text.len() <= LONG_PASTE && lines <= MANY_LINES {
            self.field.insert(text);
            return;
        }
        let name = chat::PASTED_TEXT.fill(&[&lines]);
        self.attach(Attachment::text(name.clone(), text.to_string()), &name);
    }

    /// Puts a mark for something at the cursor.
    pub fn attach(&mut self, attachment: Attachment, name: &str) {
        let words: Vec<&str> = name.split_whitespace().collect();
        let short = Line::from(words.join(" ")).truncated(LONGEST_MARK).text();
        let short = short.replace(['[', ']'], " ");
        let mut name = format!("[{short}]");
        let mut number = 2;
        while self.field.text().contains(&name) {
            name = format!("[{short} {number}]");
            number += 1;
        }
        self.field.insert(&name);
        self.field.insert(" ");
        self.marks.push(Mark { name, attachment });
    }

    /// The word before the cursor when it begins with `sign`, without it.
    pub fn word_after(&self, sign: char) -> Option<&str> {
        let before = &self.field.text()[..self.field.cursor()];
        let start = before.rfind(char::is_whitespace);
        let start = start.map_or(0, |at| {
            at + before[at..].chars().next().map_or(0, char::len_utf8)
        });
        before[start..].strip_prefix(sign)
    }

    /// Removes the word before the cursor, to put something in its place.
    pub fn remove_word(&mut self) {
        let before = &self.field.text()[..self.field.cursor()];
        let start = before.rfind(char::is_whitespace);
        let start = start.map_or(0, |at| {
            at + before[at..].chars().next().map_or(0, char::len_utf8)
        });
        self.field.delete_back_to(start);
    }

    // ─── Keys ───

    /// Handles a key of the composer; false for others. `width` is what its rows are wrapped to.
    pub fn press(&mut self, key: KeyEvent, width: usize) -> bool {
        let is_moving = matches!(key.code, KeyCode::Up | KeyCode::Down);
        if !is_moving {
            self.column = None;
            self.is_looking = false;
        }
        let selects = key.modifiers.contains(KeyModifiers::SHIFT);
        let is_plain = (key.modifiers - KeyModifiers::SHIFT).is_empty();
        match key.code {
            KeyCode::Up if is_plain => self.move_up(width, selects),
            KeyCode::Down if is_plain => self.move_down(width, selects),
            KeyCode::Enter => self.field.insert("\n"),
            KeyCode::Char('j') if key.modifiers == KeyModifiers::CONTROL => {
                self.field.insert("\n");
            }
            KeyCode::Left if is_plain && self.can_step() => match self.mark_before() {
                Some(mark) => self.field.move_to(mark.start, selects),
                None => return self.field.press(key),
            },
            KeyCode::Right if is_plain && self.can_step() => match self.mark_after() {
                Some(mark) => self.field.move_to(mark.end, selects),
                None => return self.field.press(key),
            },
            KeyCode::Backspace if is_plain && self.field.selection().is_none() => {
                match self.mark_before() {
                    Some(mark) => self.field.delete_back_to(mark.start),
                    None => return self.field.press(key),
                }
            }
            _ => return self.field.press(key),
        }
        true
    }

    /// Whether an arrow moves the cursor, and does not only leave a selection.
    fn can_step(&self) -> bool {
        self.field.selection().is_none()
    }

    pub fn selected_text(&self) -> Option<&str> {
        self.field.selection().map(|range| &self.text()[range])
    }

    /// Deletes what is selected.
    pub fn delete_selected(&mut self) {
        self.field
            .press(KeyEvent::new(KeyCode::Delete, KeyModifiers::NONE));
    }

    /// The mouse was pressed at a place in the rows that are shown.
    pub fn click(&mut self, row: usize, column: usize, width: usize, unit: Unit) {
        let offset = self.offset_at(row, column, width);
        let range = match unit {
            Unit::Character => offset..offset,
            Unit::Word => word_at(self.text(), offset),
            Unit::Line => {
                let start = self.text()[..offset].rfind('\n').map_or(0, |at| at + 1);
                let end = self.text()[offset..].find('\n');
                start..end.map_or(self.text().len(), |at| offset + at)
            }
        };
        self.column = None;
        self.field.select(range.clone());
        self.pressed = Some((range, unit));
    }

    /// The mouse moved there with its button down.
    pub fn drag(&mut self, row: usize, column: usize, width: usize) {
        let offset = self.offset_at(row, column, width);
        let Some((first, unit)) = self.pressed.clone() else {
            return;
        };
        let here = match unit {
            Unit::Word => word_at(self.text(), offset),
            _ => offset..offset,
        };
        self.field.select(if here.start < first.start {
            first.end..here.start
        } else {
            first.start..here.end.max(first.end)
        });
    }

    fn offset_at(&self, row: usize, column: usize, width: usize) -> usize {
        let layout = InputLayout::new(self.text(), width);
        let row = (self.top + row).min(layout.rows.len() - 1);
        let offset = layout.offset(row, column);
        // Inline tokens are selected and deleted as a unit.
        let mark = self
            .marked_ranges()
            .find(|mark| mark.start < offset && offset < mark.end);
        mark.map_or(offset, |mark| mark.end)
    }

    fn mark_before(&self) -> Option<Range<usize>> {
        let cursor = self.field.cursor();
        self.marked_ranges()
            .find(|range| range.start < cursor && cursor <= range.end)
    }

    fn mark_after(&self) -> Option<Range<usize>> {
        let cursor = self.field.cursor();
        self.marked_ranges()
            .find(|range| range.start <= cursor && cursor < range.end)
    }

    fn marked_ranges(&self) -> impl Iterator<Item = Range<usize>> + '_ {
        let text = self.field.text();
        let found = |mark: &Mark| text.find(&mark.name).map(|at| at..at + mark.name.len());
        self.marks.iter().filter_map(found)
    }

    fn move_up(&mut self, width: usize, selects: bool) {
        let layout = InputLayout::new(self.field.text(), width);
        let (row, column) = layout.position(self.field.cursor());
        if selects && row == 0 {
            return self.field.move_to(0, true);
        }
        if row == 0 || self.is_looking {
            return self.look_back();
        }
        let column = *self.column.get_or_insert(column);
        let offset = layout.offset(row - 1, column);
        self.field.move_to(offset, selects);
    }

    fn move_down(&mut self, width: usize, selects: bool) {
        let layout = InputLayout::new(self.field.text(), width);
        let (row, column) = layout.position(self.field.cursor());
        if selects && row + 1 == layout.rows.len() {
            return self.field.move_to(self.field.text().len(), true);
        }
        if row + 1 == layout.rows.len() || self.is_looking {
            return self.look_forward();
        }
        let column = *self.column.get_or_insert(column);
        let offset = layout.offset(row + 1, column);
        self.field.move_to(offset, selects);
    }

    /// Shows the message before the one that is shown.
    fn look_back(&mut self) {
        let at = self
            .looking_at
            .as_ref()
            .map_or(self.past.len(), |(at, _)| *at);
        let Some(earlier) = at.checked_sub(1) else {
            return;
        };
        let draft = match self.looking_at.take() {
            Some((_, draft)) => draft,
            None => self.draft(),
        };
        self.looking_at = Some((earlier, draft));
        self.is_looking = true;
        self.set(self.past[earlier].clone());
    }

    fn look_forward(&mut self) {
        let Some((at, draft)) = self.looking_at.take() else {
            return;
        };
        match self.past.get(at + 1) {
            Some(later) => {
                let later = later.clone();
                self.looking_at = Some((at + 1, draft));
                self.is_looking = true;
                self.set(later);
            }
            None => self.set(draft),
        }
    }

    // ─── Drawing ───

    /// How many rows the text takes.
    pub fn height(&self, width: usize) -> usize {
        InputLayout::new(self.field.text(), width).rows.len()
    }

    /// The rows around the cursor, at most `height`, and where the cursor is in them.
    pub fn lines(&mut self, width: usize, height: usize, theme: Theme) -> (Vec<Line>, Cursor) {
        let text = self.field.text();
        let layout = InputLayout::new(text, width);
        let (cursor_row, column) = layout.position(self.field.cursor());
        self.top = self
            .top
            .clamp((cursor_row + 1).saturating_sub(height), cursor_row)
            .min(layout.rows.len().saturating_sub(height));
        let mut marks: Vec<Range<usize>> = self.marked_ranges().collect();
        // A command is told from a message as soon as it is one.
        marks.extend(slash::name_in(text));
        let selected = self.field.selection();
        let shown = layout.rows.iter().skip(self.top).take(height);
        let lines = shown.map(|row| line(text, row, &marks, selected.as_ref(), theme));
        let cursor = Cursor {
            row: cursor_row - self.top,
            column,
        };
        (lines.collect(), cursor)
    }
}

/// A row with its marks and what is selected set off from the text.
fn line(
    text: &str,
    row: &Range<usize>,
    marks: &[Range<usize>],
    selected: Option<&Range<usize>>,
    theme: Theme,
) -> Line {
    let mark_style = Style::color(Color::TEAL);
    let mut edges = vec![row.start, row.end];
    for range in marks.iter().chain(selected) {
        edges.extend([range.start, range.end]);
    }
    edges.retain(|edge| (row.start..=row.end).contains(edge));
    edges.sort_unstable();
    let mut line = Line::new();
    for part in edges.windows(2) {
        let is_in = |range: &Range<usize>| range.contains(&part[0]);
        let mut style = Style::PLAIN;
        if marks.iter().any(is_in) {
            style = mark_style;
        }
        if selected.is_some_and(is_in) {
            style.background = theme.marked;
            style.inverse = theme.marked.is_none();
        }
        line.push(&text[part[0]..part[1]], style);
    }
    line
}

#[cfg(test)]
mod tests {
    use super::*;

    fn press(composer: &mut Composer, code: KeyCode) {
        assert!(composer.press(KeyEvent::new(code, KeyModifiers::NONE), 20));
    }

    fn type_text(composer: &mut Composer, text: &str) {
        for c in text.chars() {
            press(composer, KeyCode::Char(c));
        }
    }

    #[test]
    fn long_pastes_are_marks_that_go_along() {
        let mut composer = Composer::new();
        composer.paste("short");
        assert_eq!(composer.text(), "short");
        composer.paste(&"line\n".repeat(50));
        assert!(composer.text().len() < 60);
        let draft = composer.take();
        assert_eq!(draft.attachments().len(), 1);
        assert!(composer.is_empty());
    }

    #[test]
    fn a_mark_is_deleted_whole_and_its_attachment_with_it() {
        let mut composer = Composer::new();
        type_text(&mut composer, "see ");
        composer.attach(
            Attachment::text("Notes".into(), "the notes".into()),
            "Notes",
        );
        press(&mut composer, KeyCode::Backspace);
        press(&mut composer, KeyCode::Backspace);
        assert_eq!(composer.text(), "see ");
        assert!(composer.take().attachments().is_empty());
    }

    #[test]
    fn things_with_the_same_name_stay_apart() {
        let mut composer = Composer::new();
        for content in ["one", "two"] {
            composer.attach(Attachment::text("Notes".into(), content.into()), "Notes");
        }
        assert_eq!(composer.text(), "[Notes] [Notes 2] ");
        press(&mut composer, KeyCode::Backspace);
        press(&mut composer, KeyCode::Backspace);
        let kept = composer.take().attachments();
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].full_content, "one");
    }

    #[test]
    fn the_arrow_keys_go_through_lines_and_then_through_earlier_messages() {
        let mut composer = Composer::new();
        composer.set_past(&["oldest".into(), "older\nwith lines".into()]);
        type_text(&mut composer, "new");
        press(&mut composer, KeyCode::Enter);
        type_text(&mut composer, "lines");
        press(&mut composer, KeyCode::Up);
        assert_eq!(composer.text(), "new\nlines");
        press(&mut composer, KeyCode::Up);
        assert_eq!(composer.text(), "older\nwith lines");
        press(&mut composer, KeyCode::Up);
        press(&mut composer, KeyCode::Up);
        assert_eq!(composer.text(), "oldest");
        press(&mut composer, KeyCode::Down);
        press(&mut composer, KeyCode::Down);
        assert_eq!(composer.text(), "new\nlines");
    }

    #[test]
    fn the_column_is_kept_through_shorter_lines() {
        let mut composer = Composer::new();
        composer.paste("a long line\nb\nanother line");
        press(&mut composer, KeyCode::Up);
        press(&mut composer, KeyCode::Up);
        assert_eq!(composer.field.cursor(), 11);
    }

    #[test]
    fn the_mouse_sets_the_cursor_and_selects() {
        let mut composer = Composer::new();
        composer.paste("one two three\nfour");
        composer.lines(8, 3, Theme::default());
        composer.click(1, 2, 8, Unit::Character);
        press(&mut composer, KeyCode::Char('x'));
        assert_eq!(composer.text(), "one two thxree\nfour");
        composer.click(0, 5, 8, Unit::Word);
        assert_eq!(composer.selected_text(), Some("two"));
        composer.drag(0, 0, 8);
        assert_eq!(composer.selected_text(), Some("one two"));
        composer.delete_selected();
        assert_eq!(composer.text(), " thxree\nfour");
    }

    #[test]
    fn signs_count_at_the_start_of_a_word() {
        let mut composer = Composer::new();
        type_text(&mut composer, "mail a@b or @inv");
        assert_eq!(composer.word_after('@'), Some("inv"));
        composer.remove_word();
        assert_eq!(composer.text(), "mail a@b or ");
        type_text(&mut composer, "a@b");
        assert_eq!(composer.word_after('@'), None);
    }

    #[test]
    fn tall_messages_show_the_part_around_the_cursor() {
        let mut composer = Composer::new();
        composer.paste("1\n2\n3\n4\n5");
        let (lines, cursor) = composer.lines(20, 3, Theme::default());
        let texts: Vec<String> = lines.iter().map(Line::text).collect();
        assert_eq!(texts, ["3", "4", "5"]);
        assert_eq!(cursor, Cursor { row: 2, column: 1 });
    }
}
