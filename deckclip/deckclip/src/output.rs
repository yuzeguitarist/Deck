//! Printing: for people at a terminal, or for the program that reads what deckclip prints.

use std::io::{self, BufRead, IsTerminal, Read, Write};
use std::time::Duration;

use deckclip_core::DeckError;
use serde_json::{json, Value};

use crate::term::{colors, harmless, Color, Ink, Line, Style};
use crate::text::{app, Text};

/// How deckclip ends. Scripts can tell the reasons apart.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Exit {
    Failed = 1,
    /// What was typed makes no sense.
    Usage = 2,
    /// Deck is not running, or its command line is off.
    NoDeck = 3,
    /// No AI account can be used.
    NoAccount = 4,
    /// Something needed a yes and did not get it.
    Denied = 5,
    Interrupted = 130,
}

/// An error that says how deckclip ends.
#[derive(Debug)]
pub struct Ending {
    pub exit: Exit,
    message: String,
}

impl Ending {
    pub fn because(exit: Exit, message: impl Into<String>) -> anyhow::Error {
        anyhow::Error::new(Self {
            exit,
            message: message.into(),
        })
    }

    /// Ends deckclip without a word; what there is to say has been said.
    pub fn quiet(exit: Exit) -> anyhow::Error {
        Self::because(exit, "")
    }
}

impl std::fmt::Display for Ending {
    fn fmt(&self, formatter: &mut std::fmt::Formatter) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for Ending {}

pub fn usage(text: &Text) -> anyhow::Error {
    Ending::because(Exit::Usage, text.get())
}

pub fn exit_of(error: &anyhow::Error) -> Exit {
    if let Some(ending) = error.downcast_ref::<Ending>() {
        return ending.exit;
    }
    match error.downcast_ref::<DeckError>() {
        Some(
            DeckError::NotRunning
            | DeckError::Token { .. }
            | DeckError::Untrusted
            | DeckError::Closed
            | DeckError::Timeout,
        ) => Exit::NoDeck,
        Some(refused) => match refused.code() {
            "CLI_DISABLED" => Exit::NoDeck,
            "NO_ACCOUNT" => Exit::NoAccount,
            "AUTHENTICATION_REQUIRED" => Exit::Denied,
            "BAD_REQUEST" => Exit::Usage,
            "CANCELLED" => Exit::Interrupted,
            _ => Exit::Failed,
        },
        None => Exit::Failed,
    }
}

/// What went wrong, in a word that scripts can rely on.
fn code(error: &anyhow::Error) -> &str {
    match (error.downcast_ref::<DeckError>(), exit_of(error)) {
        (Some(error), _) => error.code(),
        (None, Exit::Usage) => "USAGE",
        (None, Exit::Denied) => "DENIED",
        (None, Exit::Interrupted) => "INTERRUPTED",
        (None, _) => "FAILED",
    }
}

/// What went wrong, for people.
pub fn explain(error: &anyhow::Error) -> String {
    match error.downcast_ref::<DeckError>() {
        Some(DeckError::NotRunning) => app::NOT_RUNNING.to_string(),
        Some(DeckError::Token { path, source }) => app::NO_TOKEN.fill(&[&path.display(), source]),
        Some(DeckError::Untrusted) => app::UNTRUSTED.to_string(),
        Some(DeckError::Closed) => app::CLOSED.to_string(),
        Some(DeckError::Timeout) => app::TIMEOUT.to_string(),
        Some(DeckError::Protocol(_)) => app::DIFFERENT_VERSION.to_string(),
        Some(DeckError::Refused { message, .. }) => message.clone(),
        None => format!("{error:#}"),
    }
}

/// Reports an error on standard error: as JSON for scripts that asked for it, else as text.
pub fn report(error: &anyhow::Error, as_json: bool) {
    let message = explain(error);
    if message.is_empty() {
        return;
    }
    if as_json {
        let error = json!({ "ok": false, "error": message, "code": code(error) });
        eprintln!("{error}");
    } else {
        let mut line = Line::styled("✗ ", Style::color(Color::Red));
        line.push(message, Style::PLAIN);
        note(&line);
    }
}

/// Prints a line to standard error, where it does not get into what a pipe carries on.
pub fn note(line: &Line) {
    let mut out = String::new();
    line.write(&mut out, Ink::plain(colors() && io::stderr().is_terminal()));
    eprintln!("{out}");
}

pub fn print(line: &Line) {
    let mut out = String::new();
    line.write(&mut out, Ink::plain(colors() && io::stdout().is_terminal()));
    put(&(out + "\n"));
}

pub fn print_json(value: &Value) {
    put(&format!("{value}\n"));
}

/// What a command returns, as scripts get it with `--json`.
pub fn print_data(data: &Value) {
    print_json(&json!({ "ok": true, "data": data }));
}

/// Says that something is done: on standard error, so that pipes stay clean.
pub fn done(text: &str, data: &Value, as_json: bool) {
    if as_json {
        print_data(data);
    } else if io::stderr().is_terminal() {
        let mut line = Line::styled("✓ ", Style::color(Color::Green));
        line.push(text, Style::PLAIN);
        note(&line);
    }
}

/// Prints text as it is. At a terminal it cannot contain anything the terminal would obey.
pub fn print_text(text: &str) {
    if io::stdout().is_terminal() {
        for line in text.split('\n') {
            put(&format!("{}\n", harmless(line)));
        }
    } else {
        put(text);
        if !text.ends_with('\n') {
            put("\n");
        }
    }
}

/// Writes to standard output. The reader having closed it, as `head` does, is no error.
pub fn put(text: &str) {
    put_bytes(text.as_bytes());
}

pub fn put_bytes(bytes: &[u8]) {
    let mut out = io::stdout().lock();
    if let Err(error) = out.write_all(bytes).and_then(|()| out.flush()) {
        if error.kind() == io::ErrorKind::BrokenPipe {
            std::process::exit(0);
        }
    }
}

/// What was piped in, without the line break most commands end with; `None` at a terminal.
pub fn piped_input() -> io::Result<Option<String>> {
    let mut input = io::stdin();
    if input.is_terminal() {
        return Ok(None);
    }
    if !has_input(Duration::from_secs(3)) {
        note(&Line::styled(app::WAITING_FOR_INPUT.get(), Style::DIM));
    }
    let mut bytes = Vec::new();
    input.read_to_end(&mut bytes)?;
    let mut text = String::from_utf8_lossy(&bytes).into_owned();
    if text.ends_with('\n') {
        text.pop();
    }
    if text.ends_with('\r') {
        text.pop();
    }
    Ok(Some(text))
}

/// Whether there is something to read at standard input, or its end, within this time.
fn has_input(time: Duration) -> bool {
    let mut input = libc::pollfd {
        fd: libc::STDIN_FILENO,
        events: libc::POLLIN,
        revents: 0,
    };
    // SAFETY: one valid entry, which poll only writes to before it returns.
    unsafe { libc::poll(&mut input, 1, time.as_millis() as libc::c_int) != 0 }
}

/// The text given as an argument, or what was piped in.
pub fn text_or_input(text: Option<String>) -> anyhow::Result<String> {
    match text {
        Some(text) => Ok(text),
        None => piped_input()?.ok_or_else(|| usage(&app::NEEDS_TEXT)),
    }
}

/// Asks a yes-or-no question at the terminal, also when standard input is a pipe. Where nobody can
/// see the question the answer is no.
pub fn confirm(question: &str) -> bool {
    if !io::stderr().is_terminal() {
        return false;
    }
    let Ok(terminal) = std::fs::File::open("/dev/tty") else {
        return false;
    };
    eprint!("{question} [y/N] ");
    let mut answer = String::new();
    io::BufReader::new(terminal).read_line(&mut answer).is_ok()
        && matches!(
            answer.trim().to_lowercase().as_str(),
            "y" | "yes" | "j" | "o"
        )
}

/// Seconds since a moment, as people say it.
pub fn ago(timestamp: i64) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |it| it.as_secs() as i64);
    let seconds = (now - timestamp).max(0);
    match seconds {
        0..60 => app::JUST_NOW.to_string(),
        60..3600 => app::MINUTES_AGO.fill(&[&(seconds / 60)]),
        3600..86_400 => app::HOURS_AGO.fill(&[&(seconds / 3600)]),
        86_400..2_592_000 => app::DAYS_AGO.fill(&[&(seconds / 86_400)]),
        _ => date(timestamp),
    }
}

/// A moment as a date and time in the Mac's time zone.
pub fn date_and_time(timestamp: i64) -> String {
    formatted(timestamp, c"%Y-%m-%d %H:%M:%S")
}

pub fn date(timestamp: i64) -> String {
    formatted(timestamp, c"%Y-%m-%d")
}

/// The time of day, with the weekday when it is not today.
pub fn soon(timestamp: i64) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |it| it.as_secs() as i64);
    if date(now) == date(timestamp) {
        formatted(timestamp, c"%H:%M")
    } else {
        formatted(timestamp, c"%m-%d %H:%M")
    }
}

fn formatted(timestamp: i64, format: &std::ffi::CStr) -> String {
    let mut buffer = [0u8; 64];
    // SAFETY: `time` is filled in before it is read, and `buffer` is as large as it says.
    let length = unsafe {
        let seconds = timestamp as libc::time_t;
        let mut time: libc::tm = std::mem::zeroed();
        if libc::localtime_r(&raw const seconds, &raw mut time).is_null() {
            return timestamp.to_string();
        }
        libc::strftime(
            buffer.as_mut_ptr().cast(),
            buffer.len(),
            format.as_ptr(),
            &raw const time,
        )
    };
    String::from_utf8_lossy(&buffer[..length]).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scripts_can_tell_why_it_failed() {
        let refused = |code: &str| {
            anyhow::Error::new(DeckError::Refused {
                code: code.into(),
                message: String::new(),
            })
        };
        assert_eq!(
            exit_of(&anyhow::Error::new(DeckError::NotRunning)),
            Exit::NoDeck
        );
        assert_eq!(exit_of(&refused("CLI_DISABLED")), Exit::NoDeck);
        assert_eq!(exit_of(&refused("NO_ACCOUNT")), Exit::NoAccount);
        assert_eq!(exit_of(&refused("NOT_FOUND")), Exit::Failed);
        assert_eq!(exit_of(&Ending::quiet(Exit::Denied)), Exit::Denied);
        assert_eq!(exit_of(&anyhow::anyhow!("other")), Exit::Failed);
    }
}
