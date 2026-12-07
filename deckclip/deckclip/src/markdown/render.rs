//! Markdown as lines. Text starts at the left edge and code has nothing around it, so what is
//! copied from the terminal can be used as it is.

use pulldown_cmark::{CodeBlockKind, Event, HeadingLevel, Options, Parser, Tag, TagEnd};

use super::highlight::{highlight, Language};
use super::table::Table;
use crate::term::{Color, Line, Style};

const CODE: Style = Style::color(Color::Cyan);

pub(super) fn options() -> Options {
    Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS
}

/// `source` as lines of at most `width` cells.
pub fn render(source: &str, width: usize) -> Vec<Line> {
    let mut renderer = Renderer::new(width);
    for (event, range) in Parser::new_ext(source, options()).into_offset_iter() {
        renderer.read(event, &source[range]);
    }
    renderer.lines
}

/// Code as it was written, in colour. Only lines wider than the terminal are broken.
pub(super) fn code_lines(language: Language, code: &str, width: usize) -> Vec<Line> {
    let lines = highlight(language, code).into_iter();
    lines
        .flat_map(|line| line.wrapped(width, &Line::new()))
        .collect()
}

/// A list or quote around the text being read.
struct Container {
    /// Starts the first row of the next paragraph, the list item's marker; used once.
    marker: Option<Line>,
    /// Starts every other row.
    indent: Line,
    kind: ContainerKind,
}

enum ContainerKind {
    Quote,
    /// The number of the next item, for numbered lists.
    List(Option<u64>),
    Item,
}

struct Renderer {
    width: usize,
    lines: Vec<Line>,
    containers: Vec<Container>,
    text: Line,
    styles: Vec<Style>,
    links: Vec<String>,
    code: Option<(Language, String)>,
    table: Option<Table>,
    /// Whether the next block starts after an empty line.
    needs_space: bool,
}

impl Renderer {
    fn new(width: usize) -> Self {
        Self {
            width,
            lines: Vec::new(),
            containers: Vec::new(),
            text: Line::new(),
            styles: Vec::new(),
            links: Vec::new(),
            code: None,
            table: None,
            needs_space: false,
        }
    }

    fn read(&mut self, event: Event, source: &str) {
        match event {
            Event::Start(tag) => self.start(tag),
            Event::End(tag) => self.end(tag, source),
            Event::Text(text) => match &mut self.code {
                Some((_, code)) => code.push_str(&text),
                None => self.add(&text, Style::PLAIN),
            },
            Event::Code(text) => self.add(&text, CODE),
            Event::Html(text) | Event::InlineHtml(text) => {
                for (index, line) in text.trim_end_matches('\n').split('\n').enumerate() {
                    if index > 0 {
                        self.finish_paragraph();
                    }
                    self.add(line, Style::DIM);
                }
            }
            Event::SoftBreak => self.soft_break(),
            Event::HardBreak => self.finish_paragraph(),
            Event::Rule => {
                self.space();
                let line = Line::styled("─".repeat(self.room().min(24)), Style::DIM);
                self.put(line);
                self.needs_space = true;
            }
            Event::TaskListMarker(done) => {
                let (mark, style) = if done {
                    ("☑ ", Style::color(Color::Green))
                } else {
                    ("☐ ", Style::DIM)
                };
                if let Some(item) = self.containers.last_mut() {
                    item.marker = Some(Line::styled(mark, style));
                }
            }
            Event::FootnoteReference(text) | Event::InlineMath(text) | Event::DisplayMath(text) => {
                self.add(&text, Style::PLAIN);
            }
        }
    }

    fn start(&mut self, tag: Tag) {
        match tag {
            Tag::Paragraph => self.space(),
            Tag::Heading { level, .. } => {
                self.space();
                self.styles.push(if level <= HeadingLevel::H2 {
                    Style::BOLD.with(Style {
                        underline: level == HeadingLevel::H1,
                        ..Style::PLAIN
                    })
                } else {
                    Style::BOLD
                });
            }
            Tag::BlockQuote(_) => {
                self.space();
                self.needs_space = false;
                self.contain(ContainerKind::Quote, None, Line::styled("▎ ", Style::DIM));
            }
            Tag::CodeBlock(kind) => {
                self.space();
                let language = match &kind {
                    CodeBlockKind::Fenced(info) => Language::named(info),
                    CodeBlockKind::Indented => Language::Unknown,
                };
                self.code = Some((language, String::new()));
            }
            Tag::List(first) => {
                // The text of the item the list belongs to comes first.
                self.finish_paragraph();
                if self.containers.is_empty() {
                    self.space();
                }
                self.needs_space = false;
                self.contain(ContainerKind::List(first), None, Line::new());
            }
            Tag::Item => {
                let depth = self
                    .containers
                    .iter()
                    .filter(|it| matches!(it.kind, ContainerKind::List(_)))
                    .count();
                let marker = match self.containers.last_mut() {
                    Some(Container {
                        kind: ContainerKind::List(Some(number)),
                        ..
                    }) => {
                        *number += 1;
                        format!("{}. ", *number - 1)
                    }
                    _ => if depth % 2 == 1 { "• " } else { "◦ " }.to_string(),
                };
                let indent = " ".repeat(crate::term::width(&marker));
                self.contain(
                    ContainerKind::Item,
                    Some(Line::styled(marker, Style::DIM)),
                    Line::from(indent),
                );
            }
            Tag::Emphasis => self.styles.push(Style {
                italic: true,
                ..Style::PLAIN
            }),
            Tag::Strong => self.styles.push(Style::BOLD),
            Tag::Strikethrough => self.styles.push(Style {
                strike: true,
                ..Style::PLAIN
            }),
            Tag::Link { dest_url, .. } | Tag::Image { dest_url, .. } => {
                self.links.push(dest_url.to_string());
                // An address written out is told from text by nothing else.
                self.styles.push(Style {
                    underline: true,
                    ..Style::PLAIN
                });
            }
            Tag::Table(alignment) => {
                self.space();
                self.table = Some(Table::new(alignment));
            }
            Tag::HtmlBlock => self.space(),
            _ => {}
        }
    }

    fn end(&mut self, tag: TagEnd, source: &str) {
        match tag {
            TagEnd::Paragraph | TagEnd::HtmlBlock => {
                self.finish_paragraph();
                self.needs_space = true;
            }
            TagEnd::Heading(_) => {
                self.styles.pop();
                self.finish_paragraph();
                // What a heading is about follows it directly.
                self.needs_space = false;
            }
            TagEnd::BlockQuote(_) => {
                self.containers.pop();
                self.needs_space = true;
            }
            TagEnd::CodeBlock => {
                let code = self.code.take();
                if let Some((language, code)) = code.filter(|(_, code)| !code.is_empty()) {
                    for row in code_lines(language, code.trim_end_matches('\n'), self.room()) {
                        self.put(row);
                    }
                }
                self.needs_space = true;
            }
            TagEnd::List(_) => {
                self.containers.pop();
                self.needs_space = self.containers.is_empty();
            }
            TagEnd::Item => {
                self.finish_paragraph();
                self.containers.pop();
                // Items keep the distance they were written with.
                self.needs_space = source.ends_with("\n\n");
            }
            TagEnd::Emphasis | TagEnd::Strong | TagEnd::Strikethrough => {
                self.styles.pop();
            }
            TagEnd::Link | TagEnd::Image => {
                self.styles.pop();
                let link = self.links.pop();
                self.show_address(link);
            }
            TagEnd::TableCell => {
                let cell = std::mem::take(&mut self.text);
                if let Some(table) = &mut self.table {
                    table.add(cell);
                }
            }
            TagEnd::TableHead | TagEnd::TableRow => {
                if let Some(table) = &mut self.table {
                    table.end_row();
                }
            }
            TagEnd::Table => {
                if let Some(table) = self.table.take() {
                    for line in table.lines(self.room()) {
                        self.put(line);
                    }
                }
                self.needs_space = true;
            }
            _ => {}
        }
    }

    /// Terminals without clickable links would hide where a link leads.
    fn show_address(&mut self, link: Option<String>) {
        let Some(link) = link.filter(|_| !crate::term::links_are_clickable()) else {
            return;
        };
        if !self.text.text().ends_with(&link) {
            self.add(&format!(" ({link})"), Style::DIM);
        }
    }

    fn add(&mut self, text: &str, style: Style) {
        let style = self
            .styles
            .iter()
            .fold(Style::PLAIN, |all, next| all.with(*next))
            .with(style);
        self.text
            .push_linked(text, style, self.links.last().map(String::as_str));
    }

    /// Lines of a paragraph are one text. Between Chinese or Japanese characters no space belongs.
    fn soft_break(&mut self) {
        let ends_wide = self
            .text
            .text()
            .chars()
            .last()
            .is_some_and(|c| c >= '\u{2E80}');
        if !ends_wide {
            self.add(" ", Style::PLAIN);
        }
    }

    fn finish_paragraph(&mut self) {
        if self.text.is_empty() {
            return;
        }
        let text = std::mem::take(&mut self.text);
        for row in text.wrapped(self.room(), &Line::new()) {
            self.put(row);
        }
    }

    fn contain(&mut self, kind: ContainerKind, marker: Option<Line>, indent: Line) {
        self.containers.push(Container {
            marker,
            indent,
            kind,
        });
    }

    fn room(&self) -> usize {
        let taken: usize = self.containers.iter().map(|it| it.indent.width()).sum();
        self.width.saturating_sub(taken).max(2)
    }

    /// Adds a row behind the marks of the lists and quotes it is in.
    fn put(&mut self, row: Line) {
        let mut line = Line::new();
        for container in &mut self.containers {
            line.append(
                container
                    .marker
                    .take()
                    .unwrap_or_else(|| container.indent.clone()),
            );
        }
        line.append(row);
        self.lines.push(line);
    }

    fn space(&mut self) {
        self.finish_paragraph();
        if std::mem::take(&mut self.needs_space) && !self.lines.is_empty() {
            // The empty line is still inside the quotes around it, but before a new item's marker.
            let mut line = Line::new();
            for container in self.containers.iter().take_while(|it| it.marker.is_none()) {
                line.append(container.indent.clone());
            }
            self.lines.push(line.without_trailing_space());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown(source: &str, width: usize) -> Vec<String> {
        render(source, width).iter().map(Line::text).collect()
    }

    #[test]
    fn blocks_are_an_empty_line_apart() {
        assert_eq!(
            shown("# Title\nText\n\nMore text\n\n---\n\nEnd", 40),
            [
                "Title",
                "Text",
                "",
                "More text",
                "",
                "────────────────────────",
                "",
                "End"
            ]
        );
    }

    #[test]
    fn lists_nest_and_wrap_under_their_text() {
        assert_eq!(
            shown("- one two three\n  - inner\n- [x] done\n- [ ] open", 10),
            ["• one two", "  three", "  ◦ inner", "☑ done", "☐ open"]
        );
        assert_eq!(shown("3. three\n4. four", 20), ["3. three", "4. four"]);
    }

    #[test]
    fn items_keep_the_distance_they_were_written_with() {
        assert_eq!(shown("- a\n\n- b", 20), ["• a", "", "• b"]);
        assert_eq!(
            shown("Intro\n\n- a\n- b\n\nOutro", 20),
            ["Intro", "", "• a", "• b", "", "Outro"]
        );
    }

    #[test]
    fn emphasis_code_and_links_are_styled_not_spelled() {
        let lines = render("a **b** `c` [d](https://e.example)", 60);
        assert!(lines[0].text().starts_with("a b c d"));
        let style = |text: &str| {
            let span = lines[0].spans.iter().find(|span| span.text == text);
            span.unwrap().style
        };
        assert!(style("b").bold);
        assert_eq!(style("c"), CODE);
        assert!(style("d").underline);
    }

    #[test]
    fn code_is_copied_as_it_was_written() {
        assert_eq!(
            shown("```swift\nlet a = 1\n\n  indented\n```", 40),
            ["let a = 1", "", "  indented"]
        );
    }

    #[test]
    fn quotes_have_a_bar_also_on_wrapped_rows() {
        assert_eq!(shown("> one two three", 9), ["▎ one two", "▎ three"]);
    }

    #[test]
    fn chinese_lines_join_without_a_space() {
        assert_eq!(shown("第一行\n第二行", 40), ["第一行第二行"]);
        assert_eq!(shown("first\nsecond", 40), ["first second"]);
    }

    #[test]
    fn nothing_is_wider_than_the_terminal() {
        let source = include_str!("sample.md");
        for width in [12, 20, 37, 80, 120] {
            for line in render(source, width) {
                assert!(line.width() <= width, "{:?} in {width}", line.text());
            }
        }
    }
}
