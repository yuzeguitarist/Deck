//! A dialog: above where the person writes, or below what was printed where there is no window.

use super::color::Color;
use super::screen::Cursor;
use super::session::Theme;
use super::style::{Line, Style};

/// Lines have two empty cells at their start, which a chosen row fills.
pub struct Panel {
    title: Line,
    pub lines: Vec<Line>,
    /// What the keys do: `↑↓ move · enter choose`.
    pub keys: String,
    /// Counted from the first of the lines.
    pub cursor: Option<Cursor>,
}

/// Where the lines of a dialog are in the terminal.
#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
pub struct Place {
    pub row: usize,
    pub column: usize,
    pub width: usize,
    pub height: usize,
}

impl Place {
    /// The line and cell of the dialog at a place in the terminal.
    pub fn find(self, row: usize, column: usize) -> Option<(usize, usize)> {
        let (row, column) = (row.checked_sub(self.row)?, column.checked_sub(self.column)?);
        (row < self.height && column < self.width).then_some((row, column))
    }

    /// Whether a place belongs to the dialog at all, its edge included.
    pub fn is_around(self, row: usize, column: usize) -> bool {
        let rows = self.row.saturating_sub(4)..self.row + self.height + 4;
        let columns = self.column.saturating_sub(1)..=self.column + self.width;
        rows.contains(&row) && columns.contains(&column)
    }
}

impl Panel {
    pub fn new(title: impl Into<Line>) -> Self {
        let mut line = Line::from("  ");
        let title = title
            .into()
            .styled_by(|style| Style::color(Color::TEAL).with(style).bold());
        line.append(title);
        Self {
            title: line,
            lines: Vec::new(),
            keys: String::new(),
            cursor: None,
        }
    }

    pub fn with(mut self, lines: Vec<Line>) -> Self {
        self.lines = lines;
        self
    }

    pub fn keys(mut self, keys: &str) -> Self {
        self.keys = keys.to_string();
        self
    }

    pub fn cursor(mut self, cursor: Option<Cursor>) -> Self {
        self.cursor = cursor;
        self
    }

    /// How wide and how high its lines may be where there are so many columns and rows.
    pub fn room((columns, rows): (usize, usize)) -> (usize, usize) {
        (
            columns.saturating_sub(2).max(8),
            rows.saturating_sub(8).clamp(3, 18),
        )
    }

    /// All rows of a dialog that stands below other text, and its cursor.
    pub fn below(self, columns: usize) -> (Vec<Line>, Option<Cursor>, Place) {
        const ABOVE: usize = 3;
        let place = Place {
            row: ABOVE,
            column: 0,
            width: columns,
            height: self.lines.len(),
        };
        let mut rows = vec![Line::new(), self.title.truncated(columns), Line::new()];
        rows.extend(self.lines);
        if !self.keys.is_empty() {
            rows.push(Line::new());
            rows.push(keys_line(&self.keys, columns));
        }
        let cursor = self.cursor.map(|cursor| Cursor {
            row: cursor.row + ABOVE,
            ..cursor
        });
        (rows, cursor, place)
    }

    /// Puts the dialog on a place of `page`.
    pub(super) fn draw(
        self,
        page: &mut [Line],
        base: Place,
        theme: Theme,
    ) -> (Place, Option<Cursor>) {
        let width = base.width.saturating_sub(2).max(8);
        let mut inside = vec![Line::new(), self.title, Line::new()];
        let above = inside.len();
        let height = self.lines.len();
        inside.extend(self.lines);
        if !self.keys.is_empty() {
            inside.push(Line::new());
            inside.push(keys_line(&self.keys, width));
        }
        inside.push(Line::new());

        // As low as it fits.
        let end = base.row.max(inside.len()).min(page.len().max(inside.len()));
        let top = end - inside.len();
        let last = inside.len() - 1;
        for (index, line) in inside.into_iter().enumerate() {
            let line = line.truncated(width);
            let row = match theme.panel {
                Some(panel) if index == 0 => {
                    Line::styled("▄".repeat(width + 2), Style::color(panel))
                }
                Some(_) => {
                    let mut row = Line::from(" ");
                    row.append(line);
                    row.filled(width + 2, theme.panel)
                }
                None => framed(line, width, index == 0, index == last),
            };
            if let Some(behind) = page.get_mut(top + index) {
                *behind = std::mem::take(behind).with(base.column, row);
            }
        }
        let place = Place {
            row: top + above,
            column: base.column + 1,
            width,
            height,
        };
        let cursor = self.cursor.map(|cursor| Cursor {
            row: cursor.row + place.row,
            column: cursor.column + place.column,
        });
        (place, cursor)
    }
}

/// A row with an edge, where the terminal does not tell which tone would set it off.
fn framed(line: Line, width: usize, is_first: bool, is_last: bool) -> Line {
    let edge = |left: &str, right: &str| {
        Line::styled(format!("{left}{}{right}", "─".repeat(width)), Style::DIM)
    };
    if is_first {
        return edge("╭", "╮");
    }
    if is_last {
        return edge("╰", "╯");
    }
    let mut row = Line::styled("│", Style::DIM);
    row.append(line.filled(width, None));
    row.push("│", Style::DIM);
    row
}

/// Keys and what they do, told apart: as many as fit.
pub fn keys_line(keys: &str, room: usize) -> Line {
    let mut line = Line::new();
    for pair in keys.split(" · ") {
        let (key, about) = pair.split_once(' ').unwrap_or((pair, ""));
        let mut next = Line::from(if line.is_empty() { "  " } else { "   " });
        next.push(key, Style::PLAIN);
        next.push(format!(" {about}"), Style::DIM);
        if line.width() + next.width() > room {
            break;
        }
        line.append(next);
    }
    line
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_dialog_stands_on_its_place_and_knows_where() {
        let mut page = vec![Line::from("x".repeat(40)); 12];
        let panel = Panel::new("Title")
            .with(vec![Line::from("  one"), Line::from("  two")])
            .keys("enter choose")
            .cursor(Some(Cursor { row: 1, column: 2 }));
        let base = Place {
            row: 11,
            column: 2,
            width: 36,
            height: 0,
        };
        let (place, cursor) = panel.draw(&mut page, base, Theme::default());
        let cursor = cursor.unwrap();
        let row = page[cursor.row].cells(cursor.column, cursor.column + 3);
        assert_eq!(row.text(), "two");
        assert_eq!(place.find(cursor.row, cursor.column), Some((1, 2)));
        assert!(page.iter().all(|row| row.width() == 40));
        assert!(page[0].text().starts_with("xxx"));
        assert_eq!(page[11].text(), "x".repeat(40));
        assert!(page[10].text().starts_with("xx╰"));
    }

    #[test]
    fn keys_stand_out_from_what_they_do() {
        let line = keys_line("↑↓ move · enter choose it", 40);
        assert_eq!(line.text(), "  ↑↓ move   enter choose it");
        assert_eq!(line.spans[0].style, Style::PLAIN);
        assert_eq!(keys_line("a one · b two", 10).text(), "  a one");
    }
}
