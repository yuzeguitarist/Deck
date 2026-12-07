//! What can be typed after `/` in a chat.

use crate::text::{chat, Text};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Slash {
    New,
    Resume,
    Model,
    Permissions,
    Compact,
    Copy,
    Export,
    Rename,
    Usage,
    Login,
    Sound,
    Help,
    Quit,
}

pub struct Command {
    pub slash: Slash,
    pub name: &'static str,
    alias: &'static str,
    /// What may follow the name.
    pub argument: Option<&'static Text>,
    pub about: &'static Text,
}

const fn command(
    slash: Slash,
    name: &'static str,
    alias: &'static str,
    about: &'static Text,
) -> Command {
    Command {
        slash,
        name,
        alias,
        argument: None,
        about,
    }
}

const fn taking(argument: &'static Text, command: Command) -> Command {
    Command {
        argument: Some(argument),
        ..command
    }
}

pub static COMMANDS: &[Command] = &[
    command(Slash::New, "/new", "/clear", &chat::SLASH_NEW),
    command(Slash::Resume, "/resume", "/history", &chat::SLASH_RESUME),
    taking(
        &chat::ARGUMENT_MODEL,
        command(Slash::Model, "/model", "", &chat::SLASH_MODEL),
    ),
    command(
        Slash::Permissions,
        "/permissions",
        "/approvals",
        &chat::SLASH_PERMISSIONS,
    ),
    taking(
        &chat::ARGUMENT_FOCUS,
        command(Slash::Compact, "/compact", "", &chat::SLASH_COMPACT),
    ),
    command(Slash::Copy, "/copy", "", &chat::SLASH_COPY),
    taking(
        &chat::ARGUMENT_FILE,
        command(Slash::Export, "/export", "", &chat::SLASH_EXPORT),
    ),
    taking(
        &chat::ARGUMENT_TITLE,
        command(Slash::Rename, "/rename", "", &chat::SLASH_RENAME),
    ),
    command(Slash::Usage, "/usage", "/cost", &chat::SLASH_USAGE),
    command(Slash::Login, "/login", "/accounts", &chat::SLASH_LOGIN),
    command(Slash::Sound, "/sound", "", &chat::SLASH_SOUND),
    command(Slash::Help, "/help", "/keys", &chat::SLASH_HELP),
    command(Slash::Quit, "/quit", "/exit", &chat::SLASH_QUIT),
];

/// The commands a beginning like `/mo` can still become.
pub fn matching(typed: &str) -> Vec<&'static Command> {
    let typed = typed.to_lowercase();
    let is_match = |it: &&Command| it.name.starts_with(&typed) || it.alias.starts_with(&typed);
    COMMANDS.iter().filter(is_match).collect()
}

/// The command a message is, with what follows its name. Other text that begins with a slash, such
/// as a path, is a message.
pub fn parse(text: &str) -> Option<(Slash, &str)> {
    let text = text.trim();
    let (name, argument) = text.split_once(char::is_whitespace).unwrap_or((text, ""));
    let name = name.to_lowercase();
    let command = COMMANDS
        .iter()
        .find(|it| name == it.name || name == it.alias)?;
    (command.argument.is_some() || argument.is_empty()).then(|| (command.slash, argument.trim()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_are_told_from_messages() {
        assert_eq!(parse("/model opus"), Some((Slash::Model, "opus")));
        assert_eq!(parse(" /CLEAR "), Some((Slash::New, "")));
        for message in ["/usr/bin is full", "/new ideas, please", "model"] {
            assert_eq!(parse(message), None, "{message}");
        }
    }

    #[test]
    fn a_beginning_offers_what_it_can_become() {
        let names: Vec<&str> = matching("/re").iter().map(|it| it.name).collect();
        assert_eq!(names, ["/resume", "/rename"]);
        assert_eq!(matching("/").len(), COMMANDS.len());
        assert_eq!(matching("/cost")[0].name, "/usage");
    }
}
