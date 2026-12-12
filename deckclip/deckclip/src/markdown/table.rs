//! Tables, with columns as wide as their text needs and the terminal allows.

use pulldown_cmark::Alignment;

use crate::term::{Line, Style};

/// Between two columns: a space, a line and a space.
const GAP: usize = 3;
/// A column narrower than this is not readable; the table becomes a list then.
const MIN_COLUMN: usize = 6;

pub struct Table {
    alignment: Vec<Alignment>,
    rows: Vec<Vec<Line>>,
    row: Vec<Line>,
}

impl Table {
    pub fn new(alignment: Vec<Alignment>) -> Self {
        Self {
            alignment,
            rows: Vec::new(),
            row: Vec::new(),
        }
    }

    pub fn add(&mut self, cell: Line) {
        self.row.push(cell);
    }

    pub fn end_row(&mut self) {
        self.rows.push(std::mem::take(&mut self.row));
    }

    pub fn lines(self, width: usize) -> Vec<Line> {
        match self.column_widths(width) {
            Some(widths) => self.grid(&widths),
            None => self.list(width),
        }
    }

    /// What each column gets; `None` when they cannot stand side by side.
    fn column_widths(&self, width: usize) -> Option<Vec<usize>> {
        let count = self.alignment.len();
        let mut widths = vec![1; count];
        for row in &self.rows {
            for (column, cell) in row.iter().enumerate().take(count) {
                widths[column] = widths[column].max(cell.width());
            }
        }
        let room = width.checked_sub(GAP * count.saturating_sub(1))?;
        // The widest column gives up space until all fit.
        while widths.iter().sum::<usize>() > room {
            let widest = widths.iter_mut().max_by_key(|width| **width)?;
            if *widest <= MIN_COLUMN {
                return None;
            }
            *widest -= 1;
        }
        Some(widths)
    }

    fn grid(self, widths: &[usize]) -> Vec<Line> {
        let mut lines = Vec::with_capacity(self.rows.len() + 1);
        let col_count = widths.len();
        for (index, mut row) in self.rows.into_iter().enumerate() {
            let all_single_line = row
                .iter()
                .zip(widths)
                .all(|(cell, &width)| cell.width() <= width.max(2));
            if all_single_line {
                let mut out = Line::new();
                row.resize_with(col_count, Line::new);
                for (column, mut text) in row.into_iter().take(col_count).enumerate() {
                    if column > 0 {
                        out.push(" │ ", Style::DIM);
                    }
                    if index == 0 {
                        for span in &mut text.spans {
                            span.style = span.style.bold();
                        }
                    }
                    let missing = widths[column].saturating_sub(text.width());
                    let before = match self.alignment[column] {
                        Alignment::Right => missing,
                        Alignment::Center => missing / 2,
                        _ => 0,
                    };
                    out.push_spaces(before, Style::PLAIN);
                    out.append(text);
                    // Nothing after the last column, so copied rows do not end in spaces.
                    if column + 1 < col_count {
                        out.push_spaces(missing - before, Style::PLAIN);
                    }
                }
                lines.push(out);
            } else {
                let mut cells: Vec<Vec<Line>> = row
                    .into_iter()
                    .zip(widths)
                    .map(|(cell, width)| cell.wrapped(*width, &Line::new()))
                    .collect();
                cells.resize(col_count, Vec::new());
                let height = cells.iter().map(Vec::len).max().unwrap_or(1);
                for line in 0..height {
                    let mut out = Line::new();
                    for (column, cell) in cells.iter_mut().enumerate() {
                        if column > 0 {
                            out.push(" │ ", Style::DIM);
                        }
                        let mut text = cell.get_mut(line).map(std::mem::take).unwrap_or_default();
                        if index == 0 {
                            for span in &mut text.spans {
                                span.style = span.style.bold();
                            }
                        }
                        let missing = widths[column].saturating_sub(text.width());
                        let before = match self.alignment[column] {
                            Alignment::Right => missing,
                            Alignment::Center => missing / 2,
                            _ => 0,
                        };
                        out.push_spaces(before, Style::PLAIN);
                        out.append(text);
                        // Nothing after the last column, so copied rows do not end in spaces.
                        if column + 1 < col_count {
                            out.push_spaces(missing - before, Style::PLAIN);
                        }
                    }
                    lines.push(out);
                }
            }
            if index == 0 {
                let rule: Vec<String> = widths.iter().map(|width| "─".repeat(*width)).collect();
                lines.push(Line::styled(rule.join("─┼─"), Style::DIM));
            }
        }
        lines
    }

    /// Each row as its cells under each other, named by the heading.
    fn list(self, width: usize) -> Vec<Line> {
        let mut rows = self.rows.into_iter();
        let heading = rows.next().unwrap_or_default();
        let mut lines = Vec::new();
        for row in rows {
            if !lines.is_empty() {
                lines.push(Line::new());
            }
            for (column, cell) in row.into_iter().enumerate() {
                let mut line = Line::new();
                if let Some(name) = heading.get(column).filter(|name| !name.is_empty()) {
                    line.push(format!("{}: ", name.text()), Style::DIM);
                }
                line.append(cell);
                lines.extend(line.wrapped(width, &Line::new()));
            }
        }
        lines
    }
}

#[cfg(test)]
mod tests {
    use super::super::render;
    use crate::term::{Line, Theme};

    fn shown(source: &str, width: usize) -> Vec<String> {
        render(source, width, Theme::default())
            .iter()
            .map(Line::text)
            .collect()
    }

    const TABLE: &str = "| Name | Count |\n|:--|--:|\n| 剪贴板 | 3 |\n| ab | 12 |";

    #[test]
    fn columns_line_up_also_with_wide_characters() {
        assert_eq!(
            shown(TABLE, 40),
            [
                "Name   │ Count",
                "───────┼──────",
                "剪贴板 │     3",
                "ab     │    12"
            ]
        );
    }

    #[test]
    fn cells_wrap_when_the_terminal_is_narrow() {
        let source = "| a | b |\n|-|-|\n| one two three | x |";
        assert_eq!(
            shown(source, 12),
            [
                "a        │ b",
                "─────────┼──",
                "one two  │ x",
                "three    │ "
            ]
        );
    }

    #[test]
    fn a_table_that_cannot_fit_becomes_a_list() {
        assert_eq!(
            shown("| Command | Meaning |\n|-|-|\n| deckclip | a tool |", 10),
            ["Command:", "deckclip", "Meaning: a", "tool"]
        );
    }
}
