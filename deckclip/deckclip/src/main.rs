mod cli;
mod commands;
mod completion_sound;
mod deck;
mod markdown;
mod output;
mod term;
mod text;
mod ui;

use std::io::IsTerminal;
use std::process::ExitCode;

use anyhow::Result;
use clap::error::ErrorKind;
use clap::{CommandFactory, FromArgMatches};
use deckclip_protocol::cmd;
use serde_json::json;
use tracing_subscriber::EnvFilter;

use cli::{ChatArgs, Cli, Command, PanelAction};
use commands::{accounts, ask, chat, chats, clips, mcp, transform, version};
use output::{Ending, Exit};
use text::{app, help};

fn main() -> ExitCode {
    if let Some(as_json) = fast_version_args() {
        version::run(as_json);
        return ExitCode::SUCCESS;
    }

    tracing_subscriber::fmt()
        .with_env_filter(EnvFilter::try_from_env("DECKCLIP_LOG").unwrap_or_else(|_| "warn".into()))
        .with_writer(std::io::stderr)
        .init();

    let cli = match parse() {
        Ok(cli) => cli,
        Err(error) if error.kind() == ErrorKind::DisplayVersion => {
            version::run(std::env::args().any(|argument| argument == "--json"));
            return ExitCode::SUCCESS;
        }
        Err(error) => {
            let _ = error.print();
            return ExitCode::from(if error.use_stderr() {
                Exit::Usage as u8
            } else {
                0
            });
        }
    };
    let as_json = cli.json;
    match cli.command {
        Some(Command::Version) => {
            version::run(as_json);
            return ExitCode::SUCCESS;
        }
        Some(Command::Completion { shell }) => {
            output::put_bytes(&completion(shell));
            return ExitCode::SUCCESS;
        }
        Some(Command::Help { command }) => {
            return match explain(&command) {
                Ok(()) => ExitCode::SUCCESS,
                Err(error) => {
                    output::report(&error, as_json);
                    ExitCode::from(output::exit_of(&error) as u8)
                }
            };
        }
        _ => {}
    }

    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build();
    let result = match runtime {
        Ok(runtime) => {
            let result = runtime.block_on(run(cli));
            // A question nobody answers any more does not keep deckclip from ending.
            runtime.shutdown_background();
            result
        }
        Err(error) => Err(error.into()),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            output::report(&error, as_json);
            ExitCode::from(output::exit_of(&error) as u8)
        }
    }
}

/// Handles `deckclip -V/--version/version` (with optional `--json`) without building clap or Tokio.
fn fast_version_args() -> Option<bool> {
    let mut args = std::env::args_os();
    let _ = args.next()?;
    let first = args.next()?;
    let second = args.next();
    if args.next().is_some() {
        return None;
    }
    let is_version =
        |word: &std::ffi::OsStr| word == "-V" || word == "--version" || word == "version";
    match second {
        None if is_version(&first) => Some(false),
        Some(second) if first == "--json" && is_version(&second) => Some(true),
        Some(second) if is_version(&first) && second == "--json" => Some(true),
        _ => None,
    }
}

fn parse() -> Result<Cli, clap::Error> {
    let mut words: Vec<_> = std::env::args_os().collect();
    // Behind an option clap sees a prompt, not a command, which `deckclip --json list` has all the same.
    let begins_with_json = words.get(1).is_some_and(|word| word == "--json");
    if begins_with_json {
        words.remove(1);
    }
    let matches = match Cli::command().try_get_matches_from(&words) {
        Ok(matches) => matches,
        Err(error) if error.kind() == ErrorKind::DisplayVersion => return Err(error),
        Err(_) => localized(Cli::command()).try_get_matches_from(words)?,
    };
    let mut cli = Cli::from_arg_matches(&matches)?;
    cli.json |= begins_with_json;
    Ok(cli)
}

/// The words clap adds to a command's help, in the language of the rest.
fn localized(command: clap::Command) -> clap::Command {
    let bold = anstyle::Style::new().bold();
    let usage = format!("{bold}{}:{bold:#}", help::USAGE);
    let template = format!("{{about}}\n\n{usage}\n  {{usage}}\n\n{{all-args}}{{after-help}}");
    let names = command
        .get_subcommands()
        .map(|it| it.get_name().to_string());
    let names: Vec<String> = names.collect();
    let flag = |name: &'static str, short: char, action, text: &'static text::Text| {
        clap::Arg::new(name)
            .short(short)
            .long(name)
            .action(action)
            .help(text.get())
            .help_heading(help::GENERAL.get())
    };
    let is_root = command.get_version().is_some();
    let mut command = command
        .help_template(template)
        .disable_help_flag(true)
        .disable_help_subcommand(true)
        .disable_version_flag(true)
        .subcommand_help_heading(help::COMMANDS.get())
        .mut_args(|argument| match argument.get_help_heading() {
            Some(_) => argument,
            None if argument.is_positional() => argument.help_heading(help::ARGUMENTS.get()),
            None => argument.help_heading(help::OPTIONS.get()),
        })
        .arg(flag("help", 'h', clap::ArgAction::Help, &help::HELP));
    if is_root {
        command = command.arg(flag(
            "version",
            'V',
            clap::ArgAction::Version,
            &help::VERSION,
        ));
    }
    for name in names {
        command = command.mut_subcommand(name, localized);
    }
    command
}

async fn run(cli: Cli) -> Result<()> {
    let deck = deck::connect();
    let as_json = cli.json;
    let Some(command) = cli.command else {
        return talk(&deck, cli.chat, as_json).await;
    };
    match command {
        Command::List(args) => clips::list(&deck, args, as_json).await,
        Command::Search(args) => clips::search(&deck, args, as_json).await,
        Command::Get(args) => clips::get(&deck, args, as_json).await,
        Command::Pick(args) => clips::pick(&deck, args, as_json).await,
        Command::Copy(args) => clips::copy(&deck, args, as_json).await,
        Command::Write(args) => clips::write(&deck, args, as_json).await,
        Command::Read => clips::read(&deck, as_json).await,
        Command::Watch(args) => clips::watch(&deck, args, as_json).await,
        Command::Tag(args) => clips::tag(&deck, args, as_json).await,
        Command::Tags => clips::tags(&deck, as_json).await,
        Command::Delete(args) => clips::delete(&deck, args, as_json).await,
        Command::Paste(args) => clips::paste(&deck, args, as_json).await,
        Command::Transform(args) => transform::run(&deck, args, as_json).await,
        Command::Panel(args) => {
            let PanelAction::Toggle = args.action;
            let data = deck
                .request(cmd::PANEL, json!({ "action": "toggle" }))
                .await?;
            if as_json {
                output::print_data(&data);
            }
            Ok(())
        }
        Command::Chat(args) => talk(&deck, args, as_json).await,
        Command::Chats(args) => chats::run(&deck, args.action, as_json).await,
        Command::Login(args) => accounts::login(&deck, args, as_json).await,
        Command::Logout(args) => accounts::logout(&deck, args, as_json).await,
        Command::Model(args) => accounts::model(&deck, args, as_json).await,
        Command::Usage => accounts::usage(&deck, as_json).await,
        Command::Ai(args) => ask::run_earlier_form(&deck, args.action, as_json).await,
        Command::Mcp(args) => mcp::run(deck, args.action, as_json).await,
        Command::Completion { shell } => {
            output::put_bytes(&completion(shell));
            Ok(())
        }
        Command::Health => {
            let data = deck.request(cmd::HEALTH, json!({})).await?;
            let version = data["version"].as_str().unwrap_or_default();
            if as_json {
                output::print_data(&data);
            } else {
                output::print(&app::CONNECTED.fill(&[&version]).into());
            }
            Ok(())
        }
        Command::Version => {
            version::run(as_json);
            Ok(())
        }
        Command::Help { command } => explain(&command),
    }
}

/// A question with its answer, or a chat.
async fn talk(deck: &deckclip_core::DeckClient, args: ChatArgs, as_json: bool) -> Result<()> {
    let asks_once = args.print || args.background || args.output.is_some();
    let word = args.prompt.as_deref().filter(|it| is_mistyped(it));
    if let (false, Some(word)) = (asks_once, word) {
        return Err(unknown_command(word));
    }
    // `git diff | deckclip "explain this"` can only mean one question.
    if asks_once || as_json || !std::io::stdin().is_terminal() {
        return ask::run(deck, args, as_json).await;
    }
    chat::run(deck, args).await
}

/// Whether a prompt looks like a command that does not exist rather than like a question.
fn is_mistyped(prompt: &str) -> bool {
    prompt.is_ascii() && !prompt.contains(char::is_whitespace) && !prompt.contains(['?', '!', '.'])
}

fn unknown_command(word: &str) -> anyhow::Error {
    let command = Cli::command();
    let names = command.get_subcommands().filter(|it| !it.is_hide_set());
    let near = names
        .map(|it| (distance(word, it.get_name()), it.get_name().to_string()))
        .min()
        .filter(|(distance, _)| *distance <= 2);
    let message = match near {
        Some((_, name)) => app::DID_YOU_MEAN.fill(&[&word, &format!("deckclip {name}")]),
        None => app::UNKNOWN_COMMAND.fill(&[&word]),
    };
    Ending::because(Exit::Usage, message)
}

/// How many letters have to be changed, added or left out to get from one word to the other.
fn distance(from: &str, to: &str) -> usize {
    let to: Vec<char> = to.chars().collect();
    let mut row: Vec<usize> = (0..=to.len()).collect();
    for (index, letter) in from.chars().enumerate() {
        let mut diagonal = row[0];
        row[0] = index + 1;
        for (at, other) in to.iter().enumerate() {
            let changed = diagonal + usize::from(letter != *other);
            diagonal = row[at + 1];
            row[at + 1] = changed.min(row[at] + 1).min(diagonal + 1);
        }
    }
    row[to.len()]
}

fn completion(shell: clap_complete::Shell) -> Vec<u8> {
    let mut script = Vec::new();
    let mut command = localized(Cli::command());
    clap_complete::generate(shell, &mut command, "deckclip", &mut script);
    script
}

/// Shows what `--help` after the command shows.
fn explain(names: &[String]) -> Result<()> {
    let command = localized(Cli::command());
    let mut found = &command;
    for name in names {
        let next = found.find_subcommand(name);
        found = next.ok_or_else(|| unknown_command(name))?;
    }
    let words = ["deckclip"]
        .into_iter()
        .chain(names.iter().map(String::as_str));
    if let Err(help) = command
        .clone()
        .try_get_matches_from(words.chain(["--help"]))
    {
        // Fails when the reader, such as `head`, has seen enough.
        let _ = help.print();
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_command_and_completion_script_is_complete() {
        localized(Cli::command()).debug_assert();
        for shell in clap::ValueEnum::value_variants() {
            let script = String::from_utf8(completion(*shell)).expect("text");
            assert!(script.contains("search"), "{shell}");
        }
    }

    #[test]
    fn mistyped_commands_are_not_sent_to_the_model() {
        assert!(is_mistyped("lits"));
        assert!(!is_mistyped("why?"));
        assert!(!is_mistyped("what is this"));
        assert!(!is_mistyped("你好"));
        assert!(unknown_command("serach").to_string().contains("search"));
        assert_eq!(distance("list", "list"), 0);
        assert_eq!(distance("ls", "list"), 2);
    }
}
