//! One question and its answer, for scripts and for people in a hurry: `deckclip -p`.

use std::io::{self, IsTerminal};

use anyhow::Result;
use deckclip_core::{DeckClient, Message};
use serde_json::{json, Value};

use crate::cli::{AiAction, ChatArgs, Format, Permissions};
use crate::deck::{self, Answer, Approval, Attachment, Turn, TurnEvent, Verdict};
use crate::markdown;
use crate::output::{self, Ending, Exit};
use crate::term::{Color, Line, Screen, Style, Theme};
use crate::text::{app, chat};
use crate::ui::{approval_lines, AnswerView, FRAME};

pub async fn run(deck: &DeckClient, args: ChatArgs, as_json: bool) -> Result<()> {
    let how = Printing {
        format: args.output.unwrap_or(format(as_json)),
        quiet: args.quiet,
    };
    if args.resume.as_deref() == Some("") {
        return Err(output::usage(&chat::RESUME_WHAT));
    }
    let mut turn = options(&args);
    turn.attachments = attachments(deck, &args).await?;
    let input = output::piped_input()?.filter(|input| !input.trim().is_empty());
    turn.text = match (args.prompt, input) {
        (Some(prompt), Some(input)) => {
            turn.attachments.push(piped(input));
            prompt
        }
        (Some(prompt), None) => prompt,
        (None, Some(input)) => input,
        (None, None) if !turn.attachments.is_empty() => String::new(),
        (None, None) => return Err(output::usage(&app::NEEDS_TEXT)),
    };
    if turn.background {
        return start(deck, &turn, how.format).await;
    }
    answer(deck, &turn, how).await
}

fn format(as_json: bool) -> Format {
    if as_json {
        Format::Json
    } else {
        Format::Text
    }
}

/// What the options say about every message of this run.
pub fn options(args: &ChatArgs) -> Turn {
    let named = || args.resume.clone().filter(|chat| !chat.is_empty());
    let tools = |names: &Vec<String>| names.iter().filter(|it| !it.is_empty()).cloned().collect();
    Turn {
        chat: if args.continue_last {
            Some("last".into())
        } else {
            named()
        },
        model: args.model.clone(),
        effort: args.effort.clone(),
        permissions: if args.yes {
            Some(Permissions::Full.name())
        } else {
            args.permissions.map(Permissions::name)
        },
        tools: args.tools.as_ref().map(tools),
        instructions: args.system.clone(),
        background: args.background,
        copy: args.copy,
        save: args.save,
        notify: args.notify,
        ..Turn::default()
    }
}

/// What `--clip` and `--file` name.
pub async fn attachments(deck: &DeckClient, args: &ChatArgs) -> Result<Vec<Attachment>> {
    let mut attachments = Vec::new();
    for id in deck::clip_ids(deck, &args.clips).await? {
        attachments.push(deck::attach_clip(deck, id).await?);
    }
    for path in &args.files {
        attachments.push(deck::attach_file(deck, path).await?);
    }
    Ok(attachments)
}

fn piped(input: String) -> Attachment {
    let lines = input.lines().count();
    Attachment::text(chat::PIPED_INPUT.fill(&[&lines]), input)
}

/// Hands the question to Deck and says how to get at the answer.
async fn start(deck: &DeckClient, turn: &Turn, format: Format) -> Result<()> {
    let args = serde_json::to_value(turn)?;
    let data = deck
        .request(deckclip_protocol::cmd::CHAT_SEND, args)
        .await?;
    if format != Format::Text {
        output::print_data(&data);
        return Ok(());
    }
    let id = short(data["chat"]["id"].as_str().unwrap_or_default());
    output::print(&Line::from(id.as_str()));
    if io::stderr().is_terminal() {
        output::note(&Line::styled(chat::WAIT_FOR_IT.fill(&[&id]), Style::DIM));
    }
    Ok(())
}

/// Enough of a chat's id to tell it from the others.
pub fn short(id: &str) -> String {
    id.chars().take(8).collect::<String>().to_lowercase()
}

#[derive(Clone, Copy)]
struct Printing {
    format: Format,
    quiet: bool,
}

async fn answer(deck: &DeckClient, turn: &Turn, how: Printing) -> Result<()> {
    let mut show = Show::new(how);
    let asked = follow(deck, turn, &mut show).await;
    show.clear();
    let (answer, denied) = asked?;
    match how.format {
        Format::Text => show.print_rest(&answer),
        Format::Json => output::print_data(&described(&answer, &denied)),
        Format::StreamJson => {}
    }
    Ok(())
}

fn described(answer: &Value, denied: &[String]) -> Value {
    let mut data = answer.clone();
    data["denied"] = json!(denied);
    data
}

/// Follows the answer to its end: Deck's result, and the tool calls that were not allowed.
async fn follow(deck: &DeckClient, turn: &Turn, show: &mut Show) -> Result<(Value, Vec<String>)> {
    let mut exchange = deck::send(deck, turn).await?;
    let mut denied = Vec::new();
    let mut clock = tokio::time::interval(FRAME);
    let interrupted = tokio::signal::ctrl_c();
    tokio::pin!(interrupted);
    loop {
        let message = tokio::select! {
            message = exchange.next() => message?,
            _ = clock.tick() => {
                show.draw();
                continue;
            }
            _ = &mut interrupted => return Err(Ending::quiet(Exit::Interrupted)),
        };
        if show.how.format == Format::StreamJson {
            output::print_json(&as_event(&message));
        }
        let result = match &message {
            Message::Result(data) => Some(data.clone()),
            Message::Event { .. } => None,
        };
        match TurnEvent::read(message)? {
            Some(TurnEvent::Approval(approval)) => {
                show.clear();
                let verdict = tokio::select! {
                    verdict = ask(approval.clone(), show.how) => verdict,
                    _ = &mut interrupted => return Err(Ending::quiet(Exit::Interrupted)),
                };
                if verdict == Verdict::Deny {
                    denied.push(approval.call.title.clone());
                }
                deck::approve(deck, &approval.call.call, verdict, None).await?;
            }
            Some(event) => show.take(&event),
            None => {}
        }
        if let Some(result) = result {
            return Ok((result, denied));
        }
    }
}

fn as_event(message: &Message) -> Value {
    match message {
        Message::Event { name, data } => json!({ "event": name, "data": data }),
        Message::Result(data) => json!({ "event": "result", "data": data }),
    }
}

/// Asks the person, if there is one. Nobody there means no.
async fn ask(approval: Approval, how: Printing) -> Verdict {
    if how.format == Format::Text && io::stderr().is_terminal() {
        for line in approval_lines(&approval, columns()) {
            output::note(&line);
        }
        let question = || output::confirm(chat::ALLOW_QUESTION.get());
        if tokio::task::spawn_blocking(question).await.unwrap_or(false) {
            return Verdict::Allow;
        }
    }
    if !how.quiet {
        let mut line = Line::styled("⊘ ", Style::color(Color::Yellow));
        line.push(
            chat::NOT_ALLOWED.fill(&[&approval.call.title]),
            Style::PLAIN,
        );
        output::note(&line);
    }
    Verdict::Deny
}

fn columns() -> usize {
    crossterm::terminal::size().map_or(80, |(columns, _)| columns.max(20).into())
}

/// Shows the answer as it is written at a terminal. When standard output leads elsewhere, only what
/// is going on is shown, at standard error.
struct Show {
    how: Printing,
    view: AnswerView,
    screen: Option<Screen<std::fs::File>>,
    has_text: bool,
}

impl Show {
    fn new(how: Printing) -> Self {
        let has_text = how.format == Format::Text && io::stdout().is_terminal();
        let screen = if has_text {
            Screen::at(io::stdout())
        } else if how.quiet || how.format != Format::Text {
            None
        } else {
            Screen::at(io::stderr())
        };
        Self {
            how,
            view: AnswerView::new(),
            has_text: has_text && screen.is_some(),
            screen,
        }
    }

    fn take(&mut self, event: &TurnEvent) {
        let is_text = matches!(event, TurnEvent::Text(_));
        if is_text && !self.has_text || !is_text && self.how.quiet {
            return;
        }
        let Some(screen) = &mut self.screen else {
            return;
        };
        let lines = self.view.take(event, screen.columns());
        let live = self.view.live(screen.columns());
        let _ = screen.draw(lines, live, None);
    }

    fn draw(&mut self) {
        if let Some(screen) = &mut self.screen {
            let live = self.view.live(screen.columns());
            let _ = screen.draw(Vec::new(), live, None);
        }
    }

    /// Removes what was only there for the moment.
    fn clear(&mut self) {
        if let Some(screen) = &mut self.screen {
            let _ = screen.clear();
        }
    }

    /// What is left to print once the answer is complete.
    fn print_rest(mut self, answer: &Value) {
        match &mut self.screen {
            Some(screen) if self.has_text => {
                let lines = self.view.finish(screen.columns());
                let _ = screen.draw(lines, Vec::new(), None);
            }
            _ => print_answer(answer["text"].as_str().unwrap_or_default()),
        }
    }
}

/// An answer that is complete: formatted for people, as the model wrote it for programs.
pub fn print_answer(text: &str) {
    if io::stdout().is_terminal() {
        for line in markdown::render(text, columns().min(100), Theme::default()) {
            output::print(&line);
        }
    } else {
        output::print_text(text);
    }
}

// ─── Commands from before `deckclip -p` ───

pub async fn run_earlier_form(deck: &DeckClient, action: AiAction, as_json: bool) -> Result<()> {
    let how = Printing {
        format: format(as_json),
        quiet: false,
    };
    let turn = match action {
        AiAction::Run {
            prompt,
            text,
            save,
            tag_id,
        } => Turn {
            text: prompt,
            attachments: text
                .map_or_else(output::piped_input, |text| Ok(Some(text)))?
                .map(piped)
                .into_iter()
                .collect(),
            save: save || tag_id.is_some(),
            tag: tag_id,
            ..Turn::default()
        },
        AiAction::Search { query, mode, limit } => {
            let mode = mode.as_deref().unwrap_or("auto");
            searching(&query, mode, limit)
        }
        AiAction::Transform {
            prompt,
            text,
            plugin,
        } => {
            let text = output::text_or_input(text)?;
            if let Some(plugin) = plugin {
                return super::transform::with_plugin(deck, &plugin, &text, as_json).await;
            }
            transforming(prompt, text)
        }
    };
    answer(deck, &turn, how).await
}

/// Lets the model search the history and say what it found.
pub fn searching(query: &str, mode: &str, limit: u32) -> Turn {
    Turn {
        text: format!(
            "Search my clipboard history with search_clipboard (query: {query:?}, mode: {mode}, \
             limit: {limit}). Say in short what you found, then list the item ids that matter."
        ),
        tools: Some(vec!["search_clipboard".into(), "read_clipboard".into()]),
        ..Turn::default()
    }
}

/// Lets the model rewrite a text and return nothing else.
pub fn transforming(prompt: String, text: String) -> Turn {
    Turn {
        text: prompt,
        attachments: vec![piped(text)],
        instructions: Some("Return only the resulting text, without any introduction.".into()),
        tools: Some(Vec::new()),
        ..Turn::default()
    }
}

/// The answer to a question nobody watches being answered.
pub async fn answer_quietly(deck: &DeckClient, turn: &Turn) -> Result<Answer> {
    let mut exchange = deck::send(deck, turn).await?;
    loop {
        match TurnEvent::read(exchange.next().await?)? {
            Some(TurnEvent::Done(answer)) => return Ok(answer),
            Some(TurnEvent::Approval(approval)) => {
                deck::approve(deck, &approval.call.call, Verdict::Deny, None).await?;
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cli::Cli;
    use clap::Parser;

    fn turn(arguments: &[&str]) -> Turn {
        let arguments = [&["deckclip"], arguments].concat();
        options(&Cli::parse_from(arguments).chat)
    }

    #[test]
    fn options_go_into_every_message() {
        let asked = turn(&["-c", "-y", "-m", "opus", "--tools", "", "-p", "hi"]);
        assert_eq!(asked.chat.as_deref(), Some("last"));
        assert_eq!(asked.permissions, Some("full"));
        assert_eq!(asked.tools, Some(Vec::new()));
        let asked = turn(&[
            "-r",
            "8f2c",
            "--tools",
            "search_clipboard,web_search",
            "-p",
            "hi",
        ]);
        assert_eq!(asked.chat.as_deref(), Some("8f2c"));
        assert_eq!(asked.tools.map(|tools| tools.len()), Some(2));
        assert_eq!(turn(&["-r"]).chat, None);
    }
}
