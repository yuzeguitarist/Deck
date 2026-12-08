//! The terminal while deckclip draws in it: keys arrive one by one and pastes whole. It is given
//! back as it was however deckclip ends.

use std::fs::{File, OpenOptions};
use std::io::{self, IsTerminal, Write};
use std::os::fd::{AsFd, AsRawFd};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::task::Poll;
use std::time::{Duration, Instant};

use crossterm::event::{Event, EventStream};
use crossterm::terminal::{disable_raw_mode, enable_raw_mode, size};
use futures_util::StreamExt;

use super::color::{Color, Ground, Ink};
use super::panel::{Panel, Place};
use super::picture::{self, Picture};
use super::screen::{Cursor, Screen};
use super::style::Line;
use super::window::Window;

/// Pastes arrive as one event, and so do keys with modifiers that plain terminals cannot tell apart.
/// The terminal says when its window is in front, and keeps the title it had.
const START: &str = "\x1b[22;0t\x1b[?2004h\x1b[?1004h\x1b[>1u";
const STOP: &str = "\x1b[<u\x1b[?1004l\x1b[?2004l\x1b[?25h\x1b[23;0t";
/// A page of its own, and the mouse: its buttons, its wheel and where it is.
const ENTER: &str = "\x1b[?1049h\x1b[2J";
const MOUSE: &str = "\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h";
const LEAVE: &str = "\x1b[?1006l\x1b[?1003l\x1b[?1002l\x1b[?1000l\x1b[?1049l";
/// How long a terminal may take to say which colours it has.
const REPLY_PATIENCE: Duration = Duration::from_millis(250);

static ACTIVE: AtomicBool = AtomicBool::new(false);
static FULL: AtomicBool = AtomicBool::new(false);

pub struct Session {
    surface: Surface,
    events: Option<EventStream>,
    pub theme: Theme,
    ink: Ink,
}

enum Surface {
    /// Inline mode: draws below the existing output.
    Below(Screen<File>),
    /// Full-screen mode on the alternate screen.
    Full(Window<File>),
}

/// Tones that fit the terminal's own background; none where it does not tell.
#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
pub struct Theme {
    /// Behind the row that is chosen.
    pub selection: Option<Color>,
    /// Behind what the person wrote.
    pub message: Option<Color>,
    /// Behind a dialog.
    pub panel: Option<Color>,
    /// Behind a name or a bit of code within text.
    pub chip: Option<Color>,
    /// Behind text that is marked to be copied.
    pub marked: Option<Color>,
    /// What is behind everything.
    pub ground: Option<Ground>,
    /// Whether the terminal shows pictures.
    pub has_pictures: bool,
}

impl Theme {
    fn of(ink: Ink, has_pictures: bool) -> Self {
        let tone = |tone| ink.ground.map(|_| Color::Tone(tone));
        Self {
            selection: tone(15),
            message: tone(11),
            panel: tone(7),
            chip: tone(13),
            marked: tone(30),
            ground: ink.ground,
            has_pictures,
        }
    }
}

impl Session {
    /// Whether there is a person at a terminal to draw for.
    pub fn is_possible() -> bool {
        (io::stdin().is_terminal() || io::stderr().is_terminal())
            && std::env::var("TERM").as_deref() != Ok("dumb")
            && terminal().is_ok()
    }

    /// Draws below what was printed before.
    pub fn start() -> io::Result<Self> {
        Self::begin(false)
    }

    /// Takes the whole terminal, and gives back what was there.
    pub fn start_full() -> io::Result<Self> {
        Self::begin(true)
    }

    fn begin(is_full: bool) -> io::Result<Self> {
        let mut out = terminal()?;
        enable_raw_mode()?;
        ACTIVE.store(true, Ordering::SeqCst);
        restore_after_panic();
        let mut ink = Ink::plain(colors());
        let mut has_pictures = false;
        if ink.colors {
            let reply = ask(&mut out, is_full);
            ink.ground = ground(&reply, has_every_color());
            has_pictures = String::from_utf8_lossy(&reply).contains(picture::YES);
            // All of the terminal can have colours of its own; a part of it would stand out.
            if ink.ground.is_none() && is_full {
                ink.ground = Some(Ground::usual(is_dark(), has_every_color()));
                ink.paints = true;
            }
        }
        FULL.store(is_full, Ordering::SeqCst);
        Ok(Self {
            surface: Surface::take(is_full, ink)?,
            events: Some(EventStream::new()),
            theme: Theme::of(ink, has_pictures),
            ink,
        })
    }

    /// Whether the page has colours of its own, so that its edge is to be seen.
    pub fn has_edge(&self) -> bool {
        self.ink.paints
    }

    /// Columns and rows.
    pub fn size(&self) -> (usize, usize) {
        match &self.surface {
            Surface::Below(screen) => screen.size(),
            Surface::Full(window) => window.size(),
        }
    }

    /// Draws a page. Where there is none, only its dialogs show.
    pub fn draw(&mut self, page: Vec<Line>, cursor: Option<Cursor>) -> io::Result<()> {
        match &mut self.surface {
            Surface::Below(_) => Ok(()),
            Surface::Full(window) => window.draw(page, cursor),
        }
    }

    /// Shows a picture with the page that is drawn next, or none any more.
    pub fn set_picture(&mut self, picture: Option<Picture>) {
        if let Surface::Full(window) = &mut self.surface {
            window.set_picture(picture);
        }
    }

    /// Sends the picture again, should this be another window of the same terminal.
    pub fn renew_picture(&mut self) {
        if let Surface::Full(window) = &mut self.surface {
            window.renew_picture();
        }
    }

    /// Whether the page has to be drawn again for its picture.
    pub fn owes_picture(&self) -> bool {
        matches!(&self.surface, Surface::Full(window) if window.owes_picture())
    }

    /// Where dialogs stand: above a row, from a column on and so wide.
    pub fn stand_on(&mut self, row: usize, column: usize, width: usize) {
        if let Surface::Full(window) = &mut self.surface {
            window.stand_on(row, column, width);
        }
    }

    /// Changes what is behind a dialog that is drawn next.
    pub fn put_behind(&mut self, page: Vec<Line>) {
        if let Surface::Full(window) = &mut self.surface {
            window.put_behind(page);
        }
    }

    /// How wide and how high the lines of a dialog may be.
    pub fn room(&self) -> (usize, usize) {
        let (columns, rows) = self.size();
        match &self.surface {
            Surface::Below(_) => (columns.min(110), rows.saturating_sub(7).clamp(3, 16)),
            Surface::Full(window) => window.room(),
        }
    }

    /// Draws a dialog. It stays until something else is drawn.
    pub fn show(&mut self, panel: Panel) -> io::Result<Place> {
        match &mut self.surface {
            Surface::Below(screen) => {
                let (rows, cursor, place) = panel.below(screen.columns());
                screen.draw(Vec::new(), rows, cursor)?;
                Ok(place)
            }
            Surface::Full(window) => window.show(panel, self.theme),
        }
    }

    /// Prints something that stays, where the terminal is not one page.
    pub fn print(&mut self, lines: Vec<Line>) -> io::Result<()> {
        match &mut self.surface {
            Surface::Below(screen) => screen.draw(lines, Vec::new(), None),
            Surface::Full(_) => Ok(()),
        }
    }

    /// Rings the bell, which most terminals show on a window in the background.
    pub fn ring(&mut self) -> io::Result<()> {
        self.write("\x07")
    }

    /// Names the window or tab after what goes on in it.
    pub fn set_title(&mut self, title: &str) -> io::Result<()> {
        let title: String = title.chars().filter(|c| !c.is_control()).collect();
        self.write(&format!("\x1b]0;{title}\x07"))
    }

    fn write(&mut self, sequence: &str) -> io::Result<()> {
        match &mut self.surface {
            Surface::Below(screen) => screen.write(sequence),
            Surface::Full(window) => window.write(sequence),
        }
    }

    /// Sends everything again, should something else have written to the terminal.
    pub fn redraw(&mut self) -> io::Result<()> {
        match &mut self.surface {
            Surface::Below(_) => Ok(()),
            Surface::Full(window) => window.redraw(),
        }
    }

    /// Stops deckclip as ctrl+z does, until the shell brings it back.
    pub fn suspend(&mut self) -> io::Result<()> {
        // SAFETY: raising a signal has no conditions.
        self.lend(|| unsafe {
            libc::raise(libc::SIGTSTP);
        })
    }

    /// The next key, click, paste or change of size. The terminal being closed ends deckclip.
    pub async fn next(&mut self) -> io::Result<Event> {
        let events = self.events.get_or_insert_with(EventStream::new);
        let event = events.next().await;
        self.take(event)
    }

    /// Drains pending events, so that a burst causes one redraw.
    pub async fn next_now(&mut self) -> io::Result<Option<Event>> {
        let events = self.events.get_or_insert_with(EventStream::new);
        match std::future::poll_fn(|context| Poll::Ready(events.poll_next_unpin(context))).await {
            Poll::Ready(event) => self.take(event).map(Some),
            Poll::Pending => Ok(None),
        }
    }

    fn take(&mut self, event: Option<io::Result<Event>>) -> io::Result<Event> {
        let event = event.unwrap_or_else(|| Err(io::ErrorKind::UnexpectedEof.into()))?;
        if let Event::Resize(columns, rows) = event {
            let size = (columns.into(), rows.into());
            match &mut self.surface {
                Surface::Below(screen) => screen.resize(size)?,
                Surface::Full(window) => window.resize(size)?,
            }
        }
        Ok(event)
    }

    /// Removes what is drawn and lets `work` have the terminal, for an editor or a sign-in.
    pub fn lend<T>(&mut self, work: impl FnOnce() -> T) -> io::Result<T> {
        if let Surface::Below(screen) = &mut self.surface {
            screen.clear()?;
        }
        self.events = None;
        restore();
        let result = work();
        enable_raw_mode()?;
        ACTIVE.store(true, Ordering::SeqCst);
        self.surface = Surface::take(matches!(self.surface, Surface::Full(_)), self.ink)?;
        Ok(result)
    }

    /// Gives the terminal back and prints the last lines.
    pub fn finish(mut self, last: &[Line]) -> io::Result<()> {
        self.clear();
        restore();
        let mut text = String::new();
        for line in last {
            line.write(&mut text, self.ink);
            text.push('\n');
        }
        terminal()?.write_all(text.as_bytes())
    }

    fn clear(&mut self) {
        if let Surface::Below(screen) = &mut self.surface {
            let _ = screen.clear();
        }
    }
}

impl Surface {
    fn take(is_full: bool, ink: Ink) -> io::Result<Self> {
        let mut out = terminal()?;
        if is_full {
            // Terminals keep the keys of each page apart, so that comes after entering it.
            out.write_all([ENTER, START, MOUSE].concat().as_bytes())?;
            return Ok(Self::Full(Window::new(out, terminal_size(), ink)));
        }
        out.write_all(START.as_bytes())?;
        Ok(Self::Below(Screen::new(out, terminal_size(), ink)))
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        if ACTIVE.load(Ordering::SeqCst) {
            self.clear();
        }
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
        if FULL.load(Ordering::SeqCst) {
            let _ = out.write_all(LEAVE.as_bytes());
        }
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

/// Asks for the colours of text and background, whether there can be pictures, and for the terminal's
/// kind after that. Every terminal answers the last, so one that does not know the others is not
/// waited for.
fn ask(out: &mut File, wants_pictures: bool) -> Vec<u8> {
    let Ok(input) = OpenOptions::new().read(true).write(true).open("/dev/tty") else {
        return Vec::new();
    };
    // Terminal.app prints the query instead of ignoring it.
    let knows_questions = std::env::var("TERM_PROGRAM").as_deref() != Ok("Apple_Terminal");
    let about_pictures = if wants_pictures && knows_questions {
        picture::QUESTION
    } else {
        ""
    };
    let questions = format!("\x1b]10;?\x1b\\\x1b]11;?\x1b\\{about_pictures}\x1b[c");
    match out.write_all(questions.as_bytes()) {
        Ok(()) => read_reply(&input),
        Err(_) => Vec::new(),
    }
}

fn ground(reply: &[u8], is_exact: bool) -> Option<Ground> {
    let reply = String::from_utf8_lossy(reply);
    let background = color_in(&reply, "]11;")?;
    let luminance = 0.2126 * background[0] + 0.7152 * background[1] + 0.0722 * background[2];
    let usual = if luminance < 0.5 { 0.86 } else { 0.1 };
    Some(Ground {
        background,
        text: color_in(&reply, "]10;").unwrap_or([usual; 3]),
        is_exact,
    })
}

/// Falls back to the system appearance when the terminal reports no colors.
fn is_dark() -> bool {
    let defaults = Command::new("/usr/bin/defaults")
        .args(["read", "-g", "AppleInterfaceStyle"])
        .stderr(Stdio::null())
        .output();
    defaults.is_ok_and(|it| it.stdout.starts_with(b"Dark"))
}

fn has_every_color() -> bool {
    let is = |name: &str, values: &[&str]| {
        std::env::var(name).is_ok_and(|value| values.iter().any(|it| value.contains(it)))
    };
    is("COLORTERM", &["truecolor", "24bit"])
        || is("TERM_PROGRAM", &["iTerm", "WezTerm", "ghostty", "vscode"])
        || is("TERM", &["kitty", "ghostty", "direct"])
}

fn read_reply(input: &File) -> Vec<u8> {
    let until = Instant::now() + REPLY_PATIENCE;
    let mut reply = Vec::new();
    loop {
        let left = until.saturating_duration_since(Instant::now());
        let mut byte = 0u8;
        // SAFETY: `byte` has room for the one byte that is read.
        if !is_readable(input, left)
            || unsafe { libc::read(input.as_raw_fd(), (&raw mut byte).cast(), 1) } != 1
        {
            return reply;
        }
        reply.push(byte);
        // The answer to the second question ends in "c".
        if byte == b'c' && reply.windows(3).any(|part| part == b"\x1b[?") {
            return reply;
        }
    }
}

/// Waits for something to read. On macOS `poll` cannot wait for `/dev/tty`, but `select` can.
fn is_readable(input: &File, patience: Duration) -> bool {
    let descriptor = input.as_raw_fd();
    let mut patience = libc::timeval {
        tv_sec: patience.as_secs() as libc::time_t,
        tv_usec: patience.subsec_micros() as libc::suseconds_t,
    };
    if descriptor as usize >= libc::FD_SETSIZE {
        return false;
    }
    // SAFETY: the set is initialized before it is used, and the descriptor is open and fits into it.
    unsafe {
        let mut set = std::mem::zeroed::<libc::fd_set>();
        libc::FD_ZERO(&raw mut set);
        libc::FD_SET(descriptor, &raw mut set);
        let none = std::ptr::null_mut();
        libc::select(descriptor + 1, &raw mut set, none, none, &raw mut patience) > 0
    }
}

/// The colour in an answer like `ESC ] 11 ; rgb:1e1e/1e1e/2e2e ESC \`, each part from 0 to 1.
fn color_in(reply: &str, question: &str) -> Option<[f32; 3]> {
    let answer = &reply[reply.find(question)? + question.len()..];
    let mut channels = answer.strip_prefix("rgb:")?.split('/').map(|channel| {
        let end = channel.find(|c: char| !c.is_ascii_hexdigit());
        let digits = &channel[..end.unwrap_or(channel.len())];
        let value = u32::from_str_radix(digits, 16).ok()? as f32;
        Some(value / (16f32.powi(digits.len() as i32) - 1.0))
    });
    let mut next = || channels.next().flatten();
    Some([next()?, next()?, next()?])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_terminal_tells_its_colours() {
        let reply = b"\x1b]10;rgb:dddd/dddd/dddd\x1b\\\x1b]11;rgb:1e1e/1e1e/2e2e\x1b\\\x1b[?62c";
        let dark = ground(reply, true).unwrap();
        assert!(dark.background[0] < 0.2 && dark.text[0] > 0.8);
        // Some tell only the background.
        let light = ground(b"\x1b]11;rgb:ff/ff/f0\x07\x1b[?62c", false).unwrap();
        assert!(light.background[0] > 0.9 && light.text[0] < 0.2);
        assert_eq!(ground(b"\x1b[?62;22c", true), None);
    }
}
