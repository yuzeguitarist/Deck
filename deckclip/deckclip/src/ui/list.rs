//! A list to choose from with the arrow keys: commands, models, chats, clips.

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use crate::term::{Line, Style, Theme};

pub struct Entry<T> {
    pub value: T,
    pub title: Line,
    /// At the right edge, as far as there is room.
    pub detail: Line,
    /// Names the group an entry is the first of.
    pub heading: Option<String>,
}

impl<T> Entry<T> {
    pub fn new(value: T, title: impl Into<Line>) -> Self {
        Self {
            value,
            title: title.into(),
            detail: Line::new(),
            heading: None,
        }
    }

    pub fn detail(mut self, detail: impl Into<String>) -> Self {
        self.detail = Line::styled(detail, Style::DIM);
        self
    }

    pub fn heading(mut self, heading: Option<String>) -> Self {
        self.heading = heading;
        self
    }
}

pub struct List<T> {
    entries: Vec<Entry<T>>,
    selected: usize,
    /// The first entry drawn.
    top: usize,
}

impl<T> List<T> {
    pub fn new(entries: Vec<Entry<T>>) -> Self {
        Self {
            entries,
            selected: 0,
            top: 0,
        }
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn selected(&self) -> Option<&T> {
        self.entries.get(self.selected).map(|entry| &entry.value)
    }

    pub fn select(&mut self, find: impl Fn(&T) -> bool) {
        let found = self.entries.iter().position(|entry| find(&entry.value));
        self.selected = found.unwrap_or(self.selected);
    }

    /// Shows other entries. The chosen one stays chosen when `same` finds it among them.
    pub fn replace(&mut self, entries: Vec<Entry<T>>, same: impl Fn(&T, &T) -> bool) {
        let before = std::mem::replace(&mut self.entries, entries);
        let chosen = before.get(self.selected);
        self.selected = chosen
            .and_then(|old| {
                self.entries
                    .iter()
                    .position(|new| same(&old.value, &new.value))
            })
            .unwrap_or(0);
    }

    pub fn take_selected(&mut self) -> Option<T> {
        (self.selected < self.entries.len()).then(|| self.entries.swap_remove(self.selected).value)
    }

    /// Moves the choice; false for keys that mean something else.
    pub fn press(&mut self, key: KeyEvent) -> bool {
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        let last = self.entries.len().saturating_sub(1);
        self.selected = match key.code {
            KeyCode::Up => self.selected.checked_sub(1).unwrap_or(last),
            KeyCode::Char('p') if control => self.selected.checked_sub(1).unwrap_or(last),
            KeyCode::Down if self.selected >= last => 0,
            KeyCode::Char('n') if control && self.selected >= last => 0,
            KeyCode::Down => self.selected + 1,
            KeyCode::Char('n') if control => self.selected + 1,
            KeyCode::PageUp => self.selected.saturating_sub(8),
            KeyCode::PageDown => (self.selected + 8).min(last),
            _ => return false,
        };
        true
    }

    /// The part of the list around the choice, in at most `height` rows.
    pub fn lines(&mut self, width: usize, height: usize, theme: Theme) -> Vec<Line> {
        self.top = self.top.min(self.selected);
        while self.rows_between(self.top, self.selected) > height && self.top < self.selected {
            self.top += 1;
        }
        let mut lines = Vec::new();
        for (index, entry) in self.entries.iter().enumerate().skip(self.top) {
            let mut rows = Vec::new();
            if let Some(heading) = &entry.heading {
                if !lines.is_empty() {
                    rows.push(Line::new());
                }
                rows.push(Line::styled(format!("  {heading}"), Style::DIM).truncated(width));
            }
            rows.push(Self::row(entry, index == self.selected, width, theme));
            if lines.len() + rows.len() > height {
                break;
            }
            lines.extend(rows);
        }
        lines
    }

    /// How many rows the entries from `first` to `last` take.
    fn rows_between(&self, first: usize, last: usize) -> usize {
        let shown = self.entries.iter().enumerate().take(last + 1).skip(first);
        shown
            .map(|(index, entry)| match entry.heading {
                None => 1,
                Some(_) if index == first => 2,
                Some(_) => 3,
            })
            .sum()
    }

    fn row(entry: &Entry<T>, is_selected: bool, width: usize, theme: Theme) -> Line {
        let mut row = Line::styled(if is_selected { "› " } else { "  " }, Style::PLAIN);
        let room = width.saturating_sub(2);
        // Both fit, or the detail gets a third and the title the rest.
        let mut detail = entry.detail.clone();
        let mut title_room = room;
        if !detail.is_empty() {
            let left = room.saturating_sub(entry.title.width() + 2);
            detail = detail.truncated(left.max(room / 3));
            title_room = room.saturating_sub(detail.width() + 2);
        }
        let mut title = entry.title.clone();
        if title_room < 12 && title.width() > title_room {
            detail = Line::new();
            title_room = room;
        }
        title = title.truncated(title_room);
        let gap = room - title.width() - detail.width();
        row.append(title);
        row.push(" ".repeat(gap), Style::PLAIN);
        row.append(detail);
        if is_selected {
            if theme.selection.is_none() {
                for span in &mut row.spans {
                    span.style = span.style.bold();
                }
            }
            row.filled(width, theme.selection)
        } else {
            row.without_trailing_space()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(count: usize) -> List<usize> {
        let entry = |index| Entry::new(index, format!("item {index}")).detail("detail");
        List::new((0..count).map(entry).collect())
    }

    fn press(list: &mut List<usize>, code: KeyCode) {
        assert!(list.press(KeyEvent::new(code, KeyModifiers::NONE)));
    }

    fn shown(list: &mut List<usize>, width: usize, height: usize) -> Vec<String> {
        let lines = list.lines(width, height, Theme::default());
        let text = |line: &Line| line.text().trim_end().to_string();
        lines.iter().map(text).collect()
    }

    #[test]
    fn the_choice_goes_round_and_stays_visible() {
        let mut list = list(5);
        press(&mut list, KeyCode::Up);
        assert_eq!(list.selected(), Some(&4));
        assert_eq!(
            shown(&mut list, 20, 2),
            ["  item 3      detail", "› item 4      detail"]
        );
        press(&mut list, KeyCode::Down);
        assert!(shown(&mut list, 20, 2)[0].starts_with("› item 0"));
    }

    #[test]
    fn headings_stay_with_the_entry_below_them() {
        let mut list = List::new(vec![
            Entry::new(0, "a").heading(Some("One".into())),
            Entry::new(1, "b"),
            Entry::new(2, "c").heading(Some("Two".into())),
        ]);
        assert_eq!(shown(&mut list, 10, 4), ["  One", "› a", "  b"]);
        list.select(|value| *value == 2);
        assert_eq!(shown(&mut list, 10, 4), ["  b", "", "  Two", "› c"]);
    }

    #[test]
    fn narrow_terminals_keep_the_title() {
        let mut list = list(1);
        assert_eq!(shown(&mut list, 12, 1), ["› item 0"]);
        assert_eq!(shown(&mut list, 6, 1), ["› ite…"]);
    }

    #[test]
    fn new_entries_keep_the_choice() {
        let mut list = list(3);
        press(&mut list, KeyCode::Down);
        list.replace(vec![Entry::new(7, "x"), Entry::new(1, "y")], |a, b| a == b);
        assert_eq!(list.selected(), Some(&1));
        list.replace(vec![Entry::new(9, "z")], |a, b| a == b);
        assert_eq!(list.selected(), Some(&9));
    }
}
