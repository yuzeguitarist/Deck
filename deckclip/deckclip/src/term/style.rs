//! Styled text: spans make lines, lines wrap to a width and turn into escape sequences.

use std::fmt::Write;

use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

use super::color::{Color, Ink, MUTED};

#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
pub struct Style {
    pub color: Option<Color>,
    pub background: Option<Color>,
    pub bold: bool,
    pub dim: bool,
    pub italic: bool,
    pub underline: bool,
    pub strike: bool,
    pub inverse: bool,
}

impl Style {
    pub const PLAIN: Style = Style {
        color: None,
        background: None,
        bold: false,
        dim: false,
        italic: false,
        underline: false,
        strike: false,
        inverse: false,
    };
    pub const BOLD: Style = Style {
        bold: true,
        ..Style::PLAIN
    };
    pub const DIM: Style = Style {
        dim: true,
        ..Style::PLAIN
    };

    pub const fn color(color: Color) -> Style {
        Style {
            color: Some(color),
            ..Style::PLAIN
        }
    }

    pub const fn on(self, background: Option<Color>) -> Style {
        Style { background, ..self }
    }

    pub const fn bold(self) -> Style {
        Style { bold: true, ..self }
    }

    /// This style with what `other` sets on top.
    pub fn with(self, other: Style) -> Style {
        Style {
            color: other.color.or(self.color),
            background: other.background.or(self.background),
            bold: self.bold || other.bold,
            dim: self.dim || other.dim,
            italic: self.italic || other.italic,
            underline: self.underline || other.underline,
            strike: self.strike || other.strike,
            inverse: self.inverse || other.inverse,
        }
    }

    fn write(self, out: &mut String, ink: Ink) {
        out.push_str("\x1b[0");
        // A colour that is known to be readable instead of half of whatever the text has.
        let is_muted = self.dim && self.color.is_none() && ink.ground.is_some();
        for (on, code) in [
            (self.bold, 1),
            (self.dim && !is_muted, 2),
            (self.italic, 3),
            (self.underline, 4),
            (self.inverse, 7),
            (self.strike, 9),
        ] {
            if on {
                let _ = write!(out, ";{code}");
            }
        }
        let color = self.color.or(is_muted.then_some(Color::Tone(MUTED)));
        if let Some(color) = color.or(ink.paints.then_some(Color::Tone(100))) {
            ink.text(color, out);
        }
        if let Some(color) = self.background.or(ink.paints.then_some(Color::Tone(0))) {
            ink.behind(color, out);
        }
        out.push('m');
    }
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Span {
    pub text: String,
    pub style: Style,
    /// Where a click on the text leads: an address, or `deck:` and what deckclip then does.
    pub link: Option<String>,
}

#[derive(Clone, PartialEq, Eq, Default, Debug)]
pub struct Line {
    pub spans: Vec<Span>,
    pub follows: Follows,
    /// Cells at the start that are not text: an indent, or the edge of a box.
    pub margin: usize,
}

/// How a row belongs to the one above it, so that what was wrapped is copied as it was written.
#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
pub enum Follows {
    #[default]
    LineBreak,
    Space,
    Nothing,
}

#[inline]
fn is_printable_ascii(bytes: &[u8]) -> bool {
    bytes.iter().all(|&b| (0x20..=0x7E).contains(&b))
}

#[inline]
fn is_ascii_not_first(b: u8) -> bool {
    matches!(
        b,
        b',' | b'.' | b':' | b';' | b'!' | b'?' | b')' | b']' | b'}' | b'%'
    )
}

#[inline]
fn is_ascii_not_last(b: u8) -> bool {
    matches!(b, b'(' | b'[' | b'{')
}

/// How many cells a text takes.
#[inline]
pub fn width(text: &str) -> usize {
    if is_printable_ascii(text.as_bytes()) {
        return text.len();
    }
    text.width()
}

/// The text with everything that could steer the terminal made visible instead. Answers and clips
/// can carry escape sequences, and those must not be obeyed.
pub fn harmless(text: &str) -> std::borrow::Cow<'_, str> {
    if is_printable_ascii(text.as_bytes()) {
        return text.into();
    }
    if !text.chars().any(char::is_control) {
        return text.into();
    }
    let mut clean = String::with_capacity(text.len() + 8);
    for c in text.chars() {
        match c {
            '\t' => clean.push_str("    "),
            '\r' => {}
            '\0'..='\u{1F}' => clean.extend(char::from_u32(0x2400 + c as u32)),
            '\u{7F}' => clean.push('␡'),
            c if c.is_control() => clean.push('\u{FFFD}'),
            c => clean.push(c),
        }
    }
    clean.into()
}

impl Line {
    pub fn new() -> Line {
        Line::default()
    }

    pub fn styled(text: impl Into<String>, style: Style) -> Line {
        let mut line = Line::new();
        line.push(text, style);
        line
    }

    pub fn push(&mut self, text: impl Into<String>, style: Style) {
        self.push_linked(text, style, None);
    }

    pub fn push_linked(&mut self, text: impl Into<String>, style: Style, link: Option<&str>) {
        let text = text.into();
        let text = match harmless(&text) {
            std::borrow::Cow::Borrowed(_) => text,
            std::borrow::Cow::Owned(clean) => clean,
        };
        if text.is_empty() {
            return;
        }
        match self.spans.last_mut() {
            Some(last) if last.style == style && last.link.as_deref() == link => {
                last.text.push_str(&text);
            }
            _ => self.spans.push(Span {
                text,
                style,
                link: link.map(str::to_string),
            }),
        }
    }

    pub fn push_spaces(&mut self, count: usize, style: Style) {
        if count == 0 {
            return;
        }
        match self.spans.last_mut() {
            Some(last) if last.style == style && last.link.is_none() => {
                last.text.reserve(count);
                for _ in 0..count {
                    last.text.push(' ');
                }
            }
            _ => {
                let mut text = String::with_capacity(count);
                for _ in 0..count {
                    text.push(' ');
                }
                self.spans.push(Span {
                    text,
                    style,
                    link: None,
                });
            }
        }
    }

    fn push_clean_span(&mut self, span: Span) {
        if span.text.is_empty() {
            return;
        }
        match self.spans.last_mut() {
            Some(last) if last.style == span.style && last.link == span.link => {
                last.text.push_str(&span.text);
            }
            _ => self.spans.push(span),
        }
    }

    pub fn append(&mut self, other: Line) {
        for span in other.spans {
            self.push_linked(span.text, span.style, span.link.as_deref());
        }
    }

    pub fn width(&self) -> usize {
        self.spans.iter().map(|span| width(&span.text)).sum()
    }

    pub fn is_empty(&self) -> bool {
        self.spans.is_empty()
    }

    pub fn text(&self) -> String {
        self.spans.iter().map(|span| span.text.as_str()).collect()
    }

    /// The line with `background` behind all of it, filled up to `width`.
    pub fn filled(mut self, width: usize, background: Option<Color>) -> Line {
        for span in &mut self.spans {
            span.style.background = span.style.background.or(background);
        }
        let missing = width.saturating_sub(self.width());
        self.push_spaces(missing, Style::PLAIN.on(background));
        self
    }

    /// The part that fits into `width`, ending in an ellipsis when something was left out.
    pub fn truncated(self, limit: usize) -> Line {
        if self.width() <= limit {
            return self;
        }
        let mut line = Line::new()
            .following(self.follows)
            .behind_margin(self.margin);
        let mut room = limit.saturating_sub(1);
        for span in self.spans {
            let mut part = String::new();
            let mut full = false;
            for cluster in span.text.graphemes(true) {
                let cells = width(cluster);
                if cells > room {
                    full = true;
                    break;
                }
                room -= cells;
                part.push_str(cluster);
            }
            let style = span.style;
            line.push_linked(part, style, span.link.as_deref());
            if full {
                if limit > 0 {
                    line.push("…", style);
                }
                break;
            }
        }
        line
    }

    pub fn following(mut self, follows: Follows) -> Line {
        self.follows = follows;
        self
    }

    pub fn behind_margin(mut self, margin: usize) -> Line {
        self.margin = margin;
        self
    }

    /// What is in the cells from `start` to before `end`. Half of a wide character is a space.
    pub fn cells(&self, start: usize, end: usize) -> Line {
        let mut part = Line::new();
        let mut at = 0;
        for span in &self.spans {
            let mut text = String::new();
            for cluster in span.text.graphemes(true) {
                let (from, to) = (at, at + width(cluster));
                at = to;
                if to <= start || from >= end {
                    // Zero-width characters stay with the preceding character.
                    if from == to && from > start && from < end {
                        text.push_str(cluster);
                    }
                } else if from >= start && to <= end {
                    text.push_str(cluster);
                } else {
                    text.push_str(&" ".repeat(to.min(end) - from.max(start)));
                }
            }
            part.push_linked(text, span.style, span.link.as_deref());
        }
        part
    }

    /// The line with `other` in place of what was in its cells from `column` on.
    pub fn with(self, column: usize, other: Line) -> Line {
        let end = column + other.width();
        let mut line = self.cells(0, column).filled(column, None);
        line.append(other);
        line.append(self.cells(end, usize::MAX));
        line
    }

    /// The line with every style changed.
    pub fn styled_by(mut self, change: impl Fn(Style) -> Style) -> Line {
        for span in &mut self.spans {
            span.style = change(span.style);
        }
        self
    }

    /// The line with empty cells before it.
    pub fn after(self, cells: usize) -> Line {
        let (follows, margin) = (self.follows, self.margin);
        let mut line = Line::from(" ".repeat(cells));
        line.append(self);
        line.following(follows).behind_margin(margin + cells)
    }

    /// Where a click on this cell leads.
    pub fn link_at(&self, column: usize) -> Option<&str> {
        let mut at = 0;
        self.spans.iter().find_map(|span| {
            let start = at;
            at += width(&span.text);
            let is_hit = (start..at).contains(&column);
            span.link.as_deref().filter(|_| is_hit)
        })
    }

    pub fn without_trailing_space(mut self) -> Line {
        while let Some(last) = self.spans.last_mut() {
            let kept = last.text.trim_end().len();
            last.text.truncate(kept);
            if !last.text.is_empty() {
                break;
            }
            self.spans.pop();
        }
        self
    }

    /// The line as rows of at most `width` cells, broken between words where possible. `indent`
    /// starts every row but the first.
    pub fn wrapped(mut self, limit: usize, indent: &Line) -> Vec<Line> {
        if indent.is_empty() && self.width() <= limit.max(2) {
            self.margin = 0;
            return vec![self];
        }
        Wrapper::new(limit, indent).wrap(self)
    }

    /// Escape sequences and text. Without colours only the text.
    pub fn write(&self, out: &mut String, ink: Ink) {
        let mut current = Style::PLAIN;
        for span in &self.spans {
            write_styled_span(
                out,
                &span.text,
                span.style,
                span.link.as_deref(),
                ink,
                &mut current,
            );
        }
        if current != Style::PLAIN || ink.paints {
            out.push_str("\x1b[0m");
        }
    }

    /// Writes the line truncated to `limit` cells (optionally padded with spaces when `fill` is
    /// true) directly into `out`, returning whether the written cells reach `limit`.
    pub fn write_truncated(&self, out: &mut String, limit: usize, ink: Ink, fill: bool) -> bool {
        let total_width = self.width();
        if total_width <= limit {
            let missing = if fill { limit - total_width } else { 0 };
            if missing == 0 {
                self.write(out, ink);
                return total_width >= limit;
            }
            let mut current = Style::PLAIN;
            let last_index = self.spans.len().saturating_sub(1);
            let mut merged_tail = false;
            for (index, span) in self.spans.iter().enumerate() {
                if index == last_index && span.style == Style::PLAIN && span.link.is_none() {
                    if ink.colors && (span.style != current || ink.paints) {
                        span.style.write(out, ink);
                        current = span.style;
                    }
                    out.push_str(&span.text);
                    push_n_spaces(out, missing);
                    merged_tail = true;
                } else {
                    write_styled_span(
                        out,
                        &span.text,
                        span.style,
                        span.link.as_deref(),
                        ink,
                        &mut current,
                    );
                }
            }
            if !merged_tail {
                if ink.colors && (Style::PLAIN != current || ink.paints) {
                    Style::PLAIN.write(out, ink);
                    current = Style::PLAIN;
                }
                push_n_spaces(out, missing);
            }
            if current != Style::PLAIN || ink.paints {
                out.push_str("\x1b[0m");
            }
            return true;
        }

        if limit == 0 {
            if ink.paints {
                out.push_str("\x1b[0m");
            }
            return true;
        }

        let mut room = limit - 1;
        let mut written = 0usize;
        let mut current = Style::PLAIN;
        let mut last_style = Style::PLAIN;
        let mut last_unlinked = false;
        let mut has_emitted_span = false;

        for span in &self.spans {
            let text = span.text.as_str();
            let (fit_bytes, fit_cells, full) = if is_printable_ascii(text.as_bytes()) {
                if text.len() <= room {
                    (text.len(), text.len(), false)
                } else {
                    (room, room, true)
                }
            } else {
                let mut bytes = 0usize;
                let mut cells_used = 0usize;
                let mut hit_limit = false;
                for cluster in text.graphemes(true) {
                    let cells = width(cluster);
                    if cells > room - cells_used {
                        hit_limit = true;
                        break;
                    }
                    cells_used += cells;
                    bytes += cluster.len();
                }
                (bytes, cells_used, hit_limit)
            };

            let prefix = &text[..fit_bytes];
            room -= fit_cells;
            written += fit_cells;

            if full {
                let missing = if fill {
                    limit.saturating_sub(written + 1)
                } else {
                    0
                };
                let merge_ellipsis = !prefix.is_empty() && span.link.is_none();
                let merge_fill = missing > 0 && span.style == Style::PLAIN;
                if merge_ellipsis {
                    if ink.colors && (span.style != current || ink.paints) {
                        span.style.write(out, ink);
                        current = span.style;
                    }
                    out.push_str(prefix);
                    out.push('…');
                    if merge_fill {
                        push_n_spaces(out, missing);
                    }
                } else {
                    if !prefix.is_empty() {
                        write_styled_span(
                            out,
                            prefix,
                            span.style,
                            span.link.as_deref(),
                            ink,
                            &mut current,
                        );
                    }
                    if merge_fill {
                        if ink.colors && (span.style != current || ink.paints) {
                            span.style.write(out, ink);
                            current = span.style;
                        }
                        out.push('…');
                        push_n_spaces(out, missing);
                    } else {
                        write_styled_span(out, "…", span.style, None, ink, &mut current);
                    }
                }
                if missing > 0 && !merge_fill {
                    if ink.colors && (Style::PLAIN != current || ink.paints) {
                        Style::PLAIN.write(out, ink);
                        current = Style::PLAIN;
                    }
                    push_n_spaces(out, missing);
                }
                written += 1 + missing;
                break;
            } else if !prefix.is_empty() {
                write_styled_span(
                    out,
                    prefix,
                    span.style,
                    span.link.as_deref(),
                    ink,
                    &mut current,
                );
                last_style = span.style;
                last_unlinked = span.link.is_none();
                has_emitted_span = true;
            }
        }

        if fill && written < limit {
            let missing = limit - written;
            if !(has_emitted_span && last_style == Style::PLAIN && last_unlinked)
                && ink.colors
                && (Style::PLAIN != current || ink.paints)
            {
                Style::PLAIN.write(out, ink);
                current = Style::PLAIN;
            }
            push_n_spaces(out, missing);
            written = limit;
        }

        if current != Style::PLAIN || ink.paints {
            out.push_str("\x1b[0m");
        }
        written >= limit
    }
}

#[inline]
fn push_n_spaces(out: &mut String, count: usize) {
    out.reserve(count);
    for _ in 0..count {
        out.push(' ');
    }
}

#[inline]
fn write_styled_span(
    out: &mut String,
    text: &str,
    style: Style,
    link: Option<&str>,
    ink: Ink,
    current: &mut Style,
) {
    if ink.colors && (style != *current || ink.paints) {
        style.write(out, ink);
        *current = style;
    }
    match link {
        // An address that could end the sequence early is not one to click.
        Some(link)
            if ink.colors && !link.starts_with("deck:") && !link.chars().any(char::is_control) =>
        {
            let _ = write!(out, "\x1b]8;;{link}\x1b\\{text}\x1b]8;;\x1b\\");
        }
        _ => out.push_str(text),
    }
}

impl From<&str> for Line {
    fn from(text: &str) -> Line {
        Line::styled(text, Style::PLAIN)
    }
}

impl From<String> for Line {
    fn from(text: String) -> Line {
        Line::styled(text, Style::PLAIN)
    }
}

/// Characters that may not start a row in Chinese, Japanese and Korean text.
const NOT_FIRST: &str =
    "、。，．：；！？）」』】〕〉》”’…—～·,.:;!?)]}%ー々ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮ";
/// Characters that may not end one.
const NOT_LAST: &str = "（「『【〔〈《“‘([{";

struct Wrapper<'a> {
    limit: usize,
    indent: &'a Line,
    indent_width: usize,
    max_word_width: usize,
    rows: Vec<Line>,
    row: Line,
    row_width: usize,
    /// The word being read: its pieces, and its width.
    word: Vec<Span>,
    word_width: usize,
    /// Whether the row ends at a space that no longer fits on it.
    drops_space: bool,
}

impl<'a> Wrapper<'a> {
    fn new(limit: usize, indent: &'a Line) -> Self {
        let indent_width = indent.width();
        // Room for the indent and at least one wide character.
        let limit = limit.max(indent_width + 2);
        Self {
            limit,
            indent,
            indent_width,
            max_word_width: limit - indent_width,
            rows: Vec::new(),
            row: Line::new(),
            row_width: 0,
            word: Vec::new(),
            word_width: 0,
            drops_space: false,
        }
    }

    fn wrap(mut self, line: Line) -> Vec<Line> {
        let mut prev_is_space = true;
        let mut prev_is_ideograph = false;
        let mut prev_not_last = false;
        self.row.follows = line.follows;
        for span in &line.spans {
            if is_printable_ascii(span.text.as_bytes()) {
                let bytes = span.text.as_bytes();
                let mut i = 0;
                while i < bytes.len() {
                    if bytes[i] == b' ' {
                        self.end_word();
                        self.push_word_slice(" ", span);
                        self.word_width += 1;
                        self.end_space();
                        prev_is_space = true;
                        prev_is_ideograph = false;
                        prev_not_last = false;
                        i += 1;
                        continue;
                    }
                    let breaks_here = prev_is_space
                        || (prev_is_ideograph && !prev_not_last && !is_ascii_not_first(bytes[i]));
                    if breaks_here {
                        self.end_word();
                    }
                    let mut end = i + 1;
                    while end < bytes.len() && bytes[end] != b' ' {
                        end += 1;
                    }
                    let mut pos = i;
                    while pos < end {
                        if self.word_width >= self.max_word_width {
                            self.end_word();
                        }
                        let avail = self.max_word_width - self.word_width;
                        let take = (end - pos).min(avail);
                        self.push_word_slice(&span.text[pos..pos + take], span);
                        self.word_width += take;
                        pos += take;
                    }
                    prev_is_space = false;
                    prev_is_ideograph = false;
                    prev_not_last = is_ascii_not_last(bytes[end - 1]);
                    i = end;
                }
                continue;
            }

            for cluster in span.text.graphemes(true) {
                let is_space = cluster.trim().is_empty();
                let is_ideo = !is_space && is_ideograph(cluster);
                // Words break at spaces. Characters of scripts without spaces are words of their own,
                // except next to punctuation that has to stay with them.
                let breaks_here = is_space
                    || prev_is_space
                    || ((is_ideo || prev_is_ideograph)
                        && !NOT_FIRST.contains(cluster)
                        && !prev_not_last);
                if breaks_here {
                    self.end_word();
                }
                self.add(cluster, span);
                if is_space {
                    self.end_space();
                }
                prev_is_space = is_space;
                prev_is_ideograph = is_ideo;
                prev_not_last = !is_space && NOT_LAST.contains(cluster);
            }
        }
        self.end_word();
        self.rows.push(self.row);
        self.rows
    }

    #[inline]
    fn push_word_slice(&mut self, text: &str, span: &Span) {
        match self.word.last_mut() {
            Some(last) if last.style == span.style && last.link == span.link => {
                last.text.push_str(text);
            }
            _ => self.word.push(Span {
                text: text.to_string(),
                style: span.style,
                link: span.link.clone(),
            }),
        }
    }

    fn add(&mut self, cluster: &str, span: &Span) {
        let cells = width(cluster);
        // A word longer than a row has to be cut somewhere.
        if self.word_width + cells > self.max_word_width {
            self.end_word();
        }
        self.push_word_slice(cluster, span);
        self.word_width += cells;
    }

    /// Puts the word on the row, or on the next one when it does not fit.
    fn end_word(&mut self) {
        if self.word.is_empty() {
            return;
        }
        if self.row_width + self.word_width > self.limit && self.row_width > 0 {
            self.next_row();
        }
        self.place();
    }

    /// A space stays with the row it ends and is dropped where the row is full.
    fn end_space(&mut self) {
        if self.row_width + self.word_width > self.limit {
            self.word.clear();
            self.word_width = 0;
            self.drops_space = true;
            self.next_row();
            self.drops_space = false;
        } else {
            self.place();
        }
    }

    fn place(&mut self) {
        for span in self.word.drain(..) {
            self.row.push_clean_span(span);
        }
        self.row_width += std::mem::take(&mut self.word_width);
    }

    fn next_row(&mut self) {
        let row = std::mem::replace(&mut self.row, self.indent.clone());
        let width = self.row_width;
        let row = row.without_trailing_space();
        self.row.follows = if self.drops_space || row.width() < width {
            Follows::Space
        } else {
            Follows::Nothing
        };
        self.rows.push(row);
        self.row_width = self.indent_width;
    }
}

fn is_ideograph(cluster: &str) -> bool {
    cluster.chars().next().is_some_and(|c| {
        matches!(c,
            '\u{2E80}'..='\u{A4CF}' | '\u{AC00}'..='\u{D7AF}' | '\u{F900}'..='\u{FAFF}'
            | '\u{FE30}'..='\u{FE4F}' | '\u{FF00}'..='\u{FFEF}' | '\u{20000}'..='\u{3FFFF}')
    })
}

#[cfg(test)]
mod tests {
    use super::super::color::Ground;
    use super::*;

    fn rows(text: &str, limit: usize) -> Vec<String> {
        Line::from(text)
            .wrapped(limit, &Line::new())
            .iter()
            .map(Line::text)
            .collect()
    }

    #[test]
    fn words_stay_whole_and_spaces_go_at_the_break() {
        assert_eq!(rows("the quick brown fox", 10), ["the quick", "brown fox"]);
        assert_eq!(rows("exactly ten", 7), ["exactly", "ten"]);
        assert_eq!(rows("", 10), [""]);
        assert_eq!(rows("a  b", 10), ["a  b"]);
    }

    #[test]
    fn long_words_are_cut_at_the_edge() {
        assert_eq!(rows("abcdefghij", 4), ["abcd", "efgh", "ij"]);
        assert_eq!(rows("x abcdefghij", 4), ["x", "abcd", "efgh", "ij"]);
    }

    #[test]
    fn chinese_breaks_anywhere_but_not_before_punctuation() {
        assert_eq!(rows("今天天气很好。", 6), ["今天天", "气很", "好。"]);
        assert_eq!(rows("他说（不行）", 6), ["他说", "（不", "行）"]);
        assert_eq!(rows("用 Deck 搜索", 8), ["用 Deck", "搜索"]);
    }

    #[test]
    fn no_row_is_wider_than_the_limit() {
        let text =
            "混排 mixed 文本 with, 标点。和 https://example.com/a/very/long/path?x=1 end 👨‍👩‍👧 ok";
        for limit in 2..40 {
            for row in rows(text, limit) {
                assert!(width(&row) <= limit, "{row:?} in {limit}");
            }
            let joined: String = rows(text, limit).concat();
            let visible = |text: &str| text.split_whitespace().collect::<String>();
            assert_eq!(visible(&joined), visible(text), "width {limit}");
        }
    }

    #[test]
    fn later_rows_start_with_the_indent() {
        let wrapped = Line::from("• one two three").wrapped(9, &Line::from("  "));
        let rows: Vec<_> = wrapped.iter().map(Line::text).collect();
        assert_eq!(rows, ["• one two", "  three"]);
    }

    #[test]
    fn styles_survive_wrapping() {
        let mut line = Line::from("plain ");
        line.push("bold words", Style::BOLD);
        let rows = line.wrapped(10, &Line::new());
        assert_eq!(rows[0].text(), "plain bold");
        assert_eq!(rows[1].spans[0].style, Style::BOLD);
    }

    #[test]
    fn truncating_marks_what_is_missing() {
        assert_eq!(Line::from("剪贴板").truncated(5).text(), "剪贴…");
        assert_eq!(Line::from("abc").truncated(3).text(), "abc");
        assert_eq!(Line::from("abcd").truncated(0).text(), "");
    }

    #[test]
    fn rows_know_how_they_follow_the_one_above() {
        let follows = |text: &str, limit| {
            let rows = Line::from(text).wrapped(limit, &Line::new());
            rows.iter().map(|row| row.follows).collect::<Vec<_>>()
        };
        use Follows::{LineBreak, Nothing, Space};
        assert_eq!(follows("one two three", 5), [LineBreak, Space, Space]);
        assert_eq!(follows("two words", 4), [LineBreak, Space, Nothing]);
        assert_eq!(follows("今天天气", 4), [LineBreak, Nothing]);
    }

    #[test]
    fn parts_are_cut_out_and_put_in_by_cell() {
        let line = Line::from("a剪贴b");
        assert_eq!(line.cells(0, 3).text(), "a剪");
        assert_eq!(line.cells(2, 4).text(), "  ");
        assert_eq!(line.clone().with(1, Line::from("xy")).text(), "axy贴b");
        assert_eq!(line.clone().with(2, Line::from("z")).text(), "a z贴b");
        assert_eq!(line.with(8, Line::from("z")).text(), "a剪贴b  z");
    }

    #[test]
    fn muted_text_has_a_colour_where_the_background_is_known() {
        let ground = Ground {
            background: [0.0; 3],
            text: [1.0; 3],
            is_exact: true,
        };
        let ink = Ink {
            colors: true,
            ground: Some(ground),
            paints: false,
        };
        let written = |ink| {
            let mut out = String::new();
            Line::styled("x", Style::DIM).write(&mut out, ink);
            out
        };
        assert_eq!(written(ink), "\x1b[0;38;2;153;153;153mx\x1b[0m");
        let painted = written(Ink {
            paints: true,
            ..ink
        });
        assert_eq!(painted, "\x1b[0;38;2;153;153;153;48;2;0;0;0mx\x1b[0m");
    }

    #[test]
    fn escape_sequences_in_text_are_shown_not_sent() {
        let line = Line::from("a\x1b]52;c;ZXZpbA==\x07b\tc\u{9b}2J");
        assert_eq!(line.text(), "a␛]52;c;ZXZpbA==␇b    c\u{FFFD}2J");
        let mut linked = Line::new();
        linked.push_linked("x", Style::PLAIN, Some("https://a\x1b\\\x1b[2J"));
        let mut out = String::new();
        linked.write(&mut out, Ink::plain(true));
        assert_eq!(out, "x");
    }

    #[test]
    fn writing_resets_at_the_end_and_links_text() {
        let mut line = Line::new();
        line.push_linked("site", Style::DIM, Some("https://deckclip.app"));
        let mut out = String::new();
        line.write(&mut out, Ink::plain(true));
        assert_eq!(
            out,
            "\x1b[0;2m\x1b]8;;https://deckclip.app\x1b\\site\x1b]8;;\x1b\\\x1b[0m"
        );
        let mut plain = String::new();
        line.write(&mut plain, Ink::default());
        assert_eq!(plain, "site");
    }

    #[test]
    fn write_truncated_matches_clone_truncated_and_filled() {
        let mut linked = Line::styled("hi ", Style::DIM);
        linked.push_linked("剪贴板abc", Style::BOLD, Some("https://deckclip.app"));
        linked.push(" end", Style::PLAIN);

        let mut plain_wide = Line::from("a剪贴b");
        plain_wide.push("xyz", Style::PLAIN);

        let lines = [
            Line::new(),
            Line::from("hello world"),
            Line::styled("styled only", Style::BOLD),
            linked,
            plain_wide,
        ];
        let ground = Ground::usual(true, true);
        let inks = [
            Ink::default(),
            Ink::plain(true),
            Ink {
                colors: true,
                ground: Some(ground),
                paints: false,
            },
            Ink {
                colors: true,
                ground: Some(ground),
                paints: true,
            },
        ];

        for line in &lines {
            for &ink in &inks {
                for fill in [false, true] {
                    if fill && !ink.paints {
                        continue;
                    }
                    for limit in 0..=16 {
                        let mut expected_line = line.clone().truncated(limit);
                        if fill {
                            expected_line = expected_line.filled(limit, None);
                        }
                        let expected_fills = expected_line.width() >= limit;
                        let mut expected = String::new();
                        expected_line.write(&mut expected, ink);

                        let mut actual = String::new();
                        let actual_fills = line.write_truncated(&mut actual, limit, ink, fill);
                        assert_eq!(
                            actual_fills,
                            expected_fills,
                            "fills mismatch for {:?} limit={limit} fill={fill} ink={ink:?}",
                            line.text()
                        );
                        assert_eq!(
                            actual,
                            expected,
                            "output mismatch for {:?} limit={limit} fill={fill} ink={ink:?}",
                            line.text()
                        );
                    }
                }
            }
        }
    }
}
