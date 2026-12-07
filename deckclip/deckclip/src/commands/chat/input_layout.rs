//! Where the characters of a text of several lines are once it is wrapped to a width. Places in the
//! text are byte offsets between characters as people see them.

use std::ops::Range;

use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

#[derive(Debug)]
pub(super) struct InputLayout<'a> {
    text: &'a str,
    width: usize,
    /// The part of the text each row shows. A line break belongs to no row.
    pub(super) rows: Vec<Range<usize>>,
}

impl<'a> InputLayout<'a> {
    /// Rows end between words, or where wide characters meet, or anywhere if there is no such place.
    /// Spaces at the end of a row take no room.
    pub(super) fn new(text: &'a str, width: usize) -> Self {
        // Room for the widest characters.
        let width = width.max(2);
        let mut rows = Vec::new();
        let mut offset = 0;
        for line in text.split('\n') {
            let mut start = 0;
            let mut cells = 0;
            let mut last_break = 0;
            let mut previous = "";
            for (at, character) in line.grapheme_indices(true) {
                if is_space(previous) || is_wide(previous) || is_wide(character) {
                    last_break = at;
                }
                cells += cells_of(character);
                if cells > width && !is_space(character) && at > start {
                    let end = if last_break > start { last_break } else { at };
                    rows.push(offset + start..offset + end);
                    start = end;
                    cells = cells_of(&line[start..at + character.len()]);
                }
                previous = character;
            }
            rows.push(offset + start..offset + line.len());
            offset += line.len() + 1;
        }
        Self { text, width, rows }
    }

    /// The row and column of an offset. Between two rows of one line it is the start of the second.
    pub(super) fn position(&self, offset: usize) -> (usize, usize) {
        let row = self.rows.partition_point(|row| row.start <= offset) - 1;
        let column = cells_of(&self.text[self.rows[row].start..offset]);
        (row, column.min(self.width))
    }

    /// The place in a row that is nearest to a column.
    pub(super) fn offset(&self, row: usize, column: usize) -> usize {
        let Range { start, end } = self.rows[row];
        let mut best = start;
        let mut cells = 0;
        for (at, character) in self.text[start..end].grapheme_indices(true) {
            let before = cells;
            cells += cells_of(character);
            let next = start + at + character.len();
            // The end of a row that goes on is the start of the next one.
            let is_next_row =
                next == end && self.rows.get(row + 1).is_some_and(|it| it.start == end);
            if column.abs_diff(cells) > column.abs_diff(before) || is_next_row {
                break;
            }
            best = next;
        }
        best
    }
}

fn is_space(character: &str) -> bool {
    matches!(character, " " | "\t")
}

fn is_wide(character: &str) -> bool {
    character.width() > 1
}

/// How many cells a text takes as it is drawn: a tab as four spaces, nothing as less than a cell.
fn cells_of(text: &str) -> usize {
    text.graphemes(true)
        .map(|character| match character {
            "\t" => 4,
            other => other.width().max(1),
        })
        .sum()
}
