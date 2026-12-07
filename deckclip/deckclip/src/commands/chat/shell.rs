//! The shell around the chat: commands run with `!`, the person's editor, files.

use std::fs;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use anyhow::{Context, Result};

use crate::deck::Attachment;
use crate::term::{Line, Style};
use crate::text::chat;

/// What a command printed, and how it ended.
pub struct Output {
    text: String,
    code: Option<i32>,
}

/// More than this does not help a model and takes the room of everything else.
const MAX_OUTPUT: usize = 100_000;
const SHOWN_LINES: usize = 10;

/// Runs a command in the person's shell. Dropping this ends the command.
pub async fn run(command: &str) -> Result<Output> {
    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/sh".into());
    let output = tokio::process::Command::new(shell)
        .args(["-c", command])
        .stdin(Stdio::null())
        .kill_on_drop(true)
        .output()
        .await?;
    let mut text = String::from_utf8_lossy(&output.stdout).into_owned();
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    text.push_str(&String::from_utf8_lossy(&output.stderr));
    Ok(Output {
        text: without_escapes(&text),
        code: output.status.code(),
    })
}

/// The text without the colours some programs print even into a pipe.
fn without_escapes(text: &str) -> String {
    let mut clean = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find('\x1b') {
        clean.push_str(&rest[..at]);
        rest = &rest[at + 1..];
        if let Some(sequence) = rest.strip_prefix('[') {
            let end = sequence.find(|c: char| ('@'..='~').contains(&c));
            rest = end.map_or("", |end| &sequence[end + 1..]);
        }
    }
    clean + rest
}

impl Output {
    /// How it begins, for the person who ran it.
    pub fn lines(&self, width: usize) -> Vec<Line> {
        let all = self.text.lines().count();
        let shown = self.text.lines().take(SHOWN_LINES);
        let mut lines: Vec<Line> = shown
            .map(|line| Line::styled(format!("  {line}"), Style::DIM).truncated(width))
            .collect();
        if all > SHOWN_LINES {
            let text = chat::MORE_LINES.fill(&[&(all - SHOWN_LINES)]);
            lines.push(Line::styled(format!("  {text}"), Style::DIM));
        }
        if let Some(code) = self.code.filter(|code| *code != 0) {
            let text = chat::EXITED.fill(&[&code]);
            lines.push(Line::styled(format!("  {text}"), Style::DIM));
        }
        lines
    }

    pub fn attachment(self, command: &str) -> Attachment {
        let mut text = self.text;
        if text.len() > MAX_OUTPUT {
            let mut start = text.len() - MAX_OUTPUT;
            while !text.is_char_boundary(start) {
                start += 1;
            }
            text = format!("[…]\n{}", &text[start..]);
        }
        let code = self
            .code
            .map_or(String::new(), |code| format!("\n[exit {code}]"));
        Attachment::text(format!("! {command}"), format!("$ {command}\n{text}{code}"))
    }
}

/// Opens the text in `$VISUAL` or `$EDITOR` and returns what it became.
pub fn edit(text: &str) -> Result<String> {
    let named = |name: &str| std::env::var(name).ok().filter(|it| !it.trim().is_empty());
    let editor = named("VISUAL").or_else(|| named("EDITOR"));
    let editor = editor.unwrap_or_else(|| "vi".into());
    let path = std::env::temp_dir().join(format!("deckclip-{}.md", std::process::id()));
    let _ = fs::remove_file(&path);
    let mut options = fs::OpenOptions::new();
    let mut file = options
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)?;
    file.write_all(text.as_bytes())?;
    drop(file);
    // Through the shell, because the variable may hold options too.
    let script = format!("{editor} \"$1\"");
    let status = Command::new("/bin/sh")
        .args(["-c", &script, "sh"])
        .arg(&path)
        .status();
    let edited = fs::read_to_string(&path);
    let _ = fs::remove_file(&path);
    let status = status.with_context(|| editor.clone())?;
    anyhow::ensure!(status.success(), "{editor}: {status}");
    Ok(edited?)
}

/// The files a paste names, as terminals write it when files are dropped on them. Empty when it is
/// ordinary text.
pub fn dropped_files(text: &str) -> Vec<PathBuf> {
    let text = text.trim();
    if text.contains('\n') || !text.starts_with(['/', '~', '\'', '"']) {
        return Vec::new();
    }
    let paths: Vec<PathBuf> = words(text).iter().map(|word| expanded(word)).collect();
    if paths.iter().all(|path| path.is_file()) {
        paths
    } else {
        Vec::new()
    }
}

/// Splits at spaces that are neither quoted nor escaped.
fn words(text: &str) -> Vec<String> {
    let mut words = vec![String::new()];
    let mut quote = None;
    let mut characters = text.chars();
    while let Some(c) = characters.next() {
        let word = words.len() - 1;
        match c {
            '\\' if quote != Some('\'') => words[word].extend(characters.next()),
            '\'' | '"' if quote.is_none() => quote = Some(c),
            _ if quote == Some(c) => quote = None,
            ' ' if quote.is_none() => words.push(String::new()),
            _ => words[word].push(c),
        }
    }
    words.retain(|word| !word.is_empty());
    words
}

fn expanded(path: &str) -> PathBuf {
    match (path.strip_prefix("~/"), std::env::var_os("HOME")) {
        (Some(rest), Some(home)) => Path::new(&home).join(rest),
        _ => PathBuf::from(path),
    }
}

/// Where to save a chat: the file that was named, or one after its title that does not exist yet.
pub fn new_file(name: &str, title: &str) -> PathBuf {
    if !name.is_empty() {
        return expanded(name);
    }
    let allowed = |c: char| {
        if c == '/' || c == ':' || c.is_control() {
            '-'
        } else {
            c
        }
    };
    let title: String = title.chars().map(allowed).take(60).collect();
    let title = title.trim().trim_start_matches('.');
    let title = if title.is_empty() { "chat" } else { title };
    let mut path = PathBuf::from(format!("{title}.md"));
    let mut number = 2;
    while path.exists() {
        path = PathBuf::from(format!("{title} {number}.md"));
        number += 1;
    }
    path
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dropped_files_are_told_from_text() {
        let folder = std::env::temp_dir().join("deckclip drop test");
        fs::create_dir_all(&folder).unwrap();
        let (one, two) = (folder.join("a b.txt"), folder.join("c.txt"));
        fs::write(&one, "").unwrap();
        fs::write(&two, "").unwrap();
        let escaped = one.to_str().unwrap().replace(' ', "\\ ");
        let dropped = format!("{escaped} '{}' ", two.display());
        assert_eq!(dropped_files(&dropped), [one, two]);
        for text in ["/usr/bin or so", "plain", "/nowhere/at.all", ""] {
            assert!(dropped_files(text).is_empty(), "{text}");
        }
        fs::remove_dir_all(folder).unwrap();
    }

    #[tokio::test]
    async fn output_is_kept_for_the_next_message() {
        let output = run("printf '\\033[31mred\\033[0m\\n'; exit 3")
            .await
            .unwrap();
        assert_eq!(output.text, "red\n");
        assert_eq!(output.lines(40).len(), 2);
        let attachment = output.attachment("do it");
        assert!(attachment.full_content.contains("red"));
        assert!(attachment.full_content.ends_with("[exit 3]"));
    }

    #[test]
    fn chats_are_saved_under_names_files_can_have() {
        assert_eq!(new_file("", "a/b: c"), PathBuf::from("a-b- c.md"));
        assert_eq!(new_file("", ""), PathBuf::from("chat.md"));
        assert_eq!(new_file("notes.md", "x"), PathBuf::from("notes.md"));
    }
}
