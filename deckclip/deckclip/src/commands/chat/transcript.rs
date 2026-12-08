//! The conversation as it stands on the page: what of it is in view, what is marked to be copied,
//! and what was searched for. Rows are counted from its first; columns from the edge of its column.

use std::ops::Range;

use unicode_segmentation::UnicodeSegmentation;

use super::block::{Block, Content, INSET};
use super::tools;
use crate::deck::ToolCall;
use crate::term::{width, Color, Follows, Line, Style, Theme};
use crate::ui::{scroll_bar, word_at};

#[derive(Default)]
pub struct Transcript {
    blocks: Vec<Block>,
    /// The first row of each block, and after the last the row below it.
    tops: Vec<usize>,
    width: usize,
    /// How many rows are in view.
    height: usize,
    theme: Theme,
    /// Scroll offset; None while following the end.
    top: Option<usize>,
    marked: Option<Marked>,
    /// The block that was chosen with the keys.
    chosen: Option<usize>,
    hits: Vec<Hit>,
    /// The hit that was jumped to last.
    hit: usize,
}

/// Text from one place to another, in whatever order, both included.
#[derive(Clone, Copy, Debug)]
struct Marked {
    from: Spot,
    to: Spot,
    unit: Unit,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
struct Spot {
    row: usize,
    column: usize,
}

/// What one, two and three clicks mark.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Unit {
    Character,
    Word,
    Line,
}

/// Cells of a row that match a search. A match over several rows has one for each.
struct Hit {
    number: usize,
    row: usize,
    cells: Range<usize>,
}

impl Transcript {
    pub fn is_empty(&self) -> bool {
        self.blocks.is_empty()
    }

    pub fn clear(&mut self) {
        *self = Self {
            width: self.width,
            height: self.height,
            theme: self.theme,
            ..Self::default()
        };
        self.measure();
    }

    pub fn blocks(&self) -> &[Block] {
        &self.blocks
    }

    /// The width text has.
    fn text_width(&self) -> usize {
        self.width.saturating_sub(2 * INSET).max(2)
    }

    // ─── Changing ───

    pub fn push(&mut self, content: Content) {
        self.push_block(Block::new(content));
    }

    pub fn push_block(&mut self, mut block: Block) {
        block.lay_out(self.text_width(), self.theme);
        self.blocks.push(block);
        self.measure();
    }

    /// Changes the last block for which `change` returns true.
    pub fn change(&mut self, mut change: impl FnMut(&mut Block) -> bool) -> bool {
        let (width, theme) = (self.text_width(), self.theme);
        let changed = self
            .blocks
            .iter_mut()
            .rev()
            .find_map(|block| change(block).then(|| block.lay_out(width, theme)));
        self.measure();
        changed.is_some()
    }

    /// Shows a tool call, or how one that is shown went.
    pub fn show_call(&mut self, call: &ToolCall) {
        let is_known = self.change(|block| match &mut block.content {
            Content::Tools(calls) => match calls.iter_mut().find(|it| it.call == call.call) {
                Some(known) => {
                    known.clone_from(call);
                    true
                }
                None => false,
            },
            _ => false,
        });
        if is_known {
            return;
        }
        self.complete();
        let mut is_last = true;
        let has_joined = self.change(|block| {
            let joins = match &mut block.content {
                Content::Tools(calls) if is_last && tools::joins(call, calls) => {
                    calls.push(call.clone());
                    true
                }
                _ => false,
            };
            is_last = false;
            joins
        });
        if !has_joined {
            self.push(Content::Tools(vec![call.clone()]));
        }
    }

    /// The call that began last of those still running.
    pub fn running_call(&self) -> Option<&ToolCall> {
        let answer = self
            .blocks
            .iter()
            .rev()
            .take_while(|block| !block.is_message());
        let calls = answer.filter_map(|block| match &block.content {
            Content::Tools(calls) => Some(calls.iter().rev()),
            _ => None,
        });
        calls.flatten().find(|call| call.state == "running")
    }

    /// Adds to the answer at the end, or begins one.
    pub fn write(&mut self, text: &str) {
        if !matches!(
            self.blocks.last().map(|block| &block.content),
            Some(Content::Answer(_))
        ) {
            // Models like to begin with an empty line.
            let text = text.trim_start();
            if text.is_empty() {
                return;
            }
            return self.push_block(Block::answer(text));
        }
        let width = self.text_width();
        if let Some(last) = self.blocks.last_mut() {
            last.write(text, width);
        }
        self.measure();
    }

    /// The text at the end is complete.
    pub fn complete(&mut self) {
        let width = self.text_width();
        if let Some(last) = self.blocks.last_mut() {
            last.complete(width);
        }
        self.measure();
    }

    /// Removes everything from a block on.
    pub fn cut(&mut self, from: usize) {
        self.blocks.truncate(from);
        self.marked = None;
        self.chosen = None;
        self.measure();
    }

    pub fn toggle(&mut self, index: usize) {
        let (width, theme) = (self.text_width(), self.theme);
        let top = self.top();
        if let Some(block) = self.blocks.get_mut(index) {
            block.is_open = !block.is_open;
            block.lay_out(width, theme);
            self.marked = None;
            // What was clicked stays where it is.
            self.top = Some(top);
            self.measure();
        }
    }

    /// Opens everything there is more of, or closes it when all of it is open.
    pub fn toggle_all(&mut self) {
        let can_open = |block: &&mut Block| block.can_open();
        let opens = self
            .blocks
            .iter_mut()
            .filter(can_open)
            .any(|it| !it.is_open);
        let (width, theme) = (self.text_width(), self.theme);
        for block in self.blocks.iter_mut().filter(can_open) {
            block.is_open = opens;
            block.lay_out(width, theme);
        }
        self.marked = None;
        self.measure();
    }

    // ─── Measuring ───

    /// Takes the size it has on the page. What was at the top stays there.
    pub fn fit(&mut self, width: usize, height: usize, theme: Theme) {
        if height != self.height {
            self.height = height;
            self.measure();
        }
        if (width, theme) == (self.width, self.theme) {
            return;
        }
        let at_top = self.top.map(|top| {
            let index = self.block_at(top);
            let block = &self.blocks[index];
            (index, line_breaks(block, top - self.tops[index]))
        });
        (self.width, self.theme) = (width, theme);
        let text_width = self.text_width();
        for block in &mut self.blocks {
            block.lay_out(text_width, theme);
        }
        self.marked = None;
        self.hits.clear();
        self.measure();
        if let Some((index, breaks)) = at_top {
            // Keeps the same line at the top after a change of width.
            let block = &self.blocks[index];
            let row = (0..block.lines.len()).find(|row| line_breaks(block, row + 1) > breaks);
            self.top = Some(self.tops[index] + row.unwrap_or(0));
            self.settle();
        }
    }

    fn measure(&mut self) {
        self.tops.clear();
        let mut row = 0;
        for (index, block) in self.blocks.iter().enumerate() {
            if index > 0 && !block.joins(&self.blocks[index - 1]) {
                row += 1;
            }
            self.tops.push(row);
            row += block.lines.len();
        }
        self.tops.push(row);
        self.settle();
    }

    /// How many rows there are.
    pub fn rows(&self) -> usize {
        self.tops.last().copied().unwrap_or(0)
    }

    fn last_top(&self) -> usize {
        self.rows().saturating_sub(self.height)
    }

    /// The first row in view.
    fn top(&self) -> usize {
        self.top.unwrap_or_else(|| self.last_top())
    }

    /// At the end, the end stays in view.
    fn settle(&mut self) {
        self.top = self.top.filter(|top| *top < self.last_top());
    }

    /// The block a row belongs to, or the one above it.
    fn block_at(&self, row: usize) -> usize {
        let after = self.tops.partition_point(|top| *top <= row);
        after
            .saturating_sub(1)
            .min(self.blocks.len().saturating_sub(1))
    }

    /// The text in a row; none in those between and around blocks.
    fn line(&self, row: usize) -> Option<&Line> {
        let index = self.block_at(row);
        let block = self.blocks.get(index)?;
        block.lines.get(row.checked_sub(self.tops[index])?)
    }

    // ─── Moving ───

    pub fn is_at_end(&self) -> bool {
        self.top.is_none()
    }

    pub fn scroll(&mut self, rows: isize) {
        self.top = Some(self.top().saturating_add_signed(rows));
        self.settle();
    }

    pub fn page(&mut self, down: bool) {
        let rows = self.height.saturating_sub(2).max(1) as isize;
        self.scroll(if down { rows } else { -rows });
    }

    pub fn go_to_start(&mut self) {
        self.top = Some(0);
        self.settle();
    }

    pub fn go_to_end(&mut self) {
        self.top = None;
    }

    /// Moves to the message before what is at the top, or the one after it.
    pub fn go_to_message(&mut self, down: bool) {
        let top = self.top();
        let messages = self.blocks.iter().zip(&self.tops);
        let mut tops = messages.filter_map(|(block, top)| block.is_message().then_some(*top));
        let found = if down {
            tops.find(|it| *it > top)
        } else {
            tops.rfind(|it| *it < top)
        };
        match found {
            Some(row) => self.top = Some(row),
            None if down => self.top = None,
            None => {}
        }
        self.settle();
    }

    /// Goes to a share of the way through, for the bar at the side.
    pub fn go_to_share(&mut self, row: usize) {
        let last = self.height.saturating_sub(1).max(1);
        self.top = Some(self.last_top() * row.min(last) / last);
        self.settle();
    }

    fn reveal(&mut self, rows: Range<usize>) {
        let top = self.top();
        if rows.end > top + self.height {
            self.top = Some((rows.end - self.height).min(rows.start));
        }
        if rows.start < self.top() {
            self.top = Some(rows.start);
        }
        self.settle();
    }

    // ─── Choosing ───

    pub fn chosen(&self) -> Option<usize> {
        self.chosen
    }

    pub fn choose(&mut self, index: Option<usize>) {
        self.chosen = index.filter(|index| *index < self.blocks.len());
        if let Some(index) = self.chosen {
            self.reveal(self.tops[index]..self.tops[index + 1]);
        }
    }

    /// Chooses the next block, or the one before; only among messages with `messages`.
    pub fn choose_next(&mut self, down: bool, messages: bool) {
        let fits = |index: &usize| {
            let block = &self.blocks[*index];
            block.can_be_chosen() && (!messages || block.is_message())
        };
        let found = match (self.chosen, down) {
            (Some(at), true) => (at + 1..self.blocks.len()).find(fits),
            (Some(at), false) => (0..at).rfind(fits),
            (None, _) => (0..self.blocks.len()).rfind(fits),
        };
        if found.is_some() {
            self.choose(found);
        } else if down {
            self.go_to_end();
        }
    }

    // ─── The mouse ───

    /// The place in the conversation that is in a row and column of the view.
    fn spot(&self, row: usize, column: usize) -> Spot {
        Spot {
            row: (self.top() + row).min(self.rows().saturating_sub(1)),
            column: column.saturating_sub(INSET),
        }
    }

    /// The block in a row of the view.
    pub fn block_in_view(&self, row: usize) -> Option<usize> {
        let row = self.top() + row;
        let index = self.block_at(row);
        let block = self.blocks.get(index)?;
        (self.tops[index]..self.tops[index] + block.lines.len())
            .contains(&row)
            .then_some(index)
    }

    pub fn link_in_view(&self, row: usize, column: usize) -> Option<&str> {
        let line = self.line(self.top() + row)?;
        line.link_at(column.checked_sub(INSET)?)
    }

    /// How many boxes with code begin above a row of the view, within its block.
    pub fn code_in_view(&self, row: usize) -> Option<(usize, usize)> {
        let row = self.top() + row;
        let index = self.block_at(row);
        let first = self.tops[index];
        let is_top = |row: &usize| {
            let line = self.line(*row);
            line.is_some_and(|line| {
                let mut links = line.spans.iter().filter_map(|span| span.link.as_deref());
                links.any(|link| link == crate::markdown::COPY_CODE)
            })
        };
        Some((index, (first..row).filter(is_top).count()))
    }

    pub fn mark_from(&mut self, row: usize, column: usize, unit: Unit) {
        let spot = self.spot(row, column);
        self.marked = Some(Marked {
            from: spot,
            to: spot,
            unit,
        });
    }

    pub fn mark_to(&mut self, row: usize, column: usize) {
        let spot = self.spot(row, column);
        if let Some(marked) = &mut self.marked {
            marked.to = spot;
        }
    }

    pub fn unmark(&mut self) -> bool {
        let had_any = self.marked.is_some_and(|marked| marked.is_any());
        self.marked = None;
        had_any
    }

    /// The cells of a row that are marked.
    fn marked_cells(&self, row: usize) -> Option<Range<usize>> {
        let marked = self.marked.filter(|marked| marked.is_any())?;
        let (first, last) = (marked.from.min(marked.to), marked.from.max(marked.to));
        if !(first.row..=last.row).contains(&row) {
            return None;
        }
        let line = self.line(row)?;
        let end = line.clone().without_trailing_space().width();
        let word = |column: usize| word_cells(line, column);
        let from = match marked.unit {
            _ if row > first.row => 0,
            Unit::Character => first.column,
            Unit::Word => word(first.column).start,
            Unit::Line => 0,
        };
        let to = match marked.unit {
            _ if row < last.row => end,
            Unit::Character => last.column + 1,
            Unit::Word => word(last.column).end,
            Unit::Line => end,
        };
        let cells = from.max(line.margin)..to.min(end);
        (cells.start < cells.end).then_some(cells)
    }

    /// What is marked, as it was before it was wrapped.
    pub fn marked_text(&self) -> Option<String> {
        let marked = self.marked.filter(|marked| marked.is_any())?;
        let (first, last) = (marked.from.min(marked.to), marked.from.max(marked.to));
        let mut text = String::new();
        for row in first.row..=last.row {
            let follows = self.line(row).map(|line| line.follows);
            if row > first.row {
                text.push_str(match follows {
                    Some(Follows::Space) => " ",
                    Some(Follows::Nothing) => "",
                    _ => "\n",
                });
            }
            if let (Some(cells), Some(line)) = (self.marked_cells(row), self.line(row)) {
                text.push_str(&line.cells(cells.start, cells.end).text());
            }
        }
        let text = text.trim_matches('\n').to_string();
        (!text.is_empty()).then_some(text)
    }

    // ─── Searching ───

    /// Finds text, and goes to the last place it is in. Returns how many there are.
    pub fn find(&mut self, query: &str) -> usize {
        let query: Vec<char> = query.chars().map(folded).collect();
        self.hits.clear();
        if query.is_empty() {
            return 0;
        }
        let mut number = 0;
        let mut row = 0;
        while row < self.rows() {
            // Rows that were one line are searched as one.
            let mut characters = Vec::new();
            loop {
                if let Some(line) = self.line(row) {
                    let mut column = 0;
                    for cluster in line.text().graphemes(true) {
                        let cells = column..column + width(cluster);
                        column = cells.end;
                        characters.extend(cluster.chars().map(|c| (folded(c), row, cells.clone())));
                    }
                }
                row += 1;
                match self.line(row).map(|line| line.follows) {
                    Some(Follows::Space) => characters.push((' ', row - 1, 0..0)),
                    Some(Follows::Nothing) => {}
                    _ => break,
                }
            }
            let mut at = 0;
            while at + query.len() <= characters.len() {
                let found = &characters[at..at + query.len()];
                if !found.iter().map(|(c, ..)| c).eq(&query) {
                    at += 1;
                    continue;
                }
                for (_, row, cells) in found.iter().filter(|(.., cells)| !cells.is_empty()) {
                    match self.hits.last_mut() {
                        Some(hit) if (hit.number, hit.row) == (number, *row) => {
                            hit.cells.end = cells.end;
                        }
                        _ => self.hits.push(Hit {
                            number,
                            row: *row,
                            cells: cells.clone(),
                        }),
                    }
                }
                number += 1;
                at += query.len();
            }
        }
        self.hit = number.saturating_sub(1);
        self.show_hit();
        number
    }

    /// Goes to the next place, or the one before.
    pub fn go_to_hit(&mut self, down: bool) {
        let count = self.hits.last().map_or(0, |hit| hit.number + 1);
        if count > 0 {
            let step = if down { 1 } else { count - 1 };
            self.hit = (self.hit + step) % count;
            self.show_hit();
        }
    }

    fn show_hit(&mut self) {
        let row = self.hits.iter().find(|hit| hit.number == self.hit);
        if let Some(row) = row.map(|hit| hit.row) {
            let around = self.height / 3;
            self.reveal(row.saturating_sub(around)..(row + around).min(self.rows()));
        }
    }

    /// Which of the places was gone to last.
    pub fn current_hit(&self) -> usize {
        self.hit
    }

    pub fn end_search(&mut self) {
        self.hits.clear();
    }

    // ─── Drawing ───

    /// The rows in view. `moving` marks what is still running.
    pub fn draw(&self, moving: &Line, hovered: Option<usize>) -> Vec<Line> {
        let top = self.top();
        let rows = (top..self.rows()).take(self.height);
        let mut rows: Vec<Line> = rows.map(|row| self.row(row, moving, hovered)).collect();
        rows.resize(self.height, Line::new());
        rows
    }

    /// A bar that shows where in the conversation the view is, when there is more than fits.
    pub fn bar(&self) -> Option<Vec<Line>> {
        let bar = || scroll_bar(self.top(), self.rows(), self.height).collect();
        (self.rows() > self.height && self.height > 0).then(bar)
    }

    fn row(&self, row: usize, moving: &Line, hovered: Option<usize>) -> Line {
        let index = self.block_at(row);
        let (Some(block), Some(line)) = (self.blocks.get(index), self.line(row)) else {
            return Line::new();
        };
        let is_chosen = self.chosen == Some(index);
        let is_first = row == self.tops[index];
        let mut text = line.clone();
        if is_first && is_running(&block.content) {
            text = text.with(0, moving.clone());
        }
        if is_first && hovered == Some(index) && block.can_open() {
            text = text.styled_by(|style| Style {
                dim: false,
                ..style
            });
        }
        for hit in self.hits.iter().filter(|hit| hit.row == row) {
            let found = text.cells(hit.cells.start, hit.cells.end);
            let is_current = hit.number == self.hit;
            let found = found.styled_by(|style| Style {
                inverse: is_current,
                underline: self.theme.marked.is_none(),
                background: self.theme.marked.filter(|_| !is_current),
                color: None,
                dim: false,
                ..style
            });
            text = text.with(hit.cells.start, found);
        }
        if let Some(cells) = self.marked_cells(row) {
            let marked = text.cells(cells.start, cells.end);
            let marked = marked.styled_by(|style| Style {
                background: self.theme.marked,
                inverse: self.theme.marked.is_none(),
                dim: false,
                ..style
            });
            text = text.with(cells.start, marked);
        }
        // Rose marks the person's messages, teal the responses.
        let mut line = match &block.content {
            _ if is_chosen => Line::styled("▌ ", Style::color(Color::TEAL)),
            Content::Message { .. } if is_first => {
                Line::styled("› ", Style::color(Color::ROSE).bold())
            }
            Content::Answer(_) if is_first => Line::styled("● ", Style::color(Color::TEAL)),
            _ => Line::from("  "),
        };
        line.append(text);
        match (block.is_message(), is_chosen) {
            (true, false) => line.filled(self.width, self.theme.message),
            (_, true) => line.filled(self.width, self.theme.selection),
            _ => line,
        }
    }
}

impl Marked {
    /// A click alone marks nothing, two mark a word.
    fn is_any(&self) -> bool {
        self.from != self.to || self.unit != Unit::Character
    }
}

/// How many lines begin in the first rows of a block.
fn line_breaks(block: &Block, rows: usize) -> usize {
    let rows = block.lines.iter().take(rows);
    rows.filter(|line| line.follows == Follows::LineBreak)
        .count()
}

pub fn is_running(content: &Content) -> bool {
    match content {
        Content::Tools(calls) => tools::is_running(calls),
        Content::Shell { output, .. } => output.is_none(),
        _ => false,
    }
}

fn folded(c: char) -> char {
    c.to_lowercase().next().unwrap_or(c)
}

/// The cells of the word that a cell is in.
fn word_cells(line: &Line, column: usize) -> Range<usize> {
    let text = line.text();
    let mut cells = 0;
    let offset = text.grapheme_indices(true).find_map(|(at, cluster)| {
        cells += width(cluster);
        (cells > column).then_some(at)
    });
    let Some(offset) = offset else {
        return column..column;
    };
    let word = word_at(&text, offset);
    width(&text[..word.start])..width(&text[..word.end])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page() -> Theme {
        Theme {
            message: Some(Color::Tone(7)),
            selection: Some(Color::Tone(17)),
            marked: Some(Color::Tone(30)),
            ..Theme::default()
        }
    }

    fn message(text: &str) -> Content {
        Content::Message {
            id: None,
            text: text.into(),
            attachments: Vec::new(),
        }
    }

    fn transcript(width: usize, height: usize) -> Transcript {
        let mut transcript = Transcript::default();
        transcript.fit(width, height, page());
        transcript
    }

    fn shown(transcript: &Transcript) -> Vec<String> {
        let rows = transcript.draw(&"~".into(), None);
        rows.iter()
            .map(|row| row.text().trim_end().to_string())
            .collect()
    }

    #[test]
    fn messages_and_answers_are_set_apart() {
        let mut it = transcript(14, 7);
        it.push(message("hello"));
        it.write("\n\nHi **you** there");
        it.complete();
        assert_eq!(
            shown(&it),
            ["› hello", "", "● Hi you", "  there", "", "", ""]
        );
    }

    #[test]
    fn the_end_stays_in_view_until_the_person_looks_elsewhere() {
        let mut it = transcript(30, 3);
        it.write("a\n\nb\n\nc\n\nd\n\n");
        assert_eq!(shown(&it), ["  c", "", "  d"]);
        it.scroll(-2);
        assert_eq!(shown(&it), ["  b", "", "  c"]);
        it.write("e\n\nf");
        assert_eq!(shown(&it), ["  b", "", "  c"]);
        assert!(!it.is_at_end());
        it.page(true);
        it.scroll(50);
        assert!(it.is_at_end());
        assert_eq!(shown(&it)[2], "  f");
        assert!(it.bar().is_some());
    }

    #[test]
    fn another_width_keeps_what_was_at_the_top() {
        let mut it = transcript(60, 3);
        it.write(&"word ".repeat(40));
        it.write("\n\nthe second\n\nthe third\n\nthe fourth\n\nthe fifth");
        it.go_to_start();
        while shown(&it)[0] != "  the second" {
            it.scroll(1);
        }
        it.fit(20, 3, page());
        assert_eq!(shown(&it)[0], "  the second");
    }

    #[test]
    fn marked_text_is_copied_as_it_was_written() {
        let mut it = transcript(16, 12);
        it.write("one two three four\n\n```\n  code\n```\n\n剪贴板历史记录都在这里");
        it.complete();
        let rows = shown(&it);
        assert_eq!(rows[..2], ["● one two", "  three four"]);
        it.mark_from(0, 6, Unit::Character);
        it.mark_to(1, 6);
        assert_eq!(it.marked_text().unwrap(), "two three");
        let code = rows.iter().position(|row| row.contains("code")).unwrap();
        it.mark_from(code, 0, Unit::Character);
        it.mark_to(code, 15);
        assert_eq!(it.marked_text().unwrap(), "  code");
        let last = rows.iter().rposition(|row| !row.is_empty()).unwrap();
        it.mark_from(last - 1, 0, Unit::Character);
        it.mark_to(last, 15);
        assert_eq!(it.marked_text().unwrap(), "剪贴板历史记录都在这里");
        it.mark_from(0, 7, Unit::Word);
        assert_eq!(it.marked_text().unwrap(), "two");
        it.mark_from(0, 3, Unit::Character);
        assert_eq!(it.marked_text(), None);
    }

    #[test]
    fn searching_finds_what_was_wrapped() {
        let mut it = transcript(16, 4);
        it.push(message("Two threes"));
        it.write("one two three four\n\nTHREE");
        it.complete();
        assert_eq!(it.find("two three"), 2);
        assert_eq!(it.find("three"), 3);
        assert!(shown(&it).iter().any(|row| row.contains("THREE")));
        it.go_to_hit(true);
        assert_eq!(it.current_hit(), 0);
        assert!(shown(&it).iter().any(|row| row.contains("Two threes")));
        assert_eq!(it.find("nowhere"), 0);
    }

    #[test]
    fn the_keys_choose_what_can_be_copied() {
        let mut it = transcript(30, 20);
        it.push(message("first"));
        it.write("answer");
        it.complete();
        it.push(Content::End {
            about: "Opus".into(),
            has_answer: true,
            is_last: true,
        });
        it.push(message("second"));
        it.choose_next(false, false);
        assert_eq!(it.chosen(), Some(3));
        it.choose_next(false, false);
        assert_eq!(it.chosen(), Some(1));
        it.choose_next(false, true);
        assert_eq!(it.chosen(), Some(0));
        it.choose_next(true, true);
        assert_eq!(it.chosen(), Some(3));
    }

    #[test]
    fn calls_share_a_line_until_something_is_said_or_changed() {
        let call = |id: &str, state: &str, reads| ToolCall {
            call: id.into(),
            title: if reads { "Search" } else { "Delete" }.into(),
            state: state.into(),
            reads,
            ..ToolCall::default()
        };
        let mut it = transcript(30, 8);
        it.show_call(&call("1", "running", true));
        it.show_call(&call("2", "running", true));
        assert_eq!(it.running_call().unwrap().call, "2");
        assert_eq!(shown(&it)[0], "  ~ Search ×2");
        it.show_call(&call("1", "done", true));
        it.show_call(&call("2", "done", true));
        assert!(it.running_call().is_none());
        it.show_call(&call("3", "done", false));
        it.show_call(&call("4", "done", true));
        assert_eq!(it.blocks().len(), 3);
        assert_eq!(
            shown(&it)[..3],
            ["  ✓ Search ×2", "  ✓ Delete", "  ✓ Search"]
        );
        it.write("So");
        it.complete();
        it.show_call(&call("5", "done", true));
        assert_eq!(it.blocks().len(), 5);
    }

    /// How long a long chat takes to draw while more of it arrives. Run by
    /// scripts/bench-chat-performance.sh.
    #[test]
    #[ignore = "measures time"]
    fn chat_page_perf_report() {
        use std::time::{Duration, Instant};
        let kilobytes = std::env::var("DECKCLIP_PERF_KILOBYTES").ok();
        let size = kilobytes.and_then(|it| it.parse().ok()).unwrap_or(256) * 1024;
        let part = "A sentence with **bold** words, `code` and [a link](https://example.com).\n\n";
        let mut it = transcript(104, 50);
        let (mut slowest, mut pieces, mut written) = (Duration::ZERO, 0, 0);
        let began = Instant::now();
        while written < size {
            it.push(message("A question"));
            for piece in part.repeat(20).as_bytes().chunks(12) {
                let started = Instant::now();
                it.write(std::str::from_utf8(piece).unwrap());
                it.draw(&"~".into(), None);
                slowest = slowest.max(started.elapsed());
                (pieces, written) = (pieces + 1, written + piece.len());
            }
            it.complete();
        }
        let total = began.elapsed();
        let average = total / pieces;
        println!("page           {total:>9.1?} in all, {average:>8.1?} a piece, {slowest:>8.1?} at most, {} rows", it.rows());
    }
}
