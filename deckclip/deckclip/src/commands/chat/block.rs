//! One part of a conversation: a message, a piece of an answer, a tool call, the output of a command.

use super::shell::Output;
use super::tools;
use crate::deck::{Attachment, ToolCall};
use crate::markdown::MarkdownStream;
use crate::term::{Color, Line, Style, Theme};
use crate::text::chat;

/// Cells between the edge of the column and the text in it.
pub const INSET: usize = 2;
/// Output lines shown while a command block is collapsed.
const SHOWN_OUTPUT: usize = 8;

/// What a click on the end of an answer does.
pub const COPY_ANSWER: &str = "deck:copy-answer";
pub const TRY_AGAIN: &str = "deck:try-again";

pub struct Block {
    pub content: Content,
    /// Whether a collapsible block is expanded.
    pub is_open: bool,
    /// The content as rows of text, without the inset.
    pub lines: Vec<Line>,
}

pub enum Content {
    /// What the person wrote.
    Message {
        /// Message id, once assigned by Deck.
        id: Option<String>,
        text: String,
        attachments: Vec<Attachment>,
    },
    /// What the AI wrote.
    Answer(Answer),
    /// What it did, or several things that it looked up.
    Tools(Vec<ToolCall>),
    /// A command the person ran, and its output once it ended.
    Shell {
        command: String,
        output: Option<Output>,
    },
    /// Below an answer that is complete, was stopped or failed.
    End {
        about: String,
        has_answer: bool,
        /// Whether the message above can be answered again.
        is_last: bool,
    },
    /// Between what the AI still sees and what was summarized.
    Divider(String),
    /// A notice that is not part of the conversation.
    Note {
        mark: &'static str,
        style: Style,
        text: String,
    },
}

#[derive(Default)]
pub struct Answer {
    pub source: String,
    stream: MarkdownStream,
    /// Number of leading lines that are final while text is streaming.
    finished: usize,
    is_complete: bool,
}

impl Block {
    pub fn new(content: Content) -> Self {
        Self {
            content,
            is_open: false,
            lines: Vec::new(),
        }
    }

    pub fn answer(source: &str) -> Self {
        Self::new(Content::Answer(Answer {
            source: source.to_string(),
            ..Answer::default()
        }))
    }

    pub fn note(mark: &'static str, style: Style, text: impl Into<String>) -> Self {
        let text = text.into();
        Self::new(Content::Note { mark, style, text })
    }

    /// Whether there is more to see than is shown.
    pub fn can_open(&self) -> bool {
        match &self.content {
            Content::Tools(calls) => tools::can_open(calls),
            Content::Shell { output, .. } => {
                let output = output.as_ref();
                output.is_some_and(|it| it.text.lines().count() > SHOWN_OUTPUT)
            }
            _ => false,
        }
    }

    pub fn is_message(&self) -> bool {
        matches!(self.content, Content::Message { .. })
    }

    /// Whether the person can choose it, to copy or open it.
    pub fn can_be_chosen(&self) -> bool {
        !matches!(
            self.content,
            Content::End { .. } | Content::Divider(_) | Content::Note { .. }
        )
    }

    /// Whether the block follows the previous one without a blank row.
    pub fn joins(&self, above: &Block) -> bool {
        // Only collapsed calls are grouped without a blank row.
        let is_line =
            |block: &Block| matches!(block.content, Content::Tools(_)) && block.lines.len() == 1;
        is_line(above) && is_line(self)
    }

    /// The text that copying the block yields.
    pub fn text(&self) -> String {
        match &self.content {
            Content::Message { text, .. } => text.clone(),
            Content::Answer(answer) => answer.source.trim().to_string(),
            Content::Shell { command, output } => match output {
                Some(output) => output.text.trim_end().to_string(),
                None => command.clone(),
            },
            Content::Tools(calls) => tools::text(calls),
            _ => String::new(),
        }
    }

    /// Works out the lines for a width.
    pub fn lay_out(&mut self, width: usize, theme: Theme) {
        let is_open = self.is_open;
        self.lines = match &mut self.content {
            Content::Answer(answer) => return answer.lay_out(width, theme, &mut self.lines),
            Content::Message {
                text, attachments, ..
            } => message_lines(text, attachments, width),
            Content::Tools(calls) => tools::lines(calls, is_open, width.max(8)),
            Content::Shell { command, output } => {
                shell_lines(command, output.as_ref(), is_open, width)
            }
            Content::End {
                about,
                has_answer,
                is_last,
            } => vec![end_line(about, *has_answer, *is_last, width)],
            Content::Divider(text) => {
                let line = Line::styled(format!("{text} "), Style::DIM).truncated(width);
                let rest = width.saturating_sub(line.width());
                let mut line = line;
                line.push("─".repeat(rest), Style::color(Color::Tone(22)));
                vec![line]
            }
            Content::Note { mark, style, text } => {
                let mut lines = Vec::new();
                for (index, text) in text.lines().enumerate() {
                    let mut line = match index {
                        0 => Line::styled(format!("{mark} "), *style),
                        _ => Line::from("  "),
                    };
                    line.push(text, Style::PLAIN);
                    lines.extend(line.wrapped(width, &Line::from("  ")));
                }
                lines
            }
        };
    }

    /// Adds to an answer.
    pub fn write(&mut self, text: &str, width: usize) {
        if let Content::Answer(answer) = &mut self.content {
            answer.source.push_str(text);
            answer.stream.push(text);
            answer.take_in(width, &mut self.lines);
        }
    }

    /// Nothing more is coming.
    pub fn complete(&mut self, width: usize) {
        if let Content::Answer(answer) = &mut self.content {
            answer.is_complete = true;
            answer.take_in(width, &mut self.lines);
        }
    }
}

impl Answer {
    fn lay_out(&mut self, width: usize, theme: Theme, lines: &mut Vec<Line>) {
        self.stream = MarkdownStream::new(theme);
        self.stream.push(&self.source);
        self.finished = 0;
        self.take_in(width, lines);
    }

    fn take_in(&mut self, width: usize, lines: &mut Vec<Line>) {
        lines.truncate(self.finished);
        if self.is_complete {
            lines.extend(self.stream.finish(width));
        } else {
            lines.extend(self.stream.take_finished(width));
        }
        self.finished = lines.len();
        lines.extend(self.stream.unfinished(width));
    }
}

fn message_lines(text: &str, attachments: &[Attachment], width: usize) -> Vec<Line> {
    let mut lines = Vec::new();
    for line in text.trim_end().split('\n') {
        lines.extend(Line::from(line).wrapped(width, &Line::new()));
    }
    if text.trim().is_empty() {
        lines.clear();
    }
    for attachment in attachments {
        let name = attachment.display_text.split_whitespace();
        let name = name.collect::<Vec<_>>().join(" ");
        lines.push(Line::styled(format!("+ {name}"), Style::DIM).truncated(width));
    }
    lines
}

fn shell_lines(command: &str, output: Option<&Output>, is_open: bool, width: usize) -> Vec<Line> {
    let mut line = Line::styled("! ", Style::color(Color::Magenta));
    line.push(command, Style::BOLD);
    let mut lines = line.wrapped(width, &Line::from("  "));
    let Some(output) = output else {
        return lines;
    };
    let all = output.text.lines().count();
    let shown = if is_open { all } else { SHOWN_OUTPUT };
    let room = width.saturating_sub(4);
    let mut printed = Vec::new();
    for text in output.text.lines().take(shown) {
        let line = Line::styled(text, Style::DIM);
        if is_open {
            printed.extend(line.wrapped(room, &Line::new()));
        } else {
            printed.push(line.truncated(room));
        }
    }
    if all > shown {
        let text = chat::MORE_LINES.fill(&[&(all - shown)]);
        printed.push(Line::from(text));
    }
    if let Some(code) = output.code.filter(|code| *code != 0) {
        let text = chat::EXITED.fill(&[&code]);
        printed.push(Line::styled(text, Style::color(Color::Red)));
    }
    lines.extend(tools::hanging(printed));
    lines
}

fn end_line(about: &str, has_answer: bool, is_last: bool, width: usize) -> Line {
    let mut line = Line::styled(about, Style::DIM);
    let mut add = |text: &str, link: &str| {
        line.push(if line.is_empty() { "" } else { "   " }, Style::PLAIN);
        line.push_linked(text, Style::DIM, Some(link));
    };
    if has_answer {
        add(chat::COPY.get(), COPY_ANSWER);
    }
    if is_last {
        add(chat::TRY_AGAIN.get(), TRY_AGAIN);
    }
    line.truncated(width).behind_margin(width)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn texts(block: &Block) -> Vec<String> {
        block.lines.iter().map(Line::text).collect()
    }

    fn laid_out(content: Content, width: usize) -> Block {
        let mut block = Block::new(content);
        block.lay_out(width, Theme::default());
        block
    }

    #[test]
    fn an_answer_looks_the_same_in_pieces_and_after_a_change_of_width() {
        let source = "One **two**\n\n- three\n- four\n\n```\ncode\n```\n";
        let mut whole = Block::answer(source);
        whole.complete(40);
        whole.lay_out(40, Theme::default());
        let mut written = Block::answer("");
        written.lay_out(20, Theme::default());
        for piece in source.split_inclusive(' ') {
            written.write(piece, 20);
        }
        written.lay_out(40, Theme::default());
        written.complete(40);
        assert_eq!(texts(&written), texts(&whole));
        assert_eq!(texts(&whole).first().unwrap(), "One two");
    }

    #[test]
    fn long_output_is_cut_until_it_is_opened() {
        let output = Output {
            text: "line\n".repeat(30),
            code: Some(1),
        };
        let content = Content::Shell {
            command: "ls".into(),
            output: Some(output),
        };
        let mut block = laid_out(content, 40);
        assert!(block.can_open());
        assert_eq!(block.lines.len(), 1 + SHOWN_OUTPUT + 2);
        block.is_open = true;
        block.lay_out(40, Theme::default());
        assert_eq!(block.lines.len(), 1 + 30 + 1);
    }
}
