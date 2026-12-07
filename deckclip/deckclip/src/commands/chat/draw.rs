//! How the chat looks: the answer as it comes, the composer, and what is going on below it.

use anyhow::Result;

use super::{ChatView, Popup};
use crate::cli::Permissions;
use crate::commands::accounts;
use crate::term::{width, Color, Cursor, Line, Style};
use crate::text::{app, chat, Text};

/// What stands before the text in the composer, and room for the cursor after it.
const MARGIN: usize = 3;

impl ChatView {
    pub(super) fn text_width(&self) -> usize {
        self.session.columns().saturating_sub(MARGIN)
    }

    /// The first lines of a session.
    pub(super) fn greet(&mut self, version: &str) {
        let card = ["╭─────╮", "│ ╭───┴─╮", "╰─┤     │", "  ╰─────╯"];
        let about = [
            Line::new(),
            Line::styled(format!("Deck {version}"), Style::BOLD),
            Line::styled(self.model(), Style::DIM),
            Line::new(),
        ];
        for (card, about) in card.into_iter().zip(about) {
            let mut line = Line::from(format!("{card}{}", " ".repeat(12 - width(card))));
            line.append(about);
            let line = line.truncated(self.session.columns());
            self.finished.push(line.without_trailing_space());
        }
    }

    pub(super) fn draw(&mut self) -> Result<()> {
        let (columns, rows) = (self.session.columns(), self.session.rows());
        let mut live = match &self.answer {
            // While the person is asked, the AI does nothing.
            Some(answer) if !self.approvals.is_empty() => answer.view.unfinished(columns),
            Some(answer) => answer.view.live(columns),
            None => Vec::new(),
        };
        live.push(Line::new());
        for draft in &self.queue {
            let words: Vec<&str> = draft.text.split_whitespace().collect();
            let text = format!("  {} {}", chat::QUEUED, words.join(" "));
            live.push(Line::styled(text, Style::DIM).truncated(columns));
        }
        let mut cursor = None;
        if let Some(card) = self.approvals.front_mut() {
            live.extend(card.lines(columns, rows, self.session.theme));
        } else {
            for attachment in &self.attached {
                let text = format!("  + {}", attachment.display_text);
                live.push(Line::styled(text, Style::DIM).truncated(columns));
            }
            let (composer, at) = self.composer_lines(columns, rows);
            cursor = Some(Cursor {
                row: live.len() + at.row,
                column: at.column,
            });
            live.extend(composer);
            live.extend(self.popup_lines(columns, rows));
        }
        let finished = std::mem::take(&mut self.finished);
        self.session.draw(finished, live, cursor)?;
        Ok(())
    }

    fn composer_lines(&self, columns: usize, rows: usize) -> (Vec<Line>, Cursor) {
        let height = (rows / 2).clamp(1, 12);
        let (text, at) = self.composer.lines(self.text_width(), height);
        let background = self.session.theme.message;
        // A box in a tone of its own, or lines where the terminal does not tell its background.
        let edge = if background.is_some() {
            Line::new().filled(columns, background)
        } else {
            Line::styled("─".repeat(columns), Style::DIM)
        };
        let is_shell = self.composer.text().starts_with('!');
        let mut lines = vec![edge.clone()];
        for (index, row) in text.into_iter().enumerate() {
            let mut line = match index {
                0 if is_shell => Line::styled("! ", Style::color(Color::Magenta)),
                0 => Line::styled("› ", Style::BOLD),
                _ => Line::from("  "),
            };
            if self.composer.is_empty() {
                line.push(self.hint().get(), Style::DIM);
            }
            line.append(row);
            let line = line.truncated(columns);
            lines.push(if background.is_some() {
                line.filled(columns, background)
            } else {
                line
            });
        }
        lines.push(edge);
        let cursor = Cursor {
            row: at.row + 1,
            column: at.column + 2,
        };
        (lines, cursor)
    }

    fn hint(&self) -> &'static Text {
        if self.answer.is_some() {
            &chat::HINT_WHILE_ANSWERING
        } else if self.chat.is_some() {
            &chat::HINT_NEXT
        } else {
            &chat::HINT_FIRST
        }
    }

    fn popup_lines(&mut self, columns: usize, rows: usize) -> Vec<Line> {
        let height = (rows / 3).clamp(3, 10);
        let theme = self.session.theme;
        match &mut self.popup {
            Popup::Commands(list) => list.lines(columns, height, theme),
            Popup::Clips(finder) => finder.lines(columns, height, theme),
            Popup::Keys => key_lines(columns),
            Popup::None | Popup::Dismissed => vec![self.status_line(columns)],
        }
    }

    /// The model, how full its context is and what it may do; or what there is to say right now.
    fn status_line(&self, columns: usize) -> Line {
        if let Some((notice, _)) = &self.notice {
            return Line::from(format!("  {notice}")).truncated(columns);
        }
        if self.states.is_none() {
            let text = format!("  {}", app::NOT_RUNNING);
            return Line::styled(text, Style::color(Color::Yellow)).truncated(columns);
        }
        let mut left = Line::styled("  ", Style::DIM);
        if self.state.selection.usable || self.options.model.is_some() {
            left.push(self.model(), Style::DIM);
        } else {
            left.push(chat::NO_ACCOUNT.get(), Style::color(Color::Yellow));
        }
        if self.context.tokens > 0 {
            let percent = self.context.percent();
            let style = if percent >= 80 {
                Style::color(Color::Yellow)
            } else {
                Style::DIM
            };
            left.push("  ·  ", Style::DIM);
            left.push(chat::CONTEXT.fill(&[&percent]), style);
        }
        if let Some((name, used)) = self.scarce_plan() {
            let text = format!("{name} {used:.0}%");
            left.push("  ·  ", Style::DIM);
            left.push(text, Style::color(Color::Yellow));
        }
        let (mode, style) = match self.permissions() {
            Permissions::Ask => (&chat::MODE_ASK, Style::DIM),
            Permissions::Auto => (&chat::MODE_AUTO, Style::DIM),
            Permissions::Full => (&chat::MODE_FULL, Style::color(Color::Yellow)),
        };
        let mut right = Line::styled(mode.get(), style);
        right.push("  ⇧⇥ ", Style::DIM);
        let left = left.truncated(columns.saturating_sub(right.width() + 2));
        let gap = columns.saturating_sub(left.width() + right.width());
        let mut line = left;
        line.push(" ".repeat(gap), Style::PLAIN);
        line.append(right);
        line.truncated(columns)
    }

    /// A limit of the chosen plan that is nearly used up.
    fn scarce_plan(&self) -> Option<(&str, f64)> {
        let account = self.state.account(&self.state.selection.provider)?;
        let windows = account.usage.as_ref()?.iter();
        let fullest = windows.max_by(|a, b| a.used.total_cmp(&b.used))?;
        (fullest.used >= 0.8).then_some((fullest.name.as_str(), fullest.used * 100.0))
    }

    fn model(&self) -> String {
        let Some(asked) = &self.options.model else {
            return accounts::describe(&self.state);
        };
        match &self.chat {
            Some(chat) if !chat.model.model_name.is_empty() => chat.model.model_name.clone(),
            _ => asked.clone(),
        }
    }
}

fn key_lines(columns: usize) -> Vec<Line> {
    let keys: [(&str, &Text); 12] = [
        ("/", &chat::KEY_COMMANDS),
        ("@", &chat::KEY_CLIPS),
        ("!", &chat::KEY_SHELL),
        ("⇧↵  ⌥↵  ⌃J", &chat::KEY_NEW_LINE),
        ("↑ ↓", &chat::KEY_EARLIER),
        ("⌃R", &chat::KEY_SEARCH),
        ("⌃V", &chat::KEY_PICTURE),
        ("⌃G", &chat::KEY_EDITOR),
        ("⇧⇥", &chat::KEY_PERMISSIONS),
        ("esc", &chat::KEY_STOP),
        ("⌃L", &chat::KEY_CLEAR),
        ("⌃C ⌃C", &chat::KEY_QUIT),
    ];
    let cell = |(key, about): &(&str, &Text), room: usize| {
        let mut line = Line::from(format!(
            "  {key}{}",
            " ".repeat(12usize.saturating_sub(width(key)))
        ));
        line.push(about.get(), Style::DIM);
        let line = line.truncated(room);
        let gap = room - line.width();
        let mut line = line;
        line.push(" ".repeat(gap), Style::PLAIN);
        line
    };
    if columns < 90 {
        return keys
            .iter()
            .map(|key| cell(key, columns).without_trailing_space())
            .collect();
    }
    let half = keys.len() / 2;
    let both = keys[..half].iter().zip(&keys[half..]);
    both.map(|(left, right)| {
        let mut line = cell(left, columns / 2);
        line.append(cell(right, columns / 2));
        line.without_trailing_space()
    })
    .collect()
}
