//! Choosing one of a few things that are all known: models, accounts, permissions.

use crossterm::event::{Event, KeyCode, KeyEvent};

use super::{is_interrupt, point_at, search_line, Entry, Field, List, Pointed};
use crate::term::{Cursor, Line, Panel, Place, Session, Style};
use crate::text::{chat, Text};

pub struct Choice<T> {
    pub value: T,
    pub title: Line,
    pub detail: String,
    /// Entries with the same group follow each other under its name.
    pub group: Option<String>,
    /// What it is found by besides its title and group.
    also: &'static str,
}

impl<T> Choice<T> {
    pub fn new(value: T, title: impl Into<Line>, detail: impl Into<String>) -> Self {
        Self {
            value,
            title: title.into(),
            detail: detail.into(),
            group: None,
            also: "",
        }
    }

    pub fn also(self, also: &'static str) -> Self {
        Self { also, ..self }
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
    /// Rows for all choices. The dialog does not shrink while the person types.
    rows: usize,
    place: Place,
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
            rows: 0,
            place: Place::default(),
        };
        menu.refresh();
        menu.rows = menu.list.height();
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

    /// Whether a digit chooses, which is quickest where there are few.
    fn has_numbers(&self) -> bool {
        !self.is_searchable
    }

    fn refresh(&mut self) {
        let words = self.filter.text().to_lowercase();
        let words: Vec<&str> = words.split_whitespace().collect();
        let mut entries = Vec::new();
        let mut group = None;
        for (index, choice) in self.choices.iter().enumerate() {
            let group_name = choice.group.as_deref().unwrap_or("");
            let text = format!("{} {group_name} {}", choice.title.text(), choice.also);
            let text = text.to_lowercase();
            if !words.iter().all(|word| text.contains(word)) {
                continue;
            }
            let heading = choice.group.clone().filter(|it| Some(it) != group.as_ref());
            group.clone_from(&choice.group);
            let mut title = Line::new();
            if self.has_numbers() {
                title.push(format!("{}  ", index + 1), Style::DIM);
            }
            title.append(choice.title.clone());
            let entry = Entry::new(index, title).detail(choice.detail.as_str());
            entries.push(entry.heading(heading));
        }
        self.list.replace(entries, |a, b| a == b);
    }

    /// Rows above the list: the search field and the empty one below it.
    fn above(&self) -> usize {
        if self.is_searchable {
            2
        } else {
            0
        }
    }

    pub fn draw(&mut self, session: &mut Session) -> std::io::Result<()> {
        let (width, height) = session.room();
        let mut lines = Vec::new();
        let mut cursor = None;
        if self.is_searchable {
            let (line, column) = search_line(&self.filter, &chat::TYPE_TO_SEARCH, width);
            cursor = Some(Cursor { row: 0, column });
            lines.extend([line, Line::new()]);
        }
        let height = self.rows.clamp(1, height - self.above());
        let mut list = self.list.lines(width, height, session.theme);
        list.resize(height, Line::new());
        lines.extend(list);
        let panel = Panel::new(self.title.as_str())
            .with(lines)
            .keys(self.keys.get())
            .cursor(cursor);
        self.place = session.show(panel)?;
        Ok(())
    }

    /// Takes in what the person did. `press` gets the keys the menu has no use for.
    pub fn step(&mut self, event: Event, press: impl Fn(&mut Self, KeyEvent)) -> Step {
        match event {
            Event::Key(key) if key.code == KeyCode::Esc || is_interrupt(key) => {
                return Step::Cancel
            }
            Event::Key(key) if key.code == KeyCode::Enter => {
                if self.selected().is_some() {
                    return Step::Choose;
                }
            }
            Event::Key(key) => match key.code {
                KeyCode::Char(c @ '1'..='9') if self.has_numbers() => {
                    let index = c as usize - '1' as usize;
                    if index < self.choices.len() {
                        self.list.select(|it| *it == index);
                        return Step::Choose;
                    }
                }
                _ if !self.press(key) => press(self, key),
                _ => {}
            },
            Event::Paste(text) if self.is_searchable => {
                self.filter.insert(&text);
                self.refresh();
            }
            Event::Mouse(mouse) => {
                let above = self.above();
                match point_at(&mut self.list, self.place, above, mouse) {
                    Pointed::Nothing => {}
                    Pointed::Outside => return Step::Cancel,
                    Pointed::Chosen => return Step::Choose,
                }
            }
            _ => {}
        }
        Step::Go
    }

    /// Lets the person choose while nothing else goes on.
    pub async fn choose(
        &mut self,
        session: &mut Session,
        press: impl Fn(&mut Self, KeyEvent),
    ) -> std::io::Result<Option<&T>> {
        loop {
            self.draw(session)?;
            match self.step(session.next().await?, &press) {
                Step::Go => {}
                Step::Cancel => return Ok(None),
                Step::Choose => return Ok(self.selected().map(|choice| &choice.value)),
            }
        }
    }
}

/// What comes of something the person did in a menu.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Step {
    Go,
    Cancel,
    Choose,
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
