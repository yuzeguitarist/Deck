//! A few fields to fill in, and waiting for what comes of it.

use std::future::Future;
use std::time::Instant;

use crossterm::event::{Event, KeyCode, KeyModifiers};

use super::{is_interrupt, spinner, Field, TICK};
use crate::term::{width, Color, Cursor, Line, Session, Style};
use crate::text::accounts;

pub struct Form {
    title: String,
    rows: Vec<Row>,
    focus: usize,
    /// What was wrong with the last try.
    pub problem: Option<String>,
}

struct Row {
    label: String,
    field: Field,
    /// Shown while the field is empty.
    hint: String,
}

impl Form {
    pub fn new(title: impl Into<String>) -> Self {
        Self {
            title: title.into(),
            rows: Vec::new(),
            focus: 0,
            problem: None,
        }
    }

    pub fn field(mut self, label: &str, field: Field, hint: impl Into<String>) -> Self {
        self.rows.push(Row {
            label: label.to_string(),
            field,
            hint: hint.into(),
        });
        self
    }

    /// What was entered, without surrounding white space.
    pub fn value(&self, row: usize) -> &str {
        self.rows[row].field.text().trim()
    }

    /// Lets the person fill in the fields; false when they gave up.
    pub async fn fill(&mut self, session: &mut Session) -> std::io::Result<bool> {
        loop {
            self.draw(session)?;
            let last = self.rows.len() - 1;
            match session.next().await? {
                Event::Key(key) if key.code == KeyCode::Esc || is_interrupt(key) => {
                    return Ok(false);
                }
                Event::Key(key) => match key.code {
                    KeyCode::Enter if self.focus == last => return Ok(true),
                    KeyCode::Enter | KeyCode::Down => self.focus = (self.focus + 1).min(last),
                    KeyCode::Tab if key.modifiers.is_empty() => {
                        self.focus = (self.focus + 1) % self.rows.len();
                    }
                    KeyCode::Up | KeyCode::BackTab => self.focus = self.focus.saturating_sub(1),
                    KeyCode::Tab if key.modifiers.contains(KeyModifiers::SHIFT) => {
                        self.focus = self.focus.saturating_sub(1);
                    }
                    _ => {
                        self.rows[self.focus].field.press(key);
                    }
                },
                Event::Paste(text) => self.rows[self.focus].field.insert(&text),
                _ => {}
            }
        }
    }

    fn draw(&self, session: &mut Session) -> std::io::Result<()> {
        let columns = session.columns();
        let mut live = vec![
            Line::styled(self.title.as_str(), Style::BOLD).truncated(columns),
            Line::new(),
        ];
        let room = self.rows.iter().map(|row| width(&row.label)).max();
        let room = room.unwrap_or(0);
        let mut cursor = None;
        for (index, row) in self.rows.iter().enumerate() {
            let has_focus = index == self.focus;
            let mark = if has_focus { "› " } else { "  " };
            let mut line = Line::styled(mark, Style::PLAIN);
            let gap = room - width(&row.label) + 2;
            line.push(row.label.as_str(), Style::PLAIN);
            line.push(" ".repeat(gap), Style::PLAIN);
            let start = line.width();
            let (text, column) = row
                .field
                .shown(columns.saturating_sub(start + 1), Style::PLAIN);
            if row.field.is_empty() {
                line.push(row.hint.as_str(), Style::DIM);
            }
            line.append(text);
            if has_focus {
                cursor = Some(Cursor {
                    row: live.len(),
                    column: start + column,
                });
            }
            live.push(line.truncated(columns));
        }
        live.push(Line::new());
        if let Some(problem) = &self.problem {
            let line = Line::styled(problem.as_str(), Style::color(Color::Red));
            live.extend(line.wrapped(columns, &Line::new()));
        }
        live.push(Line::styled(accounts::FORM_KEYS.get(), Style::DIM).truncated(columns));
        session.draw_dialog(live, cursor)
    }
}

/// Shows `about` until `work` is done. Giving up drops `work`.
pub async fn wait<T>(
    session: &mut Session,
    about: &[Line],
    work: impl Future<Output = T>,
) -> std::io::Result<Option<T>> {
    let started = Instant::now();
    let mut clock = tokio::time::interval(TICK);
    tokio::pin!(work);
    loop {
        let columns = session.columns();
        let mut live = Vec::new();
        for (index, line) in about.iter().enumerate() {
            let mark = if index == 0 {
                spinner(started.elapsed())
            } else {
                " "
            };
            let mut row = Line::styled(format!("{mark} "), Style::color(Color::Cyan));
            row.append(line.clone());
            live.extend(row.wrapped(columns, &Line::from("  ")));
        }
        live.push(Line::new());
        live.push(Line::styled(accounts::ESC_CANCELS.get(), Style::DIM).truncated(columns));
        session.draw_dialog(live, None)?;
        tokio::select! {
            result = &mut work => return Ok(Some(result)),
            _ = clock.tick() => {}
            event = session.next() => {
                if let Event::Key(key) = event? {
                    if key.code == KeyCode::Esc || is_interrupt(key) {
                        return Ok(None);
                    }
                }
            }
        }
    }
}

/// Shows `about` until the person presses return, or gives up.
pub async fn agree(session: &mut Session, about: &[Line]) -> std::io::Result<bool> {
    loop {
        let columns = session.columns();
        let mut live = Vec::new();
        for line in about {
            live.extend(line.clone().wrapped(columns, &Line::from("  ")));
        }
        session.draw_dialog(live, None)?;
        if let Event::Key(key) = session.next().await? {
            if key.code == KeyCode::Enter {
                return Ok(true);
            }
            if key.code == KeyCode::Esc || is_interrupt(key) {
                return Ok(false);
            }
        }
    }
}
