//! Markdown that is still being written. What cannot change any more is handed over once, to be
//! printed for good; the rest is rendered again with every piece that arrives.

use pulldown_cmark::{CodeBlockKind, Event, Parser, Tag};

use super::highlight::Language;
use super::render::{code_bottom, code_lines, code_top, options, render};
use crate::term::{Line, Theme};

#[derive(Default)]
pub struct MarkdownStream {
    theme: Theme,
    /// What was written and is not handed over yet.
    tail: String,
    /// The fence of the code block the tail is in, once its first lines are handed over.
    open_fence: Option<Fence>,
    has_printed: bool,
    /// Whether an empty line goes before what comes next.
    needs_space: bool,
    /// True once `finished_part` confirmed `tail` is a single non-list/non-code block with no
    /// blank line, so nothing can settle until another `\n` arrives.
    wait_for_newline: bool,
}

struct Fence {
    /// The line that opened the block.
    opening: String,
    marker: char,
    length: usize,
}

impl Fence {
    /// What stands after the marks: the language, and what else the model wrote there.
    fn info(&self) -> &str {
        self.opening.trim_start_matches(self.marker).trim()
    }

    fn lines(&self, code: &str, width: usize, theme: Theme) -> Vec<Line> {
        code_lines(Language::named(self.info()), code, width, theme)
    }
}

impl MarkdownStream {
    pub fn new(theme: Theme) -> Self {
        Self {
            theme,
            ..Self::default()
        }
    }

    pub fn push(&mut self, text: &str) {
        if self.wait_for_newline && text.as_bytes().contains(&b'\n') {
            self.wait_for_newline = false;
        }
        self.tail.push_str(text);
    }

    pub fn is_empty(&self) -> bool {
        self.tail.trim().is_empty()
    }

    /// The lines that are final now.
    pub fn take_finished(&mut self, width: usize) -> Vec<Line> {
        if self.open_fence.is_none() && self.wait_for_newline {
            return Vec::new();
        }
        let mut lines = Vec::new();
        while let Some(part) = self.finished_part() {
            self.wait_for_newline = false;
            let text: String = self.tail.drain(..part.end).collect();
            self.print(&text[..part.shown], width, &mut lines);
            match part.next {
                Next::SameBlock => {}
                Next::Code(fence) => {
                    if let Some(top) = code_top(fence.info(), width, self.theme) {
                        self.add(vec![top], &mut lines);
                    }
                    self.open_fence = Some(fence);
                }
                Next::Block { needs_space } => {
                    if self.open_fence.take().is_some() {
                        lines.extend(code_bottom(width, self.theme));
                    }
                    self.needs_space = needs_space;
                }
            }
        }
        lines
    }

    /// All that is left, when the text is complete.
    pub fn finish(&mut self, width: usize) -> Vec<Line> {
        if !self.tail.ends_with('\n') {
            self.tail.push('\n');
        }
        let mut lines = self.take_finished(width);
        let rest = std::mem::take(&mut self.tail);
        self.print(&rest, width, &mut lines);
        if self.open_fence.is_some() {
            lines.extend(code_bottom(width, self.theme));
        }
        *self = Self {
            theme: self.theme,
            has_printed: self.has_printed,
            needs_space: true,
            ..Self::default()
        };
        lines
    }

    /// The unfinished end as it looks now.
    pub fn unfinished(&self, width: usize) -> Vec<Line> {
        if let Some(fence) = &self.open_fence {
            let mut lines = match self.tail.strip_suffix('\n').unwrap_or(&self.tail) {
                // Maybe the start of the line that ends the block.
                tail if tail.trim().chars().all(|c| c == fence.marker) => Vec::new(),
                tail => fence.lines(tail, width, self.theme),
            };
            lines.extend(code_bottom(width, self.theme));
            return lines;
        }
        let mut lines = render(&closed(&self.tail), width, self.theme);
        if !lines.is_empty() && self.needs_space && self.has_printed {
            lines.insert(0, Line::new());
        }
        lines
    }

    fn print(&mut self, part: &str, width: usize, lines: &mut Vec<Line>) {
        if part.trim_matches('\n').is_empty() && self.open_fence.is_none() {
            return;
        }
        let rendered = match &self.open_fence {
            Some(_) if part.is_empty() => return,
            Some(fence) => {
                let code = part.strip_suffix('\n').unwrap_or(part);
                fence.lines(code, width, self.theme)
            }
            None => render(part, width, self.theme),
        };
        self.add(rendered, lines);
    }

    fn add(&mut self, rendered: Vec<Line>, lines: &mut Vec<Line>) {
        if rendered.is_empty() {
            return;
        }
        if std::mem::take(&mut self.needs_space) && self.has_printed {
            lines.push(Line::new());
        }
        self.has_printed = true;
        lines.extend(rendered);
    }

    fn finished_part(&mut self) -> Option<Finished> {
        if let Some(fence) = &self.open_fence {
            return self.finished_code(fence);
        }
        // A single line without a newline can never settle a finished block, list item, or code fence.
        if !self.tail.as_bytes().contains(&b'\n') {
            self.wait_for_newline = true;
            return None;
        }
        let blocks = blocks(&self.tail);
        let Some(last) = blocks.last() else {
            return None;
        };
        if blocks.len() > 1 {
            let before = &blocks[blocks.len() - 2];
            let gap = self.tail[..last.start].trim_end_matches([' ', '\t']);
            // A line that has only begun can still turn out to belong to the block before it.
            let is_settled = gap.ends_with("\n\n") || self.tail[last.start..].contains('\n');
            return is_settled.then_some(Finished {
                end: last.start,
                shown: last.start,
                next: Next::Block {
                    // What a heading is about follows it directly.
                    needs_space: !matches!(before.kind, Kind::Heading),
                },
            });
        }
        match &last.kind {
            // Items before the last one are final.
            Kind::List(items) if items.len() > 1 => {
                let start = *items.last()?;
                let has_gap = self.tail[..start].ends_with("\n\n");
                Some(Finished {
                    end: start,
                    shown: start,
                    next: if has_gap {
                        Next::Block { needs_space: true }
                    } else {
                        Next::SameBlock
                    },
                })
            }
            Kind::Code => {
                // From here on the block is printed line by line.
                let line = self.tail[last.start..].find('\n')?;
                let opening = self.tail[last.start..=last.start + line].to_string();
                let marker = opening.chars().next()?;
                // Indented fences belong to a list item, which is printed as a whole.
                if marker != '`' && marker != '~' {
                    return None;
                }
                let length = opening.chars().take_while(|c| *c == marker).count();
                Some(Finished {
                    end: last.start + line + 1,
                    shown: 0,
                    next: Next::Code(Fence {
                        opening,
                        marker,
                        length,
                    }),
                })
            }
            Kind::Other => {
                if !self.tail.contains("\n\n") {
                    self.wait_for_newline = true;
                }
                None
            }
            _ => None,
        }
    }

    /// The complete lines of the open code block, with the line that closes it if it is there.
    fn finished_code(&self, fence: &Fence) -> Option<Finished> {
        let mut shown = 0;
        for line in self.tail.split_inclusive('\n') {
            if !line.ends_with('\n') {
                break;
            }
            let text = line.trim();
            if text.len() >= fence.length && text.chars().all(|c| c == fence.marker) {
                return Some(Finished {
                    end: shown + line.len(),
                    shown,
                    next: Next::Block { needs_space: true },
                });
            }
            shown += line.len();
        }
        (shown > 0).then_some(Finished {
            end: shown,
            shown,
            next: Next::SameBlock,
        })
    }
}

/// The part of the tail that cannot change any more.
struct Finished {
    end: usize,
    /// As much of it as is text; fences are not.
    shown: usize,
    next: Next,
}

/// What comes after it.
enum Next {
    /// More of the same block.
    SameBlock,
    Code(Fence),
    Block {
        needs_space: bool,
    },
}

struct Block {
    start: usize,
    kind: Kind,
}

enum Kind {
    /// Where each item starts.
    List(Vec<usize>),
    Code,
    Heading,
    Other,
}

/// The blocks at the top level of `source`.
fn blocks(source: &str) -> Vec<Block> {
    let mut found: Vec<Block> = Vec::new();
    let mut depth = 0;
    for (event, range) in Parser::new_ext(source, options()).into_offset_iter() {
        match event {
            Event::Start(tag) => {
                if depth == 0 {
                    let kind = match tag {
                        Tag::List(_) => Kind::List(Vec::new()),
                        Tag::CodeBlock(CodeBlockKind::Fenced(_)) => Kind::Code,
                        Tag::Heading { .. } => Kind::Heading,
                        _ => Kind::Other,
                    };
                    found.push(Block {
                        start: range.start,
                        kind,
                    });
                } else if depth == 1 && matches!(tag, Tag::Item) {
                    if let Some(Block {
                        kind: Kind::List(items),
                        ..
                    }) = found.last_mut()
                    {
                        items.push(range.start);
                    }
                }
                depth += 1;
            }
            Event::End(_) => depth -= 1,
            Event::Rule if depth == 0 => found.push(Block {
                start: range.start,
                kind: Kind::Other,
            }),
            _ => {}
        }
    }
    found
}

/// `source` with the marks closed that its last line has opened, so they are not shown as text
/// until the model has written their other half.
fn closed(source: &str) -> std::borrow::Cow<'_, str> {
    let line = match source.as_bytes().iter().rposition(|&b| b == b'\n') {
        Some(pos) => &source[pos + 1..],
        None => source,
    };
    let mut open: Vec<&str> = Vec::new();
    let bytes = line.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let mark = match bytes[i] {
            b'*' => {
                if i + 1 < bytes.len() && bytes[i + 1] == b'*' {
                    Some("**")
                } else {
                    Some("*")
                }
            }
            b'~' if i + 1 < bytes.len() && bytes[i + 1] == b'~' => Some("~~"),
            b'`' => Some("`"),
            _ => None,
        };
        match mark {
            Some(mark) if open.last() == Some(&mark) => {
                open.pop();
                i += mark.len();
            }
            Some(mark) => {
                let next = i + mark.len();
                // Inside code nothing else is a mark, and a star before a space is a star.
                if open.last() != Some(&"`") && bytes.get(next) != Some(&b' ') {
                    open.push(mark);
                }
                i = next;
            }
            None => i += 1,
        }
    }
    let unclosed_link = source.rfind("](").and_then(|start| {
        if !source[start..].as_bytes().contains(&b')') {
            source[..start].rfind('[').map(|text| (text, start))
        } else {
            None
        }
    });
    if open.is_empty() && unclosed_link.is_none() {
        return std::borrow::Cow::Borrowed(source);
    }
    let mut result = source.to_string();
    for mark in open.into_iter().rev() {
        if result.ends_with(mark) {
            // Nothing is inside the mark yet.
            result.truncate(result.len() - mark.len());
        } else {
            let kept = result.trim_end().len();
            result.truncate(kept);
            result.push_str(mark);
        }
    }
    // A link shows its text until its address is complete.
    if let Some(start) = result.rfind("](") {
        if !result[start..].contains(')') {
            if let Some(text) = result[..start].rfind('[') {
                let shown = result[text + 1..start].to_string();
                result.replace_range(text.., &shown);
            }
        }
    }
    std::borrow::Cow::Owned(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::term::Color;

    /// Writes `source` in pieces and returns what is printed for good.
    fn streamed(source: &str, piece: usize, width: usize, theme: Theme) -> Vec<String> {
        let mut stream = MarkdownStream::new(theme);
        let mut lines = Vec::new();
        let characters: Vec<char> = source.chars().collect();
        for piece in characters.chunks(piece) {
            stream.push(&piece.iter().collect::<String>());
            lines.extend(stream.take_finished(width));
        }
        lines.extend(stream.finish(width));
        lines.iter().map(Line::text).collect()
    }

    #[test]
    fn written_in_pieces_it_reads_like_written_at_once() {
        let source = include_str!("sample.md");
        let boxes = Theme {
            message: Some(Color::Tone(7)),
            ..Theme::default()
        };
        for (width, theme) in [(30, boxes), (80, boxes), (80, Theme::default())] {
            let whole = render(source, width, theme);
            let whole: Vec<String> = whole.iter().map(Line::text).collect();
            for piece in [1, 7, 50, 5000] {
                let streamed = streamed(source, piece, width, theme);
                assert_eq!(streamed, whole, "piece {piece}, width {width}");
            }
        }
    }

    #[test]
    fn code_is_printed_line_by_line() {
        let mut stream = MarkdownStream::default();
        stream.push("Look:\n\n```rust\nfn main() {\n    let");
        let printed: Vec<String> = stream.take_finished(40).iter().map(Line::text).collect();
        assert_eq!(printed, ["Look:", "", "fn main() {"]);
        assert_eq!(stream.unfinished(40)[0].text(), "    let");
        stream.push(" a = 1;\n}\n```\n\nDone.");
        let printed: Vec<String> = stream.take_finished(40).iter().map(Line::text).collect();
        assert_eq!(printed, ["    let a = 1;", "}"]);
        let rest: Vec<String> = stream.finish(40).iter().map(Line::text).collect();
        assert_eq!(rest, ["", "Done."]);
    }

    #[test]
    fn half_written_marks_are_not_shown() {
        let shown = |source: &str| {
            let mut stream = MarkdownStream::default();
            stream.push(source);
            let lines = stream.unfinished(60);
            lines.iter().map(Line::text).collect::<Vec<_>>().join("\n")
        };
        assert_eq!(shown("This is **bo"), "This is bo");
        assert_eq!(shown("This is **"), "This is");
        assert_eq!(shown("Run `deckclip re"), "Run deckclip re");
        assert_eq!(shown("See [the docs](https://deck"), "See the docs");
        assert_eq!(shown("2 * 3 = 6"), "2 * 3 = 6");
        assert_eq!(shown("**done** and"), "done and");
    }

    #[test]
    fn empty_lines_in_code_survive() {
        let source = "```\na\n\n\nb\n```\n";
        assert_eq!(
            streamed(source, 1, 40, Theme::default()),
            ["a", "", "", "b"]
        );
    }
}
