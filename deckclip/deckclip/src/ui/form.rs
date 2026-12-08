//! A few fields to fill in, and waiting for what comes of it.

use std::future::Future;
use std::time::Instant;

use crossterm::event::{Event, KeyCode, KeyModifiers};

use super::{drop, is_interrupt, Field, FRAME};
use crate::term::{width, Color, Cursor, Line, Panel, Session, Style};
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

    pub fn title(&self) -> &str {
        &self.title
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
        let (columns, _) = session.room();
        let mut lines = Vec::new();
        let room = self.rows.iter().map(|row| width(&row.label)).max();
        let room = room.unwrap_or(0);
        let mut cursor = None;
        for (index, row) in self.rows.iter().enumerate() {
            let has_focus = index == self.focus;
            let style = if has_focus { Style::BOLD } else { Style::DIM };
            let gap = room - width(&row.label) + 3;
            let mut line = Line::styled(format!("  {}", row.label), style);
            line.push(" ".repeat(gap), Style::PLAIN);
            let start = line.width();
            let space = columns.saturating_sub(start + 3);
            let (text, column) = row.field.shown(space, Style::PLAIN);
            if row.field.is_empty() {
                line.push(row.hint.as_str(), Style::DIM);
            }
            line.append(text);
            if has_focus {
                cursor = Some(Cursor {
                    row: lines.len(),
                    column: start + column,
                });
            }
            lines.push(line.truncated(columns));
        }
        if let Some(problem) = &self.problem {
            let line = Line::styled(format!("  {problem}"), Style::color(Color::Red));
            lines.push(Line::new());
            lines.extend(line.wrapped(columns.saturating_sub(2), &Line::from("  ")));
        }
        let keys = if self.focus + 1 == self.rows.len() {
            &accounts::FORM_END_KEYS
        } else {
            &accounts::FORM_KEYS
        };
        let panel = Panel::new(self.title.as_str())
            .with(lines)
            .keys(keys.get())
            .cursor(cursor);
        session.show(panel).map(|_| ())
    }
}

/// Shows `about` until `work` is done. Giving up drops `work`.
pub async fn wait<T>(
    session: &mut Session,
    title: &str,
    about: &[Line],
    work: impl Future<Output = T>,
) -> std::io::Result<Option<T>> {
    let started = Instant::now();
    let mut clock = tokio::time::interval(FRAME);
    tokio::pin!(work);
    loop {
        let mut mark = drop(started.elapsed());
        mark.push(" ", Style::PLAIN);
        let panel = Panel::new(title)
            .with(inset(about, &mark, session.room().0))
            .keys(accounts::ESC_CANCELS.get());
        session.show(panel)?;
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
pub async fn agree(
    session: &mut Session,
    title: &str,
    about: &[Line],
    keys: &str,
) -> std::io::Result<bool> {
    loop {
        let lines = inset(about, &Line::new(), session.room().0);
        session.show(Panel::new(title).with(lines).keys(keys))?;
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

/// The lines of a dialog, the first behind a mark.
fn inset(about: &[Line], mark: &Line, width: usize) -> Vec<Line> {
    let indent = Line::from(" ".repeat(2 + mark.width()));
    let mut lines = Vec::new();
    for (index, line) in about.iter().enumerate() {
        let mut row = indent.clone();
        if index == 0 {
            row = Line::from("  ");
            row.append(mark.clone());
        }
        row.append(line.clone());
        lines.extend(row.wrapped(width.saturating_sub(2), &indent));
    }
    lines
}
