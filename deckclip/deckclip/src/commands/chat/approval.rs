//! A tool call that needs the person's yes.

use crossterm::event::{KeyCode, KeyEvent};

use crate::deck::{Approval, Verdict};
use crate::term::{Color, Line, Style, Theme};
use crate::text::chat;
use crate::ui::{approval_lines, is_interrupt, Entry, List};

pub struct Card {
    pub approval: Approval,
    answers: List<Verdict>,
}

impl Card {
    pub fn new(approval: Approval) -> Self {
        let answers = vec![
            Entry::new(Verdict::Allow, chat::ALLOW.get()).detail("y"),
            Entry::new(Verdict::AllowForChat, chat::ALLOW_FOR_CHAT.get()).detail("a"),
            Entry::new(Verdict::Deny, chat::DENY.get()).detail("n"),
        ];
        Self {
            approval,
            answers: List::new(answers),
        }
    }

    pub fn press(&mut self, key: KeyEvent) -> Option<Verdict> {
        if self.answers.press(key) {
            return None;
        }
        match key.code {
            _ if is_interrupt(key) => Some(Verdict::Deny),
            KeyCode::Enter => self.answers.selected().copied(),
            KeyCode::Char('y' | '1') => Some(Verdict::Allow),
            KeyCode::Char('a' | '2') => Some(Verdict::AllowForChat),
            KeyCode::Char('n' | '3') | KeyCode::Esc => Some(Verdict::Deny),
            _ => None,
        }
    }

    /// What it would do, cut to fit, and the answers.
    pub fn lines(&mut self, width: usize, height: usize, theme: Theme) -> Vec<Line> {
        let yellow = Style::color(Color::Yellow);
        let mut lines = vec![Line::styled("─".repeat(width), yellow)];
        let mut about = approval_lines(&self.approval, width.saturating_sub(1));
        let room = height.saturating_sub(7).max(3);
        if about.len() > room {
            let left_out = about.len() - room + 1;
            about.truncate(room - 1);
            let text = format!("  {}", chat::MORE_LINES.fill(&[&left_out]));
            about.push(Line::styled(text, Style::DIM));
        }
        lines.extend(about);
        lines.push(Line::new());
        lines.extend(self.answers.lines(width.min(56), 3, theme));
        lines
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
            call: ToolCall {
                call: "1".into(),
                tool: "delete_clipboard".into(),
                title: "Delete".into(),
                detail: None,
                state: "running".into(),
                outcome: None,
            },
            preview: (0..preview).map(line).collect(),
        })
    }

    #[test]
    fn keys_and_the_list_give_the_same_answers() {
        let key = |code| KeyEvent::new(code, KeyModifiers::NONE);
        assert_eq!(card(0).press(key(KeyCode::Char('y'))), Some(Verdict::Allow));
        assert_eq!(card(0).press(key(KeyCode::Esc)), Some(Verdict::Deny));
        let mut card = card(0);
        assert_eq!(card.press(key(KeyCode::Down)), None);
        assert_eq!(card.press(key(KeyCode::Enter)), Some(Verdict::AllowForChat));
    }

    #[test]
    fn a_long_change_leaves_room_for_the_answers() {
        let lines = card(100).lines(40, 16, Theme::default());
        assert!(lines.len() <= 16, "{}", lines.len());
        assert!(lines.last().unwrap().text().contains('n'));
    }
}
