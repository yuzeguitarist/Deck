//! A tool call that needs the person's yes.

use crossterm::event::{KeyCode, KeyEvent};

use crate::deck::{Approval, Verdict};
use crate::term::{Color, Cursor, Line, Style, Theme};
use crate::text::chat;
use crate::ui::{is_interrupt, preview_lines, Entry, Field, List};

/// How much of a long change is shown before the person asks for more.
const SHOWN: usize = 8;

pub struct Card {
    pub approval: Approval,
    answers: List<Verdict>,
    /// Rows above the answers when it was drawn last.
    above: usize,
    /// Whether all of a long change is shown.
    is_open: bool,
    /// What the AI should do instead, while the person writes it.
    instead: Option<Field>,
}

/// The answer, and what to do instead of what is not allowed.
pub type Reply = (Verdict, Option<String>);

impl Card {
    pub fn new(approval: Approval) -> Self {
        let scope = approval.scope.as_ref().unwrap_or(&approval.call.title);
        let for_chat = chat::ALLOW_FOR_CHAT.fill(&[scope]);
        let answer = |number: usize, verdict, text: &str| {
            let mut title = Line::styled(format!("{number}  "), Style::DIM);
            title.push(text, Style::PLAIN);
            Entry::new(verdict, title)
        };
        let answers = vec![
            answer(1, Verdict::Allow, chat::ALLOW.get()),
            answer(2, Verdict::AllowForChat, &for_chat),
            answer(3, Verdict::Deny, chat::DENY.get()),
        ];
        Self {
            approval,
            answers: List::new(answers),
            above: 0,
            is_open: false,
            instead: None,
        }
    }

    pub fn press(&mut self, key: KeyEvent) -> Option<Reply> {
        if let Some(field) = &mut self.instead {
            match key.code {
                KeyCode::Esc => self.instead = None,
                _ if is_interrupt(key) => return Some((Verdict::Deny, None)),
                KeyCode::Enter => {
                    let reason = field.text().trim().to_string();
                    return Some((Verdict::Deny, Some(reason).filter(|it| !it.is_empty())));
                }
                _ => {
                    field.press(key);
                }
            }
            return None;
        }
        if self.answers.press(key) {
            return None;
        }
        match key.code {
            KeyCode::Esc => Some((Verdict::Deny, None)),
            _ if is_interrupt(key) => Some((Verdict::Deny, None)),
            KeyCode::Enter => self.choose(),
            KeyCode::Char('y' | '1') => Some((Verdict::Allow, None)),
            KeyCode::Char('a' | '2') => Some((Verdict::AllowForChat, None)),
            KeyCode::Char('n' | '3') => {
                self.answers.select(|verdict| *verdict == Verdict::Deny);
                self.choose()
            }
            _ => None,
        }
    }

    pub fn paste(&mut self, text: &str) {
        if let Some(field) = &mut self.instead {
            field.insert(text);
        }
    }

    /// Takes the chosen answer. Before a no the person can say what to do instead.
    pub fn choose(&mut self) -> Option<Reply> {
        match self.answers.selected()? {
            Verdict::Deny => {
                self.instead.get_or_insert_with(Field::default);
                None
            }
            verdict => Some((*verdict, None)),
        }
    }

    pub fn toggle(&mut self) {
        self.is_open = !self.is_open;
    }

    /// Chooses the answer in a row; false when there is none.
    pub fn point(&mut self, row: usize) -> bool {
        row.checked_sub(self.above)
            .is_some_and(|row| self.answers.point(row))
    }

    /// The same for a mouse that only moves, unless the person writes.
    pub fn hover(&mut self, row: usize) {
        if self.instead.is_none() {
            self.point(row);
        }
    }

    /// What it would do, cut to fit, the question and the answers. Rows begin with two empty cells.
    pub fn lines(
        &mut self,
        width: usize,
        height: usize,
        theme: Theme,
    ) -> (Vec<Line>, Option<Cursor>) {
        let room = width.saturating_sub(4);
        let mut lines = Vec::new();
        if let Some(detail) = self.approval.unseen_detail() {
            lines.push(Line::styled(detail, Style::DIM).truncated(room));
        }
        let mut about = preview_lines(&self.approval.preview, room);
        let limit = height.saturating_sub(6 + lines.len()).max(2);
        let limit = if self.is_open {
            limit
        } else {
            limit.min(SHOWN)
        };
        if about.len() > limit {
            let left_out = about.len() - limit + 1;
            about.truncate(limit - 1);
            let text = chat::MORE_LINES.fill(&[&left_out]);
            about.push(Line::styled(text, Style::DIM));
        }
        lines.extend(about);
        if !lines.is_empty() {
            lines.push(Line::new());
        }
        lines.push(Line::from(chat::ALLOW_QUESTION.get()));
        let mut lines: Vec<Line> = lines.into_iter().map(|line| line.after(2)).collect();
        self.above = lines.len();
        lines.extend(self.answers.lines(width, 3, theme));
        let mut cursor = None;
        if let (Some(field), Some(last)) = (&self.instead, lines.last_mut()) {
            // In place of the third answer, as it is one.
            let mut row = Line::styled("› 3  ", Style::color(Color::TEAL).bold());
            let before = row.width();
            let (text, column) = field.shown(width.saturating_sub(before + 2), Style::PLAIN);
            if field.is_empty() {
                row.push(chat::INSTEAD.get(), Style::DIM);
            }
            row.append(text);
            *last = row.truncated(width).filled(width, theme.selection);
            cursor = Some(Cursor {
                row: self.above + 2,
                column: before + column,
            });
        }
        (lines, cursor)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::deck::{PreviewLine, ToolCall};
    use crossterm::event::KeyModifiers;

    fn card(preview: usize) -> Card {
        let line = |index| PreviewLine {
            kind: "removed".into(),
            text: format!("line {index}"),
        };
        Card::new(Approval {
            id: "1".into(),
            call: ToolCall {
                call: "1".into(),
                tool: "delete_clipboard".into(),
                title: "Delete".into(),
                state: "running".into(),
                ..ToolCall::default()
            },
            preview: (0..preview).map(line).collect(),
            scope: None,
        })
    }

    fn key(code: KeyCode) -> KeyEvent {
        KeyEvent::new(code, KeyModifiers::NONE)
    }

    #[test]
    fn keys_the_list_and_the_mouse_give_the_same_answers() {
        let yes = Some((Verdict::Allow, None));
        assert_eq!(card(0).press(key(KeyCode::Char('1'))), yes);
        assert_eq!(
            card(0).press(key(KeyCode::Esc)),
            Some((Verdict::Deny, None))
        );
        let mut card = card(2);
        assert_eq!(card.press(key(KeyCode::Down)), None);
        let for_chat = Some((Verdict::AllowForChat, None));
        assert_eq!(card.press(key(KeyCode::Enter)), for_chat);
        card.lines(40, 16, Theme::default());
        assert!(!card.point(0));
        assert!(card.point(4));
        assert_eq!(card.choose(), yes);
    }

    #[test]
    fn a_no_can_say_what_to_do_instead() {
        let mut it = card(0);
        assert_eq!(it.press(key(KeyCode::Char('3'))), None);
        for c in "only 1".chars() {
            assert_eq!(it.press(key(KeyCode::Char(c))), None);
        }
        let (lines, cursor) = it.lines(40, 16, Theme::default());
        assert!(lines.last().unwrap().text().contains("only 1"));
        assert_eq!(cursor.unwrap().column, 5 + 6);
        let reply = it.press(key(KeyCode::Enter));
        assert_eq!(reply, Some((Verdict::Deny, Some("only 1".into()))));
        let mut bare = card(0);
        bare.press(key(KeyCode::Char('n')));
        assert_eq!(bare.press(key(KeyCode::Enter)), Some((Verdict::Deny, None)));
    }

    #[test]
    fn a_long_change_leaves_room_for_the_answers() {
        let mut card = card(100);
        let (lines, _) = card.lines(40, 18, Theme::default());
        assert!(lines.len() <= 13, "{}", lines.len());
        assert!(lines.last().unwrap().text().contains('3'));
        card.toggle();
        assert!(card.lines(40, 18, Theme::default()).0.len() > lines.len());
    }
}
