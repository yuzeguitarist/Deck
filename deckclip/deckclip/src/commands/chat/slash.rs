//! What can be done in a chat besides writing: typed after `/`, with a key, or from the list of all.

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use crate::text::{chat, Text};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Action {
    New,
    Resume,
    Rename,
    Export,
    Model,
    Permissions,
    Login,
    Usage,
    Copy,
    Retry,
    Edit,
    Find,
    Details,
    Compact,
    Attach,
    Clipboard,
    Editor,
    Sound,
    Help,
    Quit,
}

pub struct Command {
    pub action: Action,
    pub name: &'static str,
    alias: &'static str,
    /// The letter that does it together with ctrl.
    key: Option<char>,
    /// What may follow the name.
    pub argument: Option<&'static Text>,
    pub about: &'static Text,
    /// The first of a group is named after it.
    pub group: &'static Text,
}

const fn command(
    group: &'static Text,
    action: Action,
    (name, alias): (&'static str, &'static str),
    about: &'static Text,
) -> Command {
    Command {
        action,
        name,
        alias,
        key: None,
        argument: None,
        about,
        group,
    }
}

impl Command {
    const fn key(self, key: char) -> Command {
        Command {
            key: Some(key),
            ..self
        }
    }

    const fn taking(self, argument: &'static Text) -> Command {
        Command {
            argument: Some(argument),
            ..self
        }
    }

    /// Its key as people write it.
    pub fn key_name(&self) -> Option<String> {
        match (self.action, self.key) {
            (Action::Permissions, _) => Some("shift+tab".into()),
            (Action::Help, _) => Some("?".into()),
            (_, Some(key)) => Some(format!("ctrl+{key}")),
            _ => None,
        }
    }
}

pub static COMMANDS: &[Command] = {
    use Action::*;
    const CHAT: &Text = &chat::GROUP_CHAT;
    const MODEL: &Text = &chat::GROUP_MODEL;
    const MESSAGES: &Text = &chat::GROUP_MESSAGES;
    const APP: &Text = &chat::GROUP_APP;
    &[
        command(CHAT, New, ("/new", "/clear"), &chat::SLASH_NEW).key('n'),
        command(CHAT, Resume, ("/resume", "/history"), &chat::SLASH_RESUME).key('t'),
        command(CHAT, Rename, ("/rename", ""), &chat::SLASH_RENAME).taking(&chat::ARGUMENT_TITLE),
        command(CHAT, Export, ("/export", ""), &chat::SLASH_EXPORT).taking(&chat::ARGUMENT_FILE),
        command(MODEL, Model, ("/model", ""), &chat::SLASH_MODEL)
            .key('x')
            .taking(&chat::ARGUMENT_MODEL),
        command(
            MODEL,
            Permissions,
            ("/permissions", "/approvals"),
            &chat::SLASH_PERMISSIONS,
        ),
        command(MODEL, Login, ("/login", "/accounts"), &chat::SLASH_LOGIN),
        command(MODEL, Usage, ("/usage", "/cost"), &chat::SLASH_USAGE),
        command(MESSAGES, Copy, ("/copy", ""), &chat::SLASH_COPY),
        command(
            MESSAGES,
            Retry,
            ("/retry", "/regenerate"),
            &chat::SLASH_RETRY,
        ),
        command(MESSAGES, Edit, ("/edit", "/rewind"), &chat::SLASH_EDIT),
        command(MESSAGES, Find, ("/find", "/search"), &chat::SLASH_FIND).key('f'),
        command(MESSAGES, Details, ("/details", ""), &chat::SLASH_DETAILS).key('o'),
        command(MESSAGES, Compact, ("/compact", ""), &chat::SLASH_COMPACT)
            .taking(&chat::ARGUMENT_FOCUS),
        command(
            MESSAGES,
            Attach,
            ("/attach", "/folder"),
            &chat::SLASH_ATTACH,
        )
        .taking(&chat::ARGUMENT_PATH),
        command(MESSAGES, Clipboard, ("/paste", ""), &chat::SLASH_PASTE).key('v'),
        command(MESSAGES, Editor, ("/editor", ""), &chat::SLASH_EDITOR).key('g'),
        command(APP, Sound, ("/sound", ""), &chat::SLASH_SOUND),
        command(APP, Help, ("/help", "/keys"), &chat::SLASH_HELP),
        command(APP, Quit, ("/quit", "/exit"), &chat::SLASH_QUIT).key('d'),
    ]
};

/// The commands typed letters can still become: those that begin with them, the shortest first, then
/// those that have them in this order, then those that are about them.
pub fn matching(typed: &str) -> Vec<&'static Command> {
    let typed = typed.to_lowercase();
    let word = typed.trim_start_matches('/');
    let has_all = |it: &Command| {
        let mut name = it.name.chars();
        typed.chars().all(|c| name.any(|other| other == c))
    };
    let rank = |it: &Command| {
        if word.is_empty() || typed == it.name || typed == it.alias {
            Some(0)
        } else if it.name.starts_with(&typed) {
            Some(1)
        } else if it.alias.starts_with(&typed) {
            Some(2)
        } else if it.about.get().to_lowercase().contains(word) {
            Some(3)
        } else if has_all(it) {
            Some(4)
        } else {
            None
        }
    };
    let mut found: Vec<_> = COMMANDS
        .iter()
        .filter_map(|it| Some((rank(it)?, it)))
        .collect();
    found.sort_by_key(|(rank, _)| *rank);
    found.into_iter().map(|(_, command)| command).collect()
}

/// Where the name of a command stands in a message that is one.
pub fn name_in(text: &str) -> Option<std::ops::Range<usize>> {
    let name = text.split(char::is_whitespace).next()?;
    let is_command = COMMANDS
        .iter()
        .any(|it| name == it.name || name == it.alias);
    (is_command && !name.is_empty()).then_some(0..name.len())
}

/// The command a message is, with what follows its name. Other text that begins with a slash, such
/// as a path, is a message.
pub fn parse(text: &str) -> Option<(Action, &str)> {
    let text = text.trim();
    let (name, argument) = text.split_once(char::is_whitespace).unwrap_or((text, ""));
    let name = name.to_lowercase();
    let command = COMMANDS
        .iter()
        .find(|it| name == it.name || name == it.alias)?;
    (command.argument.is_some() || argument.is_empty()).then(|| (command.action, argument.trim()))
}

/// What a key does wherever the cursor is.
pub fn with_key(key: KeyEvent) -> Option<Action> {
    let KeyCode::Char(letter) = key.code else {
        return None;
    };
    if key.modifiers != KeyModifiers::CONTROL {
        return None;
    }
    let command = COMMANDS.iter().find(|it| it.key == Some(letter));
    command.map(|command| command.action)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_are_told_from_messages() {
        assert_eq!(parse("/model opus"), Some((Action::Model, "opus")));
        assert_eq!(parse(" /CLEAR "), Some((Action::New, "")));
        for message in ["/usr/bin is full", "/new ideas, please", "model"] {
            assert_eq!(parse(message), None, "{message}");
        }
    }

    #[test]
    fn a_beginning_offers_what_it_can_become() {
        let names = |typed| matching(typed).iter().map(|it| it.name).collect::<Vec<_>>();
        assert_eq!(names("/re")[..3], ["/resume", "/rename", "/retry"]);
        assert_eq!(matching("/").len(), COMMANDS.len());
        assert_eq!(names("/cost"), ["/usage"]);
        assert_eq!(names("/mdl"), ["/model"]);
        assert_eq!(name_in("/model opus"), Some(0..6));
        assert_eq!(name_in("/usr/bin"), None);
    }

    #[test]
    fn no_two_commands_share_a_key_or_a_name() {
        for (index, command) in COMMANDS.iter().enumerate() {
            for other in &COMMANDS[index + 1..] {
                assert!(command.key.is_none() || command.key != other.key);
                assert!(command.name != other.name && command.name != other.alias);
            }
        }
    }
}
