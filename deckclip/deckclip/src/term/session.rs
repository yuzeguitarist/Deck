//! The terminal while deckclip draws in it: keys arrive one by one and pastes whole. It is given
//! back as it was however deckclip ends.

use std::fs::{File, OpenOptions};
use std::io::{self, IsTerminal, Write};
use std::os::fd::{AsFd, AsRawFd};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use crossterm::event::{Event, EventStream};
use crossterm::terminal::{disable_raw_mode, enable_raw_mode, size};
use futures_util::StreamExt;

use super::screen::{Cursor, Screen};
use super::style::{Color, Line};

/// Pastes arrive as one event, and so do keys with modifiers that plain terminals cannot tell apart.
/// The terminal says when its window is in front, and keeps the title it had.
const START: &str = "\x1b[22;0t\x1b[?2004h\x1b[?1004h\x1b[>1u";
const STOP: &str = "\x1b[<u\x1b[?1004l\x1b[?2004l\x1b[?25h\x1b[23;0t";
/// How long a terminal may take to say what its background is.
const REPLY_PATIENCE: Duration = Duration::from_millis(250);

static ACTIVE: AtomicBool = AtomicBool::new(false);

pub struct Session {
    screen: Screen<File>,
    events: Option<EventStream>,
    pub theme: Theme,
}

/// Backgrounds that fit the terminal's own; none where it does not tell.
#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
pub struct Theme {
    /// Behind the row that is chosen.
    pub selection: Option<Color>,
    /// Behind what the person wrote.
    pub message: Option<Color>,
}

impl Session {
    /// Whether there is a person at a terminal to draw for.
    pub fn is_possible() -> bool {
        (io::stdin().is_terminal() || io::stderr().is_terminal())
            && std::env::var("TERM").as_deref() != Ok("dumb")
            && terminal().is_ok()
    }

    pub fn start() -> io::Result<Self> {
        let mut out = terminal()?;
        enable_raw_mode()?;
        ACTIVE.store(true, Ordering::SeqCst);
        restore_after_panic();
        let theme = if colors() {
            Theme::ask(&mut out)
        } else {
            Theme::default()
        };
        out.write_all(START.as_bytes())?;
        Ok(Self {
            screen: Screen::new(out, terminal_size(), colors()),
            events: Some(EventStream::new()),
            theme,
        })
    }

    pub fn columns(&self) -> usize {
        self.screen.columns()
    }

    pub fn rows(&self) -> usize {
        self.screen.rows()
    }

    pub fn draw(
        &mut self,
        finished: Vec<Line>,
        live: Vec<Line>,
        cursor: Option<Cursor>,
    ) -> io::Result<()> {
        self.screen.draw(finished, live, cursor)
    }

    /// Draws a dialog, set off from what is above it.
    pub fn draw_dialog(&mut self, mut lines: Vec<Line>, cursor: Option<Cursor>) -> io::Result<()> {
        lines.insert(0, Line::new());
        let cursor = cursor.map(|cursor| Cursor {
            row: cursor.row + 1,
            ..cursor
        });
        self.screen.draw(Vec::new(), lines, cursor)
    }

    pub fn ring(&mut self) -> io::Result<()> {
        self.screen.ring()
    }

    /// Names the window or tab after what goes on in it.
    pub fn set_title(&mut self, title: &str) -> io::Result<()> {
        let title: String = title.chars().filter(|c| !c.is_control()).collect();
        self.screen.write(&format!("\x1b]0;{title}\x07"))
    }

    /// Starts again at the top of an empty window.
    pub fn clear_terminal(&mut self) -> io::Result<()> {
        self.screen.clear()?;
        self.screen.write("\x1b[2J\x1b[H")
    }

    /// Stops deckclip as ctrl+z does, until the shell brings it back.
    pub fn suspend(&mut self) -> io::Result<()> {
        // SAFETY: raising a signal has no conditions.
        self.lend(|| unsafe {
            libc::raise(libc::SIGTSTP);
        })
    }

    /// The next key, paste or change of size. The terminal being closed ends deckclip.
    pub async fn next(&mut self) -> io::Result<Event> {
        let events = self.events.get_or_insert_with(EventStream::new);
        let event = events
            .next()
            .await
            .unwrap_or_else(|| Err(io::ErrorKind::UnexpectedEof.into()))?;
        if let Event::Resize(columns, rows) = event {
            self.screen.resize((columns.into(), rows.into()))?;
        }
        Ok(event)
    }

    /// Removes what is drawn and lets `work` have the terminal, for an editor or a sign-in.
    pub fn lend<T>(&mut self, work: impl FnOnce() -> T) -> io::Result<T> {
        self.screen.clear()?;
        self.events = None;
        restore();
        let result = work();
        enable_raw_mode()?;
        ACTIVE.store(true, Ordering::SeqCst);
        let mut out = terminal()?;
        out.write_all(START.as_bytes())?;
        self.screen = Screen::new(out, terminal_size(), colors());
        Ok(result)
    }

    /// Prints the last lines and gives the terminal back.
    pub fn finish(mut self, last: Vec<Line>) -> io::Result<()> {
        self.screen.draw(last, Vec::new(), None)
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.screen.clear();
        restore();
    }
}

/// Where to draw: standard output, or the terminal itself when that leads elsewhere.
fn terminal() -> io::Result<File> {
    if io::stdout().is_terminal() {
        return io::stdout().as_fd().try_clone_to_owned().map(File::from);
    }
    OpenOptions::new().read(true).write(true).open("/dev/tty")
}

pub(super) fn terminal_size() -> (usize, usize) {
    match size() {
        Ok((columns, rows)) if columns > 0 && rows > 0 => (columns.into(), rows.into()),
        _ => (80, 24),
    }
}

/// Whether text may have colours at all.
pub fn colors() -> bool {
    std::env::var_os("NO_COLOR").is_none_or(|value| value.is_empty())
        && std::env::var("TERM").as_deref() != Ok("dumb")
}

fn restore() {
    if !ACTIVE.swap(false, Ordering::SeqCst) {
        return;
    }
    if let Ok(mut out) = terminal() {
        let _ = out.write_all(STOP.as_bytes());
    }
    let _ = disable_raw_mode();
}

fn restore_after_panic() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        let report = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            restore();
            report(info);
        }));
    });
}

impl Theme {
    fn for_background(luminance: f32) -> Self {
        let (selection, message) = if luminance < 0.5 { (5, 3) } else { (20, 22) };
        Self {
            selection: Some(Color::Grey(selection)),
            message: Some(Color::Grey(message)),
        }
    }

    /// Asks for the background colour, and for the terminal's kind after it. Every terminal answers
    /// the second, so one that does not know the first is not waited for.
    fn ask(out: &mut File) -> Self {
        let Ok(input) = OpenOptions::new().read(true).write(true).open("/dev/tty") else {
            return Self::default();
        };
        if out.write_all(b"\x1b]11;?\x1b\\\x1b[c").is_err() {
            return Self::default();
        }
        let reply = read_reply(&input);
        background_luminance(&reply).map_or_else(Self::default, Self::for_background)
    }
}

fn read_reply(input: &File) -> Vec<u8> {
    let until = Instant::now() + REPLY_PATIENCE;
    let mut reply = Vec::new();
    loop {
        let left = until.saturating_duration_since(Instant::now());
        let mut wait = libc::pollfd {
            fd: input.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        // SAFETY: `wait` is one valid entry, and `byte` has room for the one byte that is read.
        let ready = unsafe { libc::poll(&raw mut wait, 1, left.as_millis() as libc::c_int) };
        let mut byte = 0u8;
        if ready <= 0 || unsafe { libc::read(input.as_raw_fd(), (&raw mut byte).cast(), 1) } != 1 {
            return reply;
        }
        reply.push(byte);
        // The answer to the second question ends in "c".
        if byte == b'c' && reply.windows(3).any(|part| part == b"\x1b[?") {
            return reply;
        }
    }
}

/// How bright the colour in an answer like `ESC ] 11 ; rgb:1e1e/1e1e/2e2e ESC \` is, from 0 to 1.
fn background_luminance(reply: &[u8]) -> Option<f32> {
    let reply = String::from_utf8_lossy(reply);
    let start = reply.find("rgb:")? + 4;
    let mut channels = reply[start..].split(|c: char| !c.is_ascii_hexdigit());
    let mut channel = || {
        let digits = channels.next().filter(|digits| !digits.is_empty())?;
        let value = u32::from_str_radix(digits, 16).ok()? as f32;
        Some(value / (16f32.powi(digits.len() as i32) - 1.0))
    };
    let (red, green, blue) = (channel()?, channel()?, channel()?);
    Some(0.2126 * red + 0.7152 * green + 0.0722 * blue)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backgrounds_are_told_light_from_dark() {
        let dark = background_luminance(b"\x1b]11;rgb:1e1e/1e1e/2e2e\x1b\\\x1b[?62c").unwrap();
        let light = background_luminance(b"\x1b]11;rgb:ff/ff/f0\x07").unwrap();
        assert!(dark < 0.2 && light > 0.9);
        assert_eq!(background_luminance(b"\x1b[?62;22c"), None);
        assert_ne!(Theme::for_background(dark), Theme::for_background(light));
    }
}
