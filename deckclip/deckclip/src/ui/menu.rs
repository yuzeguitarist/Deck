//! Choosing one of a few things that are all known: models, accounts, permissions.

use crossterm::event::{Event, KeyCode, KeyEvent};

use super::{is_interrupt, search_line, Entry, Field, List};
use crate::term::{Cursor, Line, Session, Style};
use crate::text::{chat, Text};

pub struct Choice<T> {
    pub value: T,
    pub title: Line,
    pub detail: String,
    /// Entries with the same group follow each other under its name.
    pub group: Option<String>,
}

impl<T> Choice<T> {
    pub fn new(value: T, title: impl Into<Line>, detail: impl Into<String>) -> Self {
        Self {
            value,
            title: title.into(),
            detail: detail.into(),
            group: None,
        }
    }

    pub fn in_group(mut self, group: impl Into<String>) -> Self {
        self.group = Some(group.into());
        self
    }
}

pub struct Menu<T> {
    title: String,
    /// What the keys do, at the bottom.
    keys: &'static Text,
    choices: Vec<Choice<T>>,
    /// The places in `choices` of those that match what was typed.
    list: List<usize>,
    filter: Field,
    is_searchable: bool,
}

impl<T> Menu<T> {
    pub fn new(title: impl Into<String>, keys: &'static Text, choices: Vec<Choice<T>>) -> Self {
        let mut menu = Self {
            title: title.into(),
            keys,
            is_searchable: choices.len() > 8,
            choices,
            list: List::new(Vec::new()),
            filter: Field::default(),
        };
        menu.refresh();
        menu
    }

    pub fn select(&mut self, find: impl Fn(&T) -> bool) {
        let choices = &self.choices;
        self.list.select(|index| find(&choices[*index].value));
    }

    pub fn selected(&self) -> Option<&Choice<T>> {
        self.list.selected().map(|index| &self.choices[*index])
    }

    pub fn values(&self) -> impl Iterator<Item = &T> {
        self.choices.iter().map(|choice| &choice.value)
    }

    /// Changes the chosen one.
    pub fn change(&mut self, change: impl FnOnce(&mut Choice<T>)) {
        if let Some(index) = self.list.selected() {
            change(&mut self.choices[*index]);
            self.refresh();
        }
    }

    pub fn press(&mut self, key: KeyEvent) -> bool {
        if self.list.press(key) {
            return true;
        }
        if !self.is_searchable || matches!(key.code, KeyCode::Left | KeyCode::Right) {
            return false;
        }
        let is_used = self.filter.press(key);
        if is_used {
            self.refresh();
        }
        is_used
    }

    fn refresh(&mut self) {
        let words = self.filter.text().to_lowercase();
        let words: Vec<&str> = words.split_whitespace().collect();
        let mut entries = Vec::new();
        let mut group = None;
        for (index, choice) in self.choices.iter().enumerate() {
            let text = format!(
                "{} {}",
                choice.title.text(),
                choice.group.as_deref().unwrap_or("")
            );
            let text = text.to_lowercase();
            if !words.iter().all(|word| text.contains(word)) {
                continue;
            }
            let heading = choice.group.clone().filter(|it| Some(it) != group.as_ref());
            group.clone_from(&choice.group);
            let entry = Entry::new(index, choice.title.clone()).detail(choice.detail.as_str());
            entries.push(entry.heading(heading));
        }
        self.list.replace(entries, |a, b| a == b);
    }

    pub fn draw(&mut self, session: &mut Session) -> std::io::Result<()> {
        let (columns, rows) = (session.columns(), session.rows());
        let mut live = vec![Line::styled(self.title.as_str(), Style::BOLD).truncated(columns)];
        let mut cursor = None;
        if self.is_searchable {
            let (line, column) = search_line(&self.filter, &chat::TYPE_TO_SEARCH, columns);
            cursor = Some(Cursor { row: 1, column });
            live.push(line);
        }
        live.push(Line::new());
        live.extend(
            self.list
                .lines(columns, rows.saturating_sub(6).clamp(3, 18), session.theme),
        );
        live.push(Line::new());
        live.push(Line::styled(self.keys.get(), Style::DIM).truncated(columns));
        session.draw_dialog(live, cursor)
    }

    /// Lets the person choose. `press` gets the keys the menu has no use for.
    pub async fn choose(
        &mut self,
        session: &mut Session,
        press: impl Fn(&mut Self, KeyEvent),
    ) -> std::io::Result<Option<&T>> {
        loop {
            self.draw(session)?;
            match session.next().await? {
                Event::Key(key) if key.code == KeyCode::Esc || is_interrupt(key) => {
                    return Ok(None)
                }
                Event::Key(key) if key.code == KeyCode::Enter => {
                    if self.selected().is_some() {
                        return Ok(self.selected().map(|choice| &choice.value));
                    }
                }
                Event::Key(key) => {
                    if !self.press(key) {
                        press(self, key);
                    }
                }
                Event::Paste(text) if self.is_searchable => {
                    self.filter.insert(&text);
                    self.refresh();
                }
                _ => {}
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crossterm::event::KeyModifiers;

    fn type_into(menu: &mut Menu<u8>, text: &str) {
        for c in text.chars() {
            menu.press(KeyEvent::new(KeyCode::Char(c), KeyModifiers::NONE));
        }
    }

    #[test]
    fn typing_narrows_the_choice_by_name_and_group() {
        let choice =
            |value, title: &str, group: &str| Choice::new(value, title, "").in_group(group);
        let mut choices = vec![
            choice(1, "Opus", "Claude"),
            choice(2, "Sonnet", "Claude"),
            choice(3, "GPT", "ChatGPT"),
        ];
        choices.extend((4..12).map(|value| choice(value, "Other", "OpenRouter")));
        let mut menu = Menu::new("Model", &chat::TYPE_TO_SEARCH, choices);
        type_into(&mut menu, "claude son");
        assert_eq!(menu.selected().map(|choice| choice.value), Some(2));
        type_into(&mut menu, "x");
        assert!(menu.selected().is_none());
    }
}
