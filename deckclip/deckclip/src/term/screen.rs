//! A part of the terminal that is redrawn in place, below everything already printed.
//!
//! Finished text is printed once, above the live part, and belongs to the terminal from then on: it
//! scrolls, is selected, searched and copied like any other output and is still there afterwards.

use std::fmt::Write as _;
use std::fs::File;
use std::io::{self, IsTerminal, Write};
use std::os::fd::{AsFd, AsRawFd};

use super::color::Ink;
use super::session::{colors, terminal_size};
use super::style::Line;

/// Where the text cursor is, counted from the first live line.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Cursor {
    pub row: usize,
    pub column: usize,
}

pub struct Screen<W: Write> {
    out: W,
    size: (usize, usize),
    ink: Ink,
    /// The live lines as they were last drawn, and the row the cursor was left on.
    drawn: Vec<Line>,
    cursor_row: usize,
    cursor: Option<Cursor>,
    frame: String,
}

impl Screen<File> {
    /// A screen at standard output or standard error, if that is a terminal. The keyboard stays with
    /// the terminal.
    pub fn at(stream: impl IsTerminal + AsFd + AsRawFd) -> Option<Self> {
        if !stream.is_terminal() || std::env::var("TERM").as_deref() == Ok("dumb") {
            return None;
        }
        let out = File::from(stream.as_fd().try_clone_to_owned().ok()?);
        Some(Self::new(out, terminal_size(), Ink::plain(colors())))
    }
}

impl<W: Write> Screen<W> {
    /// `size` is columns and rows.
    pub fn new(out: W, size: (usize, usize), ink: Ink) -> Self {
        Self {
            out,
            size,
            ink,
            drawn: Vec::new(),
            cursor_row: 0,
            cursor: None,
            frame: String::with_capacity(4096),
        }
    }

    pub fn columns(&self) -> usize {
        self.size.0
    }

    pub fn size(&self) -> (usize, usize) {
        self.size
    }

    /// Prints `finished` above the live part and draws `live` as the live part. Of more lines than
    /// the terminal has rows, the last are drawn.
    pub fn draw(
        &mut self,
        finished: Vec<Line>,
        mut live: Vec<Line>,
        cursor: Option<Cursor>,
    ) -> io::Result<()> {
        let cut = live.len().saturating_sub(self.size.1);
        live.drain(..cut);
        let cursor = cursor.and_then(|cursor| {
            Some(Cursor {
                row: cursor.row.checked_sub(cut)?,
                ..cursor
            })
        });
        if finished.is_empty() && live == self.drawn && cursor == self.cursor {
            return Ok(());
        }

        // The terminal shows the frame at once when it knows this mode, so nothing flickers.
        let mut frame = std::mem::take(&mut self.frame);
        frame.clear();
        frame.push_str("\x1b[?2026h\x1b[?25l");
        self.go_to_first_row(&mut frame);
        // Rows above the first difference stay as they are.
        let same = if finished.is_empty() {
            live.iter()
                .zip(&self.drawn)
                .take_while(|(new, old)| new == old)
                .count()
                .min(live.len().saturating_sub(1))
        } else {
            0
        };
        if same > 0 {
            let _ = write!(frame, "\x1b[{same}B");
        }
        for line in &finished {
            self.write_row(&mut frame, line);
            frame.push_str("\r\n");
        }
        for (index, line) in live.iter().enumerate().skip(same) {
            self.write_row(&mut frame, line);
            if index + 1 < live.len() {
                frame.push_str("\r\n");
            }
        }
        // What is left of a taller frame.
        frame.push_str("\x1b[J");

        let last_row = live.len().saturating_sub(1);
        let target = cursor.map_or(last_row, |cursor| cursor.row.min(last_row));
        if target < last_row {
            let _ = write!(frame, "\x1b[{}A", last_row - target);
        }
        frame.push('\r');
        if let Some(cursor) = cursor {
            if cursor.column > 0 {
                let _ = write!(frame, "\x1b[{}C", cursor.column);
            }
            frame.push_str("\x1b[?25h");
        }
        frame.push_str("\x1b[?2026l");
        let write_result = self
            .out
            .write_all(frame.as_bytes())
            .and_then(|()| self.out.flush());
        self.frame = frame;
        write_result?;
        self.drawn = live;
        self.cursor_row = target;
        self.cursor = cursor;
        Ok(())
    }

    /// The terminal has a new size. One that became narrower has broken the live lines into more rows.
    pub fn resize(&mut self, size: (usize, usize)) -> io::Result<()> {
        let columns = size.0.max(1);
        let rows_of = |line: &Line| line.width().div_ceil(columns).max(1);
        let above: usize = self.drawn.iter().take(self.cursor_row).map(rows_of).sum();
        let within = self
            .cursor
            .map_or(0, |cursor| cursor.column.min(self.size.0) / columns);
        self.size = size;
        let mut frame = std::mem::take(&mut self.frame);
        frame.clear();
        self.cursor_row = above + within;
        self.go_to_first_row(&mut frame);
        frame.push_str("\x1b[J");
        self.drawn.clear();
        self.cursor = None;
        let write_result = self
            .out
            .write_all(frame.as_bytes())
            .and_then(|()| self.out.flush());
        self.frame = frame;
        write_result
    }

    /// Removes the live part, so something else can use the terminal from here.
    pub fn clear(&mut self) -> io::Result<()> {
        let mut frame = std::mem::take(&mut self.frame);
        frame.clear();
        self.go_to_first_row(&mut frame);
        frame.push_str("\x1b[J\x1b[?25h");
        self.drawn.clear();
        self.cursor = None;
        let write_result = self
            .out
            .write_all(frame.as_bytes())
            .and_then(|()| self.out.flush());
        self.frame = frame;
        write_result
    }

    /// Sends something that does not move the cursor of the live part.
    pub fn write(&mut self, sequence: &str) -> io::Result<()> {
        self.out.write_all(sequence.as_bytes())?;
        self.out.flush()
    }

    fn go_to_first_row(&mut self, frame: &mut String) {
        if self.cursor_row > 0 {
            let _ = write!(frame, "\x1b[{}A", self.cursor_row);
        }
        frame.push('\r');
        self.cursor_row = 0;
    }

    /// A row ends with the rest of the line cleared. One as wide as the terminal has nothing to clear,
    /// and clearing would take its last character.
    fn write_row(&self, frame: &mut String, line: &Line) {
        let fills_row = line.write_truncated(frame, self.size.0, self.ink, false);
        if !fills_row {
            frame.push_str("\x1b[K");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A terminal that takes what the screen writes.
    struct Terminal {
        parser: vt100::Parser,
    }

    impl Write for &mut Terminal {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            self.parser.process(bytes);
            Ok(bytes.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    impl Terminal {
        fn new(columns: u16, rows: u16) -> Self {
            Self {
                parser: vt100::Parser::new(
                    rows.try_into().unwrap(),
                    columns.try_into().unwrap(),
                    100,
                ),
            }
        }

        fn rows(&self) -> Vec<String> {
            let (_, columns) = self.parser.screen().size();
            let mut rows: Vec<String> = self.parser.screen().rows(0, columns.get()).collect();
            while rows.last().is_some_and(String::is_empty) {
                rows.pop();
            }
            rows
        }
    }

    fn lines(texts: &[&str]) -> Vec<Line> {
        texts.iter().map(|text| Line::from(*text)).collect()
    }

    #[test]
    fn finished_text_stays_above_the_live_part() {
        let mut terminal = Terminal::new(20, 10);
        let mut screen = Screen::new(&mut terminal, (20, 10), Ink::plain(true));
        screen
            .draw(vec![], lines(&["thinking", "> "]), None)
            .unwrap();
        screen
            .draw(lines(&["Hello"]), lines(&["writing", "> "]), None)
            .unwrap();
        screen
            .draw(lines(&["Bye"]), lines(&["> next"]), None)
            .unwrap();
        assert_eq!(terminal.rows(), ["Hello", "Bye", "> next"]);
    }

    #[test]
    fn a_smaller_frame_leaves_nothing_behind() {
        let mut terminal = Terminal::new(20, 10);
        let mut screen = Screen::new(&mut terminal, (20, 10), Ink::plain(true));
        let tall = lines(&["one", "two", "three", "four"]);
        screen
            .draw(vec![], tall, Some(Cursor { row: 1, column: 2 }))
            .unwrap();
        screen.draw(vec![], lines(&["one"]), None).unwrap();
        assert_eq!(terminal.rows(), ["one"]);
    }

    #[test]
    fn the_cursor_is_where_it_is_asked_to_be() {
        let mut terminal = Terminal::new(20, 10);
        let mut screen = Screen::new(&mut terminal, (20, 10), Ink::plain(true));
        let live = lines(&["top", "input", "hint"]);
        for column in [5, 0, 3] {
            screen
                .draw(vec![], live.clone(), Some(Cursor { row: 1, column }))
                .unwrap();
        }
        assert_eq!(terminal.parser.screen().cursor_position(), (1, 3));
        assert_eq!(terminal.rows(), ["top", "input", "hint"]);
    }

    #[test]
    fn output_scrolls_when_the_terminal_is_full() {
        let mut terminal = Terminal::new(20, 4);
        let mut screen = Screen::new(&mut terminal, (20, 4), Ink::plain(true));
        screen.draw(vec![], lines(&["> "]), None).unwrap();
        for text in ["1", "2", "3", "4", "5"] {
            screen.draw(lines(&[text]), lines(&["> "]), None).unwrap();
        }
        assert_eq!(terminal.rows(), ["3", "4", "5", "> "]);
        terminal.parser.screen_mut().set_scrollback(2);
        assert_eq!(terminal.rows()[0], "1");
    }

    #[test]
    fn a_part_taller_than_the_terminal_shows_its_end() {
        let mut terminal = Terminal::new(20, 3);
        let mut screen = Screen::new(&mut terminal, (20, 3), Ink::plain(true));
        let live = lines(&["1", "2", "3", "4", "5"]);
        screen
            .draw(vec![], live, Some(Cursor { row: 4, column: 1 }))
            .unwrap();
        screen.draw(vec![], lines(&["a", "b"]), None).unwrap();
        assert_eq!(terminal.rows(), ["a", "b"]);
    }

    #[test]
    fn full_rows_keep_their_last_character() {
        let mut terminal = Terminal::new(5, 4);
        let mut screen = Screen::new(&mut terminal, (5, 4), Ink::plain(true));
        screen
            .draw(lines(&["12345"]), lines(&["abcde", "x"]), None)
            .unwrap();
        assert_eq!(terminal.rows(), ["12345", "abcde", "x"]);
    }

    #[test]
    fn narrowing_the_terminal_leaves_no_remains() {
        // The live part before the change, as a terminal of eight columns shows it after.
        let mut terminal = Terminal::new(8, 10);
        terminal
            .parser
            .process(b"shell\r\n0123456789\r\nabcdefghijkl");
        let mut screen = Screen::new(&mut terminal, (12, 10), Ink::plain(true));
        screen.drawn = lines(&["0123456789", "abcdefghijkl"]);
        screen.cursor_row = 1;
        screen.cursor = Some(Cursor { row: 1, column: 12 });
        screen.resize((8, 10)).unwrap();
        screen.draw(vec![], lines(&["new"]), None).unwrap();
        assert_eq!(terminal.rows(), ["shell", "new"]);
    }

    #[test]
    fn nothing_is_sent_when_nothing_changed() {
        let mut out = Vec::new();
        let mut screen = Screen::new(&mut out, (20, 5), Ink::plain(true));
        let cursor = Some(Cursor { row: 0, column: 1 });
        screen.draw(vec![], lines(&["a"]), cursor).unwrap();
        screen.draw(vec![], lines(&["a"]), cursor).unwrap();
        let frames = String::from_utf8(out).unwrap();
        assert_eq!(frames.matches("\x1b[?2026h").count(), 1);
    }
}
