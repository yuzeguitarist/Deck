//! The whole terminal as one page, with what was there before kept for later. Rows that did not
//! change are not sent again.

use std::fmt::Write as _;
use std::io::{self, Write};

use super::color::Ink;
use super::panel::{Panel, Place};
use super::picture::{Picture, Shown};
use super::screen::Cursor;
use super::session::Theme;
use super::style::Line;

pub struct Window<W: Write> {
    out: W,
    size: (usize, usize),
    ink: Ink,
    /// What is behind a dialog.
    page: Vec<Line>,
    /// The last frame sent; empty if the screen content is unknown.
    drawn: Vec<Line>,
    cursor: Option<Cursor>,
    /// The place dialogs stand on.
    base: Place,
    picture: Option<Picture>,
    shown: Shown,
    frame: String,
}

impl<W: Write> Window<W> {
    /// `size` is columns and rows.
    pub fn new(out: W, size: (usize, usize), ink: Ink) -> Self {
        Self {
            out,
            size,
            ink,
            page: Vec::new(),
            drawn: Vec::new(),
            cursor: None,
            base: Place {
                row: size.1,
                column: 0,
                width: size.0,
                height: 0,
            },
            picture: None,
            shown: Shown::default(),
            frame: String::with_capacity(4096),
        }
    }

    pub fn set_picture(&mut self, picture: Option<Picture>) {
        self.picture = picture;
    }

    /// Sends the picture again, should this be another window of the same terminal.
    pub fn renew_picture(&mut self) {
        if self.picture.is_some() {
            self.shown.forget();
        }
    }

    /// Whether there is a picture still to be sent.
    pub fn owes_picture(&self) -> bool {
        self.picture.is_some() && self.shown.is_waiting()
    }

    pub fn stand_on(&mut self, row: usize, column: usize, width: usize) {
        self.base = Place {
            row,
            column,
            width,
            height: 0,
        };
    }

    /// How wide and how high the lines of a dialog may be.
    pub fn room(&self) -> (usize, usize) {
        Panel::room((self.base.width, self.base.row))
    }

    pub fn size(&self) -> (usize, usize) {
        self.size
    }

    /// Draws a page of as many lines as the terminal has rows.
    pub fn draw(&mut self, page: Vec<Line>, cursor: Option<Cursor>) -> io::Result<()> {
        self.page.clone_from(&page);
        self.paint(page, cursor, self.picture)
    }

    pub fn put_behind(&mut self, page: Vec<Line>) {
        self.page = page;
    }

    /// Draws a dialog in front of the page.
    pub fn show(&mut self, panel: Panel, theme: Theme) -> io::Result<Place> {
        let mut rows = self.page.clone();
        rows.resize(self.size.1, Line::new());
        let (place, cursor) = panel.draw(&mut rows, self.base, theme);
        // A picture would be in front of the dialog, which has a title above its lines.
        let top = place.row.saturating_sub(3);
        let picture = self.picture.filter(|picture| picture.is_above(top));
        self.paint(rows, cursor, picture)?;
        Ok(place)
    }

    pub fn resize(&mut self, size: (usize, usize)) -> io::Result<()> {
        self.size = size;
        self.redraw()
    }

    /// Forgets what the terminal shows, so that the next page is sent whole.
    pub fn redraw(&mut self) -> io::Result<()> {
        self.drawn.clear();
        self.shown.forget();
        self.write("\x1b[0m\x1b[2J")
    }

    /// Sends something that draws nothing.
    pub fn write(&mut self, sequence: &str) -> io::Result<()> {
        self.out.write_all(sequence.as_bytes())?;
        self.out.flush()
    }

    fn paint(
        &mut self,
        mut rows: Vec<Line>,
        cursor: Option<Cursor>,
        picture: Option<Picture>,
    ) -> io::Result<()> {
        rows.resize(self.size.1, Line::new());
        let picture = self.shown.change(picture);
        if rows == self.drawn && cursor == self.cursor && picture.is_empty() {
            return Ok(());
        }
        // The terminal shows the frame at once when it knows this mode, so nothing flickers.
        let mut frame = std::mem::take(&mut self.frame);
        frame.clear();
        frame.push_str("\x1b[?2026h\x1b[?25l");
        for (index, row) in rows.iter().enumerate() {
            if self.drawn.get(index) == Some(row) {
                continue;
            }
            let _ = write!(frame, "\x1b[{};1H", index + 1);
            let fills_row = row.write_truncated(&mut frame, self.size.0, self.ink, self.ink.paints);
            // Clearing to the end of a full row would erase its last cell.
            if !fills_row {
                frame.push_str("\x1b[K");
            }
        }
        frame.push_str(&picture);
        if let Some(Cursor { row, column }) = cursor {
            let column = column.min(self.size.0.saturating_sub(1));
            let _ = write!(frame, "\x1b[{};{}H\x1b[?25h", row + 1, column + 1);
        }
        frame.push_str("\x1b[?2026l");
        let write_result = self.write(&frame);
        self.frame = frame;
        write_result?;
        self.drawn = rows;
        self.cursor = cursor;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lines(texts: &[&str]) -> Vec<Line> {
        texts.iter().map(|text| Line::from(*text)).collect()
    }

    fn shown(sent: &[u8], size: (u16, u16)) -> Vec<String> {
        let (columns, rows) = size;
        let mut parser =
            vt100::Parser::new(rows.try_into().unwrap(), columns.try_into().unwrap(), 0);
        parser.process(sent);
        parser.screen().rows(0, columns).collect()
    }

    #[test]
    fn only_rows_that_changed_are_sent() {
        let mut out = Vec::new();
        let mut window = Window::new(&mut out, (10, 3), Ink::plain(true));
        window.draw(lines(&["one", "two", "three"]), None).unwrap();
        window.draw(lines(&["one", "2", "three"]), None).unwrap();
        window.draw(lines(&["one", "2", "three"]), None).unwrap();
        let sent = String::from_utf8(out.clone()).unwrap();
        assert_eq!(sent.matches("one").count(), 1);
        assert_eq!(sent.matches("\x1b[?2026h").count(), 2);
        assert_eq!(shown(&out, (10, 3)), ["one", "2", "three"]);
    }

    #[test]
    fn a_dialog_leaves_the_page_around_it() {
        let mut out = Vec::new();
        let mut window = Window::new(&mut out, (40, 12), Ink::plain(true));
        window.draw(lines(&["behind"]), None).unwrap();
        let panel = Panel::new("Title").with(lines(&["inside"]));
        window.show(panel, Theme::default()).unwrap();
        window.draw(lines(&["behind"]), None).unwrap();
        let rows = shown(&out, (40, 12));
        assert_eq!(rows[0], "behind");
        assert!(rows[1..].iter().all(String::is_empty), "{rows:?}");
    }
}
