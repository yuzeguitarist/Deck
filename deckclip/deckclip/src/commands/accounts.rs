//! AI accounts and the model. Deck keeps them, so what is changed here shows in its settings at once
//! and the other way round.

use std::io::IsTerminal;
use std::process::Command;
use std::time::Duration;

use anyhow::Result;
use crossterm::event::{KeyCode, KeyEvent};
use deckclip_core::{DeckClient, DeckError, Message};
use deckclip_protocol::cmd;
use serde::Deserialize;
use serde_json::{json, Value};

use crate::cli::{LoginArgs, LogoutArgs, ModelArgs};
use crate::deck::{self, ask, Account, ModelInfo, State};
use crate::output::{self, soon, Ending, Exit};
use crate::term::{width, Color, Line, Session, Style};
use crate::text::{accounts, app, chat};
use crate::ui::{agree, wait, Choice, Field, Form, Menu};

pub async fn state(deck: &DeckClient) -> Result<State, DeckError> {
    ask(deck, cmd::AI_STATE, json!({})).await
}

// ─── Accounts ───

pub async fn login(deck: &DeckClient, args: LoginArgs, as_json: bool) -> Result<()> {
    let Some(name) = &args.account else {
        if args.status || as_json || !Session::is_possible() {
            return status(deck, as_json).await;
        }
        let mut session = Session::start()?;
        manage(&mut session, deck).await?;
        return Ok(());
    };
    let state = state(deck).await?;
    let account = find(&state, name)?;

    let has_details = args.key_stdin || args.base_url.is_some() || args.client.is_some();
    if account.kind != "plan" && (has_details || !Session::is_possible()) {
        let key = if args.key_stdin {
            output::piped_input()?.ok_or_else(|| output::usage(&app::NEEDS_TEXT))?
        } else {
            String::new()
        };
        let details = json!({
            "provider": account.id, "key": key, "base_url": args.base_url, "client": args.client,
        });
        let data = deck.request(cmd::AI_SAVE_KEY, details).await?;
        if let Some(problem) = data["problem"].as_str() {
            output::note(&warning(&accounts::SAVED_BUT.fill(&[&problem])));
        }
        output::done(&accounts::CONNECTED.fill(&[&account.name]), &data, as_json);
        return Ok(());
    }
    if !Session::is_possible() {
        let data = sign_in_unattended(deck, account).await?;
        output::done(&accounts::CONNECTED.fill(&[&account.name]), &data, as_json);
        return Ok(());
    }
    let mut session = Session::start()?;
    let connected = connect(&mut session, deck, account).await?;
    drop(session);
    if !connected {
        return Err(Ending::quiet(Exit::Interrupted));
    }
    Ok(())
}

/// Connects a plan whose tool is signed in already. Signing in takes a person at a terminal.
async fn sign_in_unattended(deck: &DeckClient, account: &Account) -> Result<Value> {
    let args = json!({ "provider": account.id, "no_browser": true });
    let data = deck.request_patiently(cmd::AI_SIGN_IN, args).await?;
    if data["status"] == "ready" {
        return Ok(data);
    }
    Err(output::usage(&app::NEEDS_TERMINAL))
}

/// The account with this id or name.
fn find<'a>(state: &'a State, name: &str) -> Result<&'a Account> {
    let name = name.to_lowercase();
    let id = match name.as_str() {
        "openai" => "openai_api",
        "compatible" => "openai_compatible",
        "local" | "lmstudio" => "ollama",
        "google" | "antigravity" => "gemini",
        other => other,
    };
    let is = |it: &&Account| it.id.to_lowercase() == id || it.name.to_lowercase() == name;
    state.accounts.iter().find(is).ok_or_else(|| {
        let known: Vec<&str> = state.accounts.iter().map(|it| it.id.as_str()).collect();
        let text = accounts::NO_SUCH_ACCOUNT.fill(&[&name, &known.join(", ")]);
        Ending::because(Exit::Usage, text)
    })
}

pub async fn logout(deck: &DeckClient, args: LogoutArgs, as_json: bool) -> Result<()> {
    let state = state(deck).await?;
    let account = find(&state, &args.account)?;
    let args = json!({ "provider": account.id });
    let data = deck.request(cmd::AI_REMOVE, args).await?;
    output::done(&accounts::REMOVED.fill(&[&account.name]), &data, as_json);
    Ok(())
}

async fn status(deck: &DeckClient, as_json: bool) -> Result<()> {
    if as_json {
        output::print_data(&deck.request(cmd::AI_STATE, json!({})).await?);
        return Ok(());
    }
    let state = state(deck).await?;
    let names = state.accounts.iter().map(|account| width(&account.name));
    let room = names.max().unwrap_or(0);
    for account in &state.accounts {
        let mut line = match (account.connected, account.status.as_str()) {
            (false, _) => Line::from("  "),
            (_, "ready" | "checking") => Line::styled("✓ ", Style::color(Color::Green)),
            _ => Line::styled("! ", Style::color(Color::Yellow)),
        };
        let style = if account.connected {
            Style::PLAIN
        } else {
            Style::DIM
        };
        line.push(account.name.as_str(), style);
        line.push(" ".repeat(room - width(&account.name) + 2), Style::PLAIN);
        line.push(about(account), Style::DIM);
        output::print(&line.without_trailing_space());
    }
    Ok(())
}

/// Whose account it is, or what is wrong with it.
fn about(account: &Account) -> String {
    if !account.connected {
        return kind(account).to_string();
    }
    let problem = match account.status.as_str() {
        "signed_out" => accounts::SIGNED_OUT.get(),
        "missing_tool" => accounts::TOOL_MISSING.get(),
        "unreachable" => accounts::UNREACHABLE.get(),
        "failed" => account.problem.as_deref().unwrap_or_default(),
        _ => "",
    };
    if !problem.is_empty() {
        return problem.to_string();
    }
    // What a server is called is its account's name already.
    let detail = account.detail.as_deref().unwrap_or_default();
    let detail = detail.strip_prefix(&account.name).unwrap_or(detail);
    let facts = [
        account.plan.as_deref(),
        account.email.as_deref(),
        Some(detail),
    ];
    let facts = facts.into_iter().flatten();
    let facts: Vec<&str> = facts.map(|it| it.trim_start_matches([' ', '·'])).collect();
    facts.join(" · ").trim_end_matches([' ', '·']).to_string()
}

fn kind(account: &Account) -> &'static str {
    match account.kind.as_str() {
        "plan" => accounts::PLAN.get(),
        "key" => accounts::API_KEY.get(),
        _ => accounts::ON_THIS_MAC.get(),
    }
}

/// Shows the accounts until the person has connected one or is done. Returns the name of that one.
pub async fn manage(session: &mut Session, deck: &DeckClient) -> Result<Option<String>> {
    loop {
        let state = state(deck).await?;
        let choices = state.accounts.iter().enumerate().map(|(index, account)| {
            let group = if account.connected {
                &accounts::CONNECTED_ONES
            } else {
                &accounts::OTHERS
            };
            Choice::new(index, account.name.as_str(), about(account)).in_group(group.get())
        });
        let mut choices: Vec<_> = choices.collect();
        choices.sort_by_key(|choice| !state.accounts[choice.value].connected);
        let mut menu = Menu::new(accounts::TITLE.get(), &accounts::LIST_KEYS, choices);
        let chosen = menu.choose(session, |_, _| ()).await?.copied();
        let Some(account) = chosen.map(|index| &state.accounts[index]) else {
            return Ok(None);
        };
        if account.connected && !change(session, deck, account).await? {
            continue;
        }
        if connect(session, deck, account).await? {
            return Ok(Some(account.name.clone()));
        }
    }
}

/// What can be done with a connected account; true to connect it again.
async fn change(session: &mut Session, deck: &DeckClient, account: &Account) -> Result<bool> {
    let again = if account.kind == "plan" {
        &accounts::SIGN_IN_AGAIN
    } else {
        &accounts::CHANGE_KEY
    };
    let choices = vec![
        Choice::new(true, again.get(), ""),
        Choice::new(false, accounts::REMOVE.get(), ""),
    ];
    let mut menu = Menu::new(account.name.as_str(), &accounts::LIST_KEYS, choices);
    match menu.choose(session, |_, _| ()).await? {
        Some(true) => Ok(true),
        Some(false) => {
            let args = json!({ "provider": account.id });
            deck.request(cmd::AI_REMOVE, args).await?;
            let line = done_line(&accounts::REMOVED.fill(&[&account.name]));
            session.print(vec![line])?;
            Ok(false)
        }
        None => Ok(false),
    }
}

/// Connects an account with whatever it needs; false when the person gave up.
pub async fn connect(session: &mut Session, deck: &DeckClient, account: &Account) -> Result<bool> {
    let connected = match account.kind.as_str() {
        "plan" => sign_in(session, deck, account).await?,
        "key" => enter_key(session, deck, account).await?,
        _ => choose_server(session, deck, account).await?,
    };
    if connected {
        let line = done_line(&accounts::CONNECTED.fill(&[&account.name]));
        session.print(vec![line])?;
    }
    Ok(connected)
}

fn done_line(text: &str) -> Line {
    let mut line = Line::styled("✓ ", Style::color(Color::Green));
    line.push(text, Style::PLAIN);
    line
}

fn warning(text: &str) -> Line {
    let mut line = Line::styled("! ", Style::color(Color::Yellow));
    line.push(text, Style::PLAIN);
    line
}

#[derive(Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
enum SignIn {
    Ready,
    /// The plan's tool has to be installed first.
    MissingTool {
        tool: String,
        install: String,
    },
    /// The plan's tool signs in with this command, in a terminal.
    SignedOut {
        tool: String,
        command: Vec<String>,
    },
}

async fn sign_in(session: &mut Session, deck: &DeckClient, account: &Account) -> Result<bool> {
    let title = accounts::CONNECT.fill(&[&account.name]);
    let checking = [Line::from(accounts::CHECKING.fill(&[&account.name]))];
    let mut has_tried = false;
    loop {
        let args = json!({ "provider": account.id });
        let mut exchange = deck.open(cmd::AI_SIGN_IN, args).await?;
        let mut about = checking.to_vec();
        let state: SignIn = loop {
            match wait(session, &title, &about, exchange.next()).await? {
                None => return Ok(false),
                Some(message) => match message? {
                    Message::Result(data) => break deck::read(data)?,
                    // The browser is open; its address helps where it did not open.
                    Message::Event { data, .. } => {
                        let url = data["url"].as_str().unwrap_or_default();
                        let mut link = Line::new();
                        link.push_linked(url, Style::DIM, Some(url));
                        let what = if data["opened"] == false {
                            &accounts::OPEN_THIS
                        } else {
                            &accounts::IN_THE_BROWSER
                        };
                        about = vec![Line::from(what.get()), Line::new(), link];
                    }
                },
            }
        };
        let (what, command) = match state {
            SignIn::Ready => return Ok(true),
            SignIn::MissingTool { tool, install } => {
                let what = accounts::INSTALL_TOOL.fill(&[&account.name, &tool]);
                (what, vec!["/bin/sh".to_string(), "-c".into(), install])
            }
            SignIn::SignedOut { tool, command } => {
                let text = if has_tried {
                    &accounts::STILL_SIGNED_OUT
                } else {
                    &accounts::TOOL_SIGNS_IN
                };
                (text.fill(&[&tool]), command)
            }
        };
        let shown = match command.as_slice() {
            [shell, _, script] if shell == "/bin/sh" => script.clone(),
            [program, arguments @ ..] => {
                let name = program.rsplit('/').next().unwrap_or(program);
                [&[name.to_string()], arguments].concat().join(" ")
            }
            [] => return Ok(false),
        };
        let about = [
            Line::from(what),
            Line::new(),
            Line::styled(shown.as_str(), Style::color(Color::Cyan)),
        ];
        if !agree(session, &title, &about, accounts::RUN_KEYS.get()).await? {
            return Ok(false);
        }
        let ended = session.lend(|| {
            // Ctrl+C is for the command. deckclip is in raw mode again once it ended.
            Command::new(&command[0]).args(&command[1..]).status()
        })?;
        if let Err(error) = ended {
            return Err(Ending::because(Exit::Failed, format!("{shown}: {error}")));
        }
        has_tried = true;
    }
}

async fn enter_key(session: &mut Session, deck: &DeckClient, account: &Account) -> Result<bool> {
    let mut form = Form::new(accounts::CONNECT.fill(&[&account.name]));
    form = form.field(
        accounts::API_KEY.get(),
        Field::hidden(),
        accounts::PASTE_KEY.get(),
    );
    if let Some(address) = &account.base_url {
        form = form.field(accounts::ADDRESS.get(), Field::with(address), "");
    }
    while form.fill(session).await? {
        if form.value(0).is_empty() {
            form.problem = Some(accounts::KEY_NEEDED.to_string());
            continue;
        }
        let address = account.base_url.as_ref().map(|_| form.value(1));
        let args = json!({ "provider": account.id, "key": form.value(0), "base_url": address });
        if save_key(session, deck, args, &mut form).await? {
            return Ok(true);
        }
    }
    Ok(false)
}

async fn choose_server(
    session: &mut Session,
    deck: &DeckClient,
    account: &Account,
) -> Result<bool> {
    let choices = account.clients.iter().enumerate();
    let choices = choices
        .map(|(index, client)| Choice::new(index, client.name.as_str(), client.base_url.as_str()));
    let mut menu = Menu::new(
        accounts::CONNECT.fill(&[&account.name]),
        &accounts::LIST_KEYS,
        choices.collect(),
    );
    menu.select(|index| Some(&account.clients[*index].id) == account.client.as_ref());
    let Some(client) = menu.choose(session, |_, _| ()).await? else {
        return Ok(false);
    };
    let client = &account.clients[*client];
    let is_current = account.connected && Some(&client.id) == account.client.as_ref();
    let address = match &account.base_url {
        Some(address) if is_current => address,
        _ => &client.base_url,
    };
    let mut form = Form::new(accounts::CONNECT.fill(&[&client.name]))
        .field(accounts::ADDRESS.get(), Field::with(address), "")
        .field(
            accounts::API_KEY.get(),
            Field::hidden(),
            accounts::KEY_OPTIONAL.get(),
        );
    while form.fill(session).await? {
        let args = json!({
            "provider": account.id, "client": client.id, "base_url": form.value(0), "key": form.value(1),
        });
        if save_key(session, deck, args, &mut form).await? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Saves what was entered and tries it. A key that does not work is kept, but the person is told.
async fn save_key(
    session: &mut Session,
    deck: &DeckClient,
    args: Value,
    form: &mut Form,
) -> Result<bool> {
    let trying = [Line::from(accounts::TRYING.get())];
    let work = deck.request(cmd::AI_SAVE_KEY, args);
    form.problem = match wait(session, form.title(), &trying, work).await? {
        None => return Ok(false),
        Some(Err(error @ DeckError::Refused { .. })) => Some(error.to_string()),
        Some(Err(error)) => return Err(error.into()),
        Some(Ok(data)) => match data["problem"].as_str() {
            None => return Ok(true),
            Some(problem) => Some(accounts::SAVED_BUT.fill(&[&problem])),
        },
    };
    Ok(false)
}

// ─── The model ───

pub async fn model(deck: &DeckClient, args: ModelArgs, as_json: bool) -> Result<()> {
    if args.name.is_some() || args.effort.is_some() || args.account.is_some() {
        let wanted = json!({
            "provider": args.account, "model": args.name, "effort": args.effort,
        });
        let data = deck.request(cmd::AI_SELECT, wanted).await?;
        let state: State = deck::read(data.clone())?;
        let name = describe(&state);
        output::done(
            &accounts::MODEL_IS.fill(&[&name]),
            &data["selection"],
            as_json,
        );
        return Ok(());
    }
    let state = state(deck).await?;
    if args.list {
        return list_models(&state, as_json);
    }
    if as_json {
        let data = deck.request(cmd::AI_STATE, json!({})).await?;
        output::print_data(&data["selection"]);
        return Ok(());
    }
    if !Session::is_possible() || !std::io::stdout().is_terminal() {
        output::print(&Line::from(state.selection.model.as_str()));
        return Ok(());
    }
    let mut session = Session::start()?;
    let chosen = choose_model(&mut session, deck, &state).await?;
    if let Some(state) = chosen {
        let line = done_line(&accounts::MODEL_IS.fill(&[&describe(&state)]));
        session.finish(&[line])?;
    }
    Ok(())
}

/// The chosen model in words, with how hard it thinks.
pub fn describe(state: &State) -> String {
    let chosen = &state.selection;
    let name = if chosen.model_name.is_empty() {
        &chosen.provider_name
    } else {
        &chosen.model_name
    };
    if chosen.effort_name.is_empty() {
        name.clone()
    } else {
        format!("{name} · {}", chosen.effort_name)
    }
}

fn list_models(state: &State, as_json: bool) -> Result<()> {
    if as_json {
        let models = state.connected().flat_map(|account| {
            account.models.iter().map(|model| {
                let efforts: Vec<&str> = model.efforts.iter().map(|it| it.id.as_str()).collect();
                json!({
                    "account": account.id, "id": model.id, "name": model.name,
                    "context": model.context, "efforts": efforts,
                })
            })
        });
        output::print_data(&json!({ "models": models.collect::<Vec<_>>() }));
        return Ok(());
    }
    for account in state.connected() {
        if std::io::stdout().is_terminal() {
            output::print(&Line::styled(account.name.as_str(), Style::BOLD));
        }
        let room = account.models.iter().map(|model| width(&model.id)).max();
        let room = room.unwrap_or(0);
        for model in &account.models {
            let is_chosen =
                account.id == state.selection.provider && model.id == state.selection.model;
            let mark = if is_chosen { "✓ " } else { "  " };
            let mut line = Line::styled(mark, Style::color(Color::Green));
            if !std::io::stdout().is_terminal() {
                output::put(&format!("{}\t{}\t{}\n", account.id, model.id, model.name));
                continue;
            }
            line.push(model.id.as_str(), Style::PLAIN);
            line.push(" ".repeat(room - width(&model.id) + 2), Style::PLAIN);
            line.push(model.name.as_str(), Style::DIM);
            output::print(&line);
        }
    }
    Ok(())
}

/// A model in the menu, with the reasoning effort chosen for it.
#[derive(Clone)]
pub struct Candidate {
    account: String,
    model: ModelInfo,
    /// Empty when the model decides.
    effort: String,
}

impl Candidate {
    fn detail(&self) -> String {
        if self.model.efforts.is_empty() {
            return String::new();
        }
        let chosen = self.model.efforts.iter().find(|it| it.id == self.effort);
        let name = chosen.map_or(accounts::AUTOMATIC.get(), |it| it.name.as_str());
        format!("‹ {name} ›")
    }

    /// The next effort, or the one before.
    fn step(&mut self, forward: bool) {
        let ids = self.model.efforts.iter().map(|it| it.id.as_str());
        let ids: Vec<&str> = std::iter::once("").chain(ids).collect();
        let at = ids.iter().position(|id| *id == self.effort).unwrap_or(0);
        let next = if forward {
            (at + 1).min(ids.len() - 1)
        } else {
            at.saturating_sub(1)
        };
        self.effort = ids[next].to_string();
    }
}

/// Lets the person choose the model for Deck and the terminal.
pub async fn choose_model(
    session: &mut Session,
    deck: &DeckClient,
    state: &State,
) -> Result<Option<State>> {
    let mut menu = model_menu(state)?;
    match menu.choose(session, change_effort).await? {
        Some(chosen) => Ok(Some(select_model(deck, chosen).await?)),
        None => Ok(None),
    }
}

/// All models of the connected accounts.
pub fn model_menu(state: &State) -> Result<Menu<Candidate>> {
    let mut choices = Vec::new();
    for account in state.connected() {
        for model in &account.models {
            let is_chosen =
                account.id == state.selection.provider && model.id == state.selection.model;
            let effort = if is_chosen {
                &state.selection.effort
            } else {
                &account.effort
            };
            let is_offered = model.efforts.iter().any(|it| it.id == *effort);
            let candidate = Candidate {
                account: account.id.clone(),
                model: model.clone(),
                effort: if is_offered {
                    effort.clone()
                } else {
                    String::new()
                },
            };
            let mut title = Line::from(model.name.as_str());
            if is_chosen {
                title.push(" ✓", Style::color(Color::Green));
            }
            let detail = candidate.detail();
            choices.push(Choice::new(candidate, title, detail).in_group(account.name.as_str()));
        }
    }
    if choices.is_empty() {
        return Err(Ending::because(Exit::NoAccount, accounts::NO_MODELS.get()));
    }
    let has_efforts = |choice: &Choice<Candidate>| !choice.value.model.efforts.is_empty();
    let keys = if choices.iter().any(has_efforts) {
        &accounts::MODEL_KEYS
    } else {
        &chat::MENU_KEYS
    };
    let mut menu = Menu::new(accounts::MODEL.get(), keys, choices);
    menu.select(|it| {
        it.account == state.selection.provider && it.model.id == state.selection.model
    });
    Ok(menu)
}

/// The arrow keys change how hard the chosen model thinks.
pub fn change_effort(menu: &mut Menu<Candidate>, key: KeyEvent) {
    if let KeyCode::Left | KeyCode::Right = key.code {
        menu.change(|choice| {
            choice.value.step(key.code == KeyCode::Right);
            choice.detail = choice.value.detail();
        });
    }
}

pub async fn select_model(deck: &DeckClient, chosen: &Candidate) -> Result<State> {
    let wanted = json!({
        "provider": chosen.account, "model": chosen.model.id, "effort": chosen.effort,
    });
    Ok(ask(deck, cmd::AI_SELECT, wanted).await?)
}

// ─── Usage ───

/// How long to wait for the plans to say how much of them is used.
const USAGE_PATIENCE: Duration = Duration::from_secs(10);

pub async fn usage(deck: &DeckClient, as_json: bool) -> Result<()> {
    let state = with_usage(deck).await?;
    if as_json {
        let plans = state.connected().filter_map(|account| {
            let windows = account.usage.as_ref()?.iter().map(|window| {
                json!({ "name": window.name, "used": window.used, "resets_at": window.resets_at })
            });
            let windows: Vec<Value> = windows.collect();
            Some(json!({ "account": account.id, "plan": account.plan, "windows": windows }))
        });
        output::print_data(&json!({ "plans": plans.collect::<Vec<_>>() }));
        return Ok(());
    }
    let lines = usage_lines(&state);
    if lines.is_empty() {
        output::note(&Line::styled(accounts::NO_USAGE.get(), Style::DIM));
    }
    for line in lines {
        output::print(&line);
    }
    Ok(())
}

/// Deck's state once the plans have answered.
pub async fn with_usage(deck: &DeckClient) -> Result<State, DeckError> {
    let mut states = deck.open(cmd::AI_WATCH, json!({})).await?;
    let mut latest = State::default();
    let waiting = async {
        loop {
            if let Message::Event { data, .. } = states.next().await? {
                latest = deck::read(data)?;
            }
            let is_pending = |account: &Account| {
                account.status == "checking"
                    || (account.status == "ready" && account.usage.is_none())
            };
            let mut plans = latest.connected().filter(|account| account.kind == "plan");
            if !plans.any(is_pending) {
                return Ok::<(), DeckError>(());
            }
        }
    };
    if let Ok(result) = tokio::time::timeout(USAGE_PATIENCE, waiting).await {
        result?;
    }
    Ok(latest)
}

/// The plans with a bar for each limit.
pub fn usage_lines(state: &State) -> Vec<Line> {
    let mut lines = Vec::new();
    for account in state.connected() {
        let Some(windows) = account.usage.as_ref().filter(|it| !it.is_empty()) else {
            continue;
        };
        if !lines.is_empty() {
            lines.push(Line::new());
        }
        let mut title = Line::styled(account.name.as_str(), Style::BOLD);
        if let Some(plan) = &account.plan {
            title.push(format!("  {plan}"), Style::DIM);
        }
        lines.push(title);
        let room = windows.iter().map(|window| width(&window.name)).max();
        for window in windows {
            let gap = room.unwrap_or(0) - width(&window.name) + 2;
            let mut line = Line::from(format!("  {}{}", window.name, " ".repeat(gap)));
            line.append(bar(window.used));
            line.push(format!("  {:>3.0}%", window.used * 100.0), Style::PLAIN);
            if let Some(time) = window.resets_at {
                line.push(
                    format!("  {}", accounts::RESETS.fill(&[&soon(time)])),
                    Style::DIM,
                );
            }
            lines.push(line);
        }
    }
    lines
}

fn bar(used: f64) -> Line {
    const CELLS: usize = 24;
    let filled = (used.clamp(0.0, 1.0) * CELLS as f64).round() as usize;
    let style = match used {
        ..0.75 => Style::PLAIN,
        ..0.95 => Style::color(Color::Yellow),
        _ => Style::color(Color::Red),
    };
    let mut line = Line::styled("━".repeat(filled), style);
    line.push("━".repeat(CELLS - filled), Style::color(Color::Tone(25)));
    line
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::deck::{Effort, Usage};

    #[test]
    fn accounts_are_found_by_what_people_call_them() {
        let account = |id: &str, name: &str| Account {
            id: id.into(),
            name: name.into(),
            ..Account::default()
        };
        let state = State {
            accounts: vec![
                account("openai_api", "OpenAI API"),
                account("ollama", "Local"),
                account("claude", "Claude"),
            ],
            ..State::default()
        };
        assert_eq!(find(&state, "openai").unwrap().id, "openai_api");
        assert_eq!(find(&state, "Local").unwrap().id, "ollama");
        assert_eq!(find(&state, "CLAUDE").unwrap().id, "claude");
        assert!(find(&state, "nobody").is_err());
    }

    #[test]
    fn efforts_go_from_automatic_to_the_highest() {
        let effort = |id: &str| Effort {
            id: id.into(),
            name: id.to_uppercase(),
        };
        let mut candidate = Candidate {
            account: "claude".into(),
            model: ModelInfo {
                id: "opus".into(),
                name: "Opus".into(),
                context: None,
                efforts: vec![effort("low"), effort("high")],
            },
            effort: String::new(),
        };
        candidate.step(false);
        assert_eq!(candidate.effort, "");
        for expected in ["low", "high", "high"] {
            candidate.step(true);
            assert_eq!(candidate.effort, expected);
        }
        assert_eq!(candidate.detail(), "‹ HIGH ›");
    }

    #[test]
    fn every_limit_of_a_plan_gets_a_bar() {
        let window = |name: &str, used| Usage {
            name: name.into(),
            used,
            resets_at: None,
        };
        let state = State {
            accounts: vec![Account {
                name: "Claude".into(),
                connected: true,
                usage: Some(vec![window("5 h", 0.5), window("7 days", 1.2)]),
                ..Account::default()
            }],
            ..State::default()
        };
        let lines: Vec<String> = usage_lines(&state).iter().map(Line::text).collect();
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[1].find('━'), lines[2].find('━'));
        assert!(lines[1].ends_with(" 50%"));
    }
}
