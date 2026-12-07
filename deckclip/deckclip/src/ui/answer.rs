//! An answer while it is written: its text as formatted Markdown, the tools it uses, and what it is
//! doing. Finished parts are handed over once, to be printed for good.

use std::time::{Duration, Instant};

use crate::deck::{Approval, Attachment, ToolCall, TurnEvent};
use crate::markdown::MarkdownStream;
use crate::term::{Color, Line, Style, Theme};
use crate::text::chat;

/// Longer lines are tiring to read, and break badly when the terminal is made narrower.
const READABLE: usize = 100;

/// How often the live part is drawn while something is going on.
pub const TICK: Duration = Duration::from_millis(80);

pub struct AnswerView {
    text: MarkdownStream,
    running: Vec<ToolCall>,
    is_compacting: bool,
    started: Instant,
    /// What was printed last, so that parts of different kinds are set apart.
    above: Option<Part>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Part {
    Text,
    Tool,
}

impl AnswerView {
    pub fn new() -> Self {
        Self {
            text: MarkdownStream::default(),
            running: Vec::new(),
            is_compacting: false,
            started: Instant::now(),
            above: None,
        }
    }

    /// Takes in what happened and returns the lines that are final with it.
    pub fn take(&mut self, event: &TurnEvent, width: usize) -> Vec<Line> {
        match event {
            TurnEvent::Text(text) => {
                self.text.push(text);
                let lines = self.text.take_finished(readable(width));
                self.apart(Part::Text, lines)
            }
            TurnEvent::Tool(call) => self.take_tool(call, width),
            TurnEvent::Compacting { active, count } => {
                self.is_compacting = *active;
                let Some(count) = count else {
                    return Vec::new();
                };
                let mut lines = self.finish(width);
                let note = Line::styled(chat::SUMMARIZED.fill(&[count]), Style::DIM);
                lines.extend(self.apart(Part::Tool, vec![note]));
                lines
            }
            TurnEvent::Chat(_) | TurnEvent::Approval(_) | TurnEvent::Done(_) => Vec::new(),
        }
    }

    fn take_tool(&mut self, call: &ToolCall, width: usize) -> Vec<Line> {
        // What was said before the call is complete.
        let mut lines = self.finish(width);
        let known = self.running.iter().position(|it| it.call == call.call);
        match (call.state.as_str(), known) {
            ("running", Some(index)) => self.running[index] = call.clone(),
            ("running", None) => self.running.push(call.clone()),
            (_, known) => {
                known.map(|index| self.running.remove(index));
                lines.extend(self.apart(Part::Tool, vec![tool_line(call, width)]));
            }
        }
        lines
    }

    /// The rest of the text, when nothing more is coming for now.
    pub fn finish(&mut self, width: usize) -> Vec<Line> {
        let lines = self.text.finish(readable(width));
        let lines = self.apart(Part::Text, lines);
        self.text = MarkdownStream::default();
        lines
    }

    fn apart(&mut self, part: Part, mut lines: Vec<Line>) -> Vec<Line> {
        if lines.is_empty() {
            return lines;
        }
        if self.above.is_some_and(|above| above != part) {
            lines.insert(0, Line::new());
        }
        self.above = Some(part);
        lines
    }

    /// Whether there is anything of the answer above.
    pub fn has_printed(&self) -> bool {
        self.above.is_some()
    }

    /// The unfinished part as it looks now.
    pub fn unfinished(&self, width: usize) -> Vec<Line> {
        let mut lines = self.text.unfinished(readable(width));
        if !lines.is_empty() && self.above == Some(Part::Tool) {
            lines.insert(0, Line::new());
        }
        lines
    }

    /// The unfinished part and what is being done.
    pub fn live(&self, width: usize) -> Vec<Line> {
        let mut lines = self.unfinished(width);
        let mut status = Vec::new();
        if self.running.is_empty() {
            let doing = if self.is_compacting {
                &chat::SUMMARIZING
            } else if self.text.is_empty() {
                &chat::THINKING
            } else {
                &chat::WRITING
            };
            status.push(self.status(doing.get(), None));
        }
        for call in &self.running {
            status.push(self.status(&call.title, call.detail.as_deref()));
        }
        if !lines.is_empty() || self.above.is_some() {
            lines.push(Line::new());
        }
        lines.extend(status.into_iter().map(|line| line.truncated(width)));
        lines
    }

    fn status(&self, doing: &str, detail: Option<&str>) -> Line {
        let elapsed = self.started.elapsed();
        let mut line = Line::styled(format!("{} ", spinner(elapsed)), Style::color(Color::Cyan));
        line.push(doing, Style::PLAIN);
        if elapsed.as_secs() > 0 {
            line.push(format!("  {}", duration(elapsed)), Style::DIM);
        }
        if let Some(detail) = detail {
            line.push(format!("  {detail}"), Style::DIM);
        }
        line
    }
}

fn readable(width: usize) -> usize {
    width.min(READABLE)
}

pub fn spinner(elapsed: Duration) -> &'static str {
    const FRAMES: [&str; 10] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
    let frame = elapsed.as_millis() / TICK.as_millis();
    FRAMES[frame as usize % FRAMES.len()]
}

fn duration(elapsed: Duration) -> String {
    let seconds = elapsed.as_secs();
    match seconds / 60 {
        0 => format!("{seconds}s"),
        minutes => format!("{minutes}m {:02}s", seconds % 60),
    }
}

/// A tool call that ended, in one line.
pub fn tool_line(call: &ToolCall, width: usize) -> Line {
    let (mark, style) = match call.state.as_str() {
        "failed" => ("✗", Style::color(Color::Red)),
        "denied" => ("⊘", Style::color(Color::Yellow)),
        _ => ("✓", Style::color(Color::Green)),
    };
    let mut line = Line::styled(format!("{mark} "), style);
    line.push(call.title.as_str(), Style::PLAIN);
    if let Some(detail) = &call.detail {
        line.push(format!("  {detail}"), Style::DIM);
    }
    if let Some(outcome) = &call.outcome {
        line.push(format!("  · {outcome}"), Style::DIM);
    }
    line.truncated(width)
}

/// What the person wrote, set off from the answers.
pub fn user_message(
    text: &str,
    attachments: &[Attachment],
    width: usize,
    theme: Theme,
) -> Vec<Line> {
    let mut rows = Vec::new();
    let indent = Line::from("  ");
    for (index, line) in text.trim_end().split('\n').enumerate() {
        let mut row = Line::styled(if index == 0 { "› " } else { "  " }, Style::BOLD);
        row.push(line, Style::PLAIN);
        rows.extend(row.wrapped(readable(width), &indent));
    }
    for attachment in attachments {
        let name = attachment.display_text.split_whitespace();
        let name = name.collect::<Vec<_>>().join(" ");
        let row = Line::styled(format!("  + {name}"), Style::DIM);
        rows.push(row.truncated(readable(width)));
    }
    if theme.message.is_some() {
        let filled = |row: Line| row.filled(width, theme.message);
        rows = rows.into_iter().map(filled).collect();
    }
    rows
}

/// What a tool call that needs a yes would do.
pub fn approval_lines(approval: &Approval, width: usize) -> Vec<Line> {
    let mut title = Line::styled(approval.call.title.as_str(), Style::BOLD);
    let is_shown = |text: &&String| approval.preview.iter().any(|it| it.text.contains(*text));
    if let Some(detail) = approval.call.detail.as_ref().filter(|it| !is_shown(it)) {
        title.push(format!("  {detail}"), Style::DIM);
    }
    let mut lines = vec![title.truncated(width)];
    let indent = Line::from("    ");
    for line in &approval.preview {
        let (mark, style) = match line.kind.as_str() {
            "label" => ("", Style::DIM),
            "added" => ("+ ", Style::color(Color::Green)),
            "removed" => ("- ", Style::color(Color::Red)),
            "warning" => ("! ", Style::color(Color::Yellow)),
            _ => ("  ", Style::PLAIN),
        };
        for text in line.text.split('\n') {
            let row = Line::styled(format!("  {mark}{text}"), style);
            lines.extend(row.wrapped(readable(width), &indent));
        }
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(id: &str, state: &str) -> ToolCall {
        ToolCall {
            call: id.into(),
            tool: "search_clipboard".into(),
            title: "Search".into(),
            detail: Some("taxes".into()),
            state: state.into(),
            outcome: (state == "done").then(|| "3".into()),
        }
    }

    fn texts(lines: &[Line]) -> Vec<String> {
        lines.iter().map(Line::text).collect()
    }

    #[test]
    fn text_and_tools_are_set_apart_and_tools_stay_together() {
        let mut view = AnswerView::new();
        let mut printed = Vec::new();
        for event in [
            TurnEvent::Text("Let me look.".into()),
            TurnEvent::Tool(call("1", "running")),
            TurnEvent::Tool(call("2", "running")),
            TurnEvent::Tool(call("2", "done")),
            TurnEvent::Tool(call("1", "failed")),
            TurnEvent::Text("Found ".into()),
            TurnEvent::Text("it.".into()),
        ] {
            printed.extend(view.take(&event, 60));
        }
        printed.extend(view.finish(60));
        assert_eq!(
            texts(&printed),
            [
                "Let me look.",
                "",
                "✓ Search  taxes  · 3",
                "✗ Search  taxes",
                "",
                "Found it.",
            ]
        );
    }

    #[test]
    fn what_is_not_final_stays_in_the_live_part() {
        let mut view = AnswerView::new();
        assert!(view.take(&TurnEvent::Text("Half a".into()), 60).is_empty());
        assert_eq!(view.live(60)[0].text(), "Half a");
        view.take(&TurnEvent::Tool(call("1", "running")), 60);
        assert!(view.live(60).last().unwrap().text().contains("Search"));
        assert_eq!(view.live(8).last().unwrap().width(), 8);
    }

    #[test]
    fn messages_wrap_beside_their_mark() {
        let rows = user_message("one two three\nfour", &[], 10, Theme::default());
        assert_eq!(texts(&rows), ["› one two", "  three", "  four"]);
    }

    /// How long drawing takes while a long answer arrives. Run by scripts/bench-chat-performance.sh.
    #[test]
    #[ignore = "measures time"]
    fn chat_render_perf_report() {
        let kilobytes = std::env::var("DECKCLIP_PERF_KILOBYTES").ok();
        let size = kilobytes.and_then(|it| it.parse().ok()).unwrap_or(256) * 1024;
        let code = "let value = call(1, \"text\"); // why\n";
        for (name, start, part) in [
            (
                "paragraphs",
                "",
                "A sentence with **bold** words and `code` in it.\n\n",
            ),
            (
                "one paragraph",
                "",
                "A sentence that goes on and on without a break. ",
            ),
            ("list", "", "- An item with a [link](https://example.com)\n"),
            ("code block", "```rust\n", code),
            ("table", "| a | b |\n|---|---|\n", "| one cell | 另一格 |\n"),
        ] {
            let text = start.to_string() + &part.repeat(size / part.len());
            let characters: Vec<char> = text.chars().collect();
            let mut view = AnswerView::new();
            let (mut slowest, mut lines) = (Duration::ZERO, 0);
            let began = Instant::now();
            for piece in characters.chunks(12) {
                let started = Instant::now();
                let event = TurnEvent::Text(piece.iter().collect());
                lines += view.take(&event, 96).len();
                view.live(96);
                slowest = slowest.max(started.elapsed());
            }
            let total = began.elapsed();
            let pieces = characters.len().div_ceil(12) as u32;
            let average = total / pieces;
            println!("{name:<14} {total:>9.1?} in all, {average:>8.1?} a piece, {slowest:>8.1?} at most, {lines} lines");
        }
    }
}
