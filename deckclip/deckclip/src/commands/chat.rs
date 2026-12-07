//! Chatting with the AI in the terminal. The chats are Deck's: the app shows them too, with the same
//! accounts and models, and one begun here goes on there.

mod approval;
mod composer;
mod draw;
mod input_layout;
#[cfg(test)]
mod input_layout_tests;
mod shell;
mod slash;

use std::collections::VecDeque;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use anyhow::Result;
use crossterm::event::{Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use deckclip_core::{DeckClient, DeckError, Exchange, Message};
use deckclip_protocol::cmd;
use serde_json::json;
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};

use super::accounts;
use super::ask::{attachments, options, short};
use super::chats::{as_markdown, transcript};
use crate::cli::{ChatArgs, Permissions};
use crate::completion_sound;
use crate::deck::{
    self, ask, Attachment, Chat, Clipboard, Context, Model, State, Turn, TurnEvent, Verdict,
};
use crate::output::{self, explain};
use crate::term::{Color, Line, Session, Style};
use crate::text::{chat, Text};
use crate::ui::{
    choose_chat, user_message, wait, AnswerView, Choice, Entry, Finder, List, Menu, TICK,
};
use approval::Card;
use composer::{Composer, Draft};
use slash::Slash;

/// How long a second ctrl+c or esc belongs to the first.
const AGAIN: Duration = Duration::from_secs(2);
/// How often Deck is looked for after it quit.
const RECONNECT: Duration = Duration::from_secs(2);

pub async fn run(deck: &DeckClient, args: ChatArgs) -> Result<()> {
    if !Session::is_possible() {
        return Err(output::usage(&chat::NOT_IN_A_PIPE));
    }
    // What can fail fails before anything is drawn.
    let state = accounts::state(deck).await?;
    let attached = attachments(deck, &args).await?;
    let mut options = options(&args);
    let resumed: Option<Chat> = match options.chat.take() {
        Some(name) => Some(ask(deck, cmd::CHAT_GET, json!({ "chat": name })).await?),
        None => None,
    };
    let version: serde_json::Value = deck.request(cmd::HEALTH, json!({})).await?;

    let mut view = ChatView::new(deck.clone(), state, options)?;
    view.greet(version["version"].as_str().unwrap_or_default());
    view.attached = attached;
    if args.resume.as_deref() == Some("") {
        view.resume().await?;
    }
    if let Some(chat) = resumed {
        view.show(chat);
    }
    if !view.state.selection.usable && view.options.model.is_none() {
        accounts::manage(&mut view.session, deck).await?;
        view.state = accounts::state(deck).await?;
    }
    if let Some(prompt) = args.prompt {
        view.send(prompt.as_str().into()).await?;
    }
    view.run().await?;
    view.leave()
}

struct ChatView {
    deck: DeckClient,
    session: Session,
    /// The accounts and the chosen model, as they are in Deck now.
    state: State,
    /// Sends `state` whenever it changes; none while Deck is not running.
    states: Option<Exchange>,
    looked_for_deck: Instant,

    /// What the command line said about every message.
    options: Turn,
    /// Other permissions than Deck's, for this session.
    permissions: Option<Permissions>,
    chat: Option<OpenChat>,
    context: Context,
    last_answer: String,

    composer: Composer,
    popup: Popup,
    /// What the next message takes along besides what its text mentions.
    attached: Vec<Attachment>,
    answer: Option<Answering>,
    approvals: VecDeque<Card>,
    /// Messages written while an answer is.
    queue: VecDeque<Draft>,

    /// Lines to print for good with the next frame.
    finished: Vec<Line>,
    notice: Option<(String, Instant)>,
    /// The key that does something when pressed again.
    armed: Option<(KeyCode, Instant)>,
    has_sound: bool,
    has_focus: bool,
    is_done: bool,
    sender: UnboundedSender<Job>,
    jobs: UnboundedReceiver<Job>,
}

struct OpenChat {
    id: String,
    title: String,
    model: Model,
}

struct Answering {
    exchange: Exchange,
    view: AnswerView,
    started: Instant,
}

/// What is shown below the composer.
enum Popup {
    None,
    Commands(List<&'static slash::Command>),
    Clips(Finder<deck::Clip>),
    Keys,
    /// Closed by the person, until they type something else.
    Dismissed,
}

/// Something that was done while the person went on.
enum Job {
    Clipboard(Result<Clipboard, DeckError>),
    /// Something to attach, and what to call it.
    Attachment(Result<Attachment>, String),
    /// Messages from earlier chats, the newest last.
    Past(Vec<String>),
    /// An answer that was being written when the chat was opened is complete.
    Elsewhere(Box<Result<Chat, DeckError>>),
}

async fn next_of(answer: &mut Option<Answering>) -> Result<Message, DeckError> {
    match answer {
        Some(answer) => answer.exchange.next().await,
        None => std::future::pending().await,
    }
}

async fn next_state(states: &mut Option<Exchange>) -> Result<Message, DeckError> {
    match states {
        Some(states) => states.next().await,
        None => std::future::pending().await,
    }
}

impl ChatView {
    fn new(deck: DeckClient, state: State, options: Turn) -> Result<Self> {
        let (sender, jobs) = unbounded_channel();
        let past = sender.clone();
        let asked = deck.clone();
        tokio::spawn(async move {
            #[derive(serde::Deserialize)]
            struct Past {
                prompts: Vec<String>,
            }
            if let Ok(found) = ask::<Past>(&asked, cmd::CHAT_PROMPTS, json!({})).await {
                let _ = past.send(Job::Past(found.prompts));
            }
        });
        let permissions = options.permissions.map(Permissions::named);
        Ok(Self {
            deck,
            session: Session::start()?,
            state,
            states: None,
            looked_for_deck: Instant::now()
                .checked_sub(RECONNECT)
                .unwrap_or_else(Instant::now),
            options: Turn {
                background: false,
                ..options
            },
            permissions,
            chat: None,
            context: Context::default(),
            last_answer: String::new(),
            composer: Composer::new(),
            popup: Popup::None,
            attached: Vec::new(),
            answer: None,
            approvals: VecDeque::new(),
            queue: VecDeque::new(),
            finished: Vec::new(),
            notice: None,
            armed: None,
            has_sound: true,
            has_focus: true,
            is_done: false,
            sender,
            jobs,
        })
    }

    async fn run(&mut self) -> Result<()> {
        let mut clock = tokio::time::interval(TICK);
        clock.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        while !self.is_done {
            self.stay_connected().await;
            self.draw()?;
            let is_moving = self.answer.is_some() || self.notice.is_some() || self.states.is_none();
            tokio::select! {
                event = self.session.next() => self.handle(event?).await?,
                message = next_of(&mut self.answer) => self.take(message).await?,
                state = next_state(&mut self.states) => self.take_state(state),
                Some(job) = self.jobs.recv() => self.finish_job(job),
                () = update(&mut self.popup) => {}
                _ = clock.tick(), if is_moving => self.let_go(),
            }
        }
        Ok(())
    }

    /// Says goodbye, and how to come back.
    fn leave(mut self) -> Result<()> {
        let mut last = std::mem::take(&mut self.finished);
        if let Some(chat) = &self.chat {
            last.push(Line::new());
            let command = format!("deckclip -r {}", short(&chat.id));
            let mut line = Line::styled(format!("{} ", chat::COME_BACK), Style::DIM);
            line.push(command, Style::PLAIN);
            last.push(line);
        }
        self.session.finish(last)?;
        Ok(())
    }

    // ─── What Deck says ───

    /// Watches Deck's accounts, also after Deck was started again.
    async fn stay_connected(&mut self) {
        if self.states.is_some() || self.looked_for_deck.elapsed() < RECONNECT {
            return;
        }
        self.looked_for_deck = Instant::now();
        self.states = self.deck.open(cmd::AI_WATCH, json!({})).await.ok();
    }

    fn take_state(&mut self, message: Result<Message, DeckError>) {
        match message {
            Ok(Message::Event { data, .. }) => {
                if let Ok(state) = deck::read(data) {
                    self.state = state;
                }
            }
            _ => self.states = None,
        }
    }

    async fn take(&mut self, message: Result<Message, DeckError>) -> Result<()> {
        let event = match message.and_then(TurnEvent::read) {
            Ok(Some(event)) => event,
            Ok(None) => return Ok(()),
            Err(error) => {
                self.end_answer();
                self.complain(&error.into());
                self.take_back_queue();
                return Ok(());
            }
        };
        if let Some(answer) = &mut self.answer {
            let lines = answer.view.take(&event, self.session.columns());
            self.finished.extend(lines);
        }
        match event {
            TurnEvent::Chat(started) => {
                self.session.set_title(&started.title)?;
                self.chat = Some(OpenChat {
                    id: started.id,
                    title: started.title,
                    model: started.model,
                });
            }
            TurnEvent::Approval(approval) => {
                self.approvals.push_back(Card::new(approval));
                self.session.ring()?;
            }
            TurnEvent::Done(answer) => {
                self.context = answer.context;
                self.last_answer = answer.text;
                let ended = self.end_answer();
                if self.has_sound {
                    completion_sound::play();
                }
                let is_long = ended.is_some_and(|answer| answer.started.elapsed() > AGAIN);
                if !self.has_focus && is_long {
                    self.session.ring()?;
                }
                if let Some(next) = self.queue.pop_front() {
                    self.send(next).await?;
                }
            }
            TurnEvent::Text(_) | TurnEvent::Tool(_) | TurnEvent::Compacting { .. } => {}
        }
        Ok(())
    }

    /// Prints what is left of the answer.
    fn end_answer(&mut self) -> Option<Answering> {
        self.approvals.clear();
        let mut answer = self.answer.take()?;
        let rest = answer.view.finish(self.session.columns());
        self.finished.extend(rest);
        Some(answer)
    }

    fn finish_job(&mut self, job: Job) {
        match job {
            Job::Past(texts) => self.composer.set_past(&texts),
            Job::Clipboard(Ok(Clipboard::Text(text))) => self.composer.paste(&text),
            Job::Clipboard(Ok(Clipboard::Attachment(attachment))) => {
                let name = attachment.display_text.clone();
                self.composer.attach(attachment, &name);
            }
            Job::Attachment(Ok(attachment), name) => self.composer.attach(attachment, &name),
            Job::Clipboard(Err(error)) => self.notify(explain(&error.into())),
            Job::Attachment(Err(error), _) => self.notify(explain(&error)),
            Job::Elsewhere(result) => {
                self.answer = None;
                match *result {
                    Ok(chat) if self.chat.as_ref().is_some_and(|it| it.id == chat.id) => {
                        self.show_answer(&chat);
                    }
                    Ok(_) => {}
                    Err(error) => self.complain(&error.into()),
                }
            }
        }
    }

    // ─── Sending ───

    async fn send(&mut self, draft: Draft) -> Result<()> {
        let mut turn = self.options.clone();
        turn.chat = self.chat.as_ref().map(|chat| chat.id.clone());
        turn.text = draft.text.trim().to_string();
        turn.attachments = std::mem::take(&mut self.attached);
        let shown = turn.attachments.clone();
        turn.attachments.extend(draft.attachments());
        turn.permissions = Some(self.permissions().name());
        let (columns, theme) = (self.session.columns(), self.session.theme);
        self.finished.push(Line::new());
        self.finished
            .extend(user_message(&turn.text, &shown, columns, theme));
        self.finished.push(Line::new());
        match deck::send(&self.deck, &turn).await {
            Ok(exchange) => {
                self.answer = Some(Answering {
                    exchange,
                    view: AnswerView::new(),
                    started: Instant::now(),
                });
            }
            Err(error) => {
                self.complain(&error.into());
                self.composer.set(draft);
            }
        }
        Ok(())
    }

    /// Ends the answer. What there is of it stays in the chat.
    async fn stop(&mut self) -> Result<()> {
        if let Some(chat) = &self.chat {
            // Deck has saved the rest when this is answered, so the next message finds it.
            let _ = self
                .deck
                .request(cmd::CHAT_STOP, json!({ "chat": chat.id }))
                .await;
        }
        if self
            .end_answer()
            .is_some_and(|answer| answer.view.has_printed())
        {
            self.finished.push(Line::new());
        }
        self.finished
            .push(Line::styled(format!("■ {}", chat::STOPPED), Style::DIM));
        self.take_back_queue();
        Ok(())
    }

    /// Gives waiting messages back to the composer: the answer they waited for did not come.
    fn take_back_queue(&mut self) {
        while let Some(draft) = self.queue.pop_back() {
            self.composer.put_before(draft);
        }
    }

    fn permissions(&self) -> Permissions {
        self.permissions
            .unwrap_or_else(|| Permissions::named(&self.state.permissions))
    }

    // ─── Keys ───

    async fn handle(&mut self, event: Event) -> Result<()> {
        match event {
            Event::Key(key) if key.kind != KeyEventKind::Release => self.press(key).await?,
            Event::Paste(text) => self.paste(&text),
            Event::FocusGained => self.has_focus = true,
            Event::FocusLost => self.has_focus = false,
            _ => {}
        }
        Ok(())
    }

    async fn press(&mut self, key: KeyEvent) -> Result<()> {
        let armed = self
            .armed
            .take()
            .filter(|(_, since)| since.elapsed() < AGAIN);
        let is_second = armed.is_some_and(|(code, _)| code == key.code);
        self.notice = None;
        if let Some(card) = self.approvals.front_mut() {
            if let Some(verdict) = card.press(key) {
                self.answer_card(verdict).await?;
            }
            return Ok(());
        }
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        match key.code {
            KeyCode::Esc if self.popup.is_open() => self.popup = Popup::Dismissed,
            _ if self.popup.is_open() && self.press_popup(key).await? => {}
            KeyCode::Esc | KeyCode::Char('c') if key.code == KeyCode::Esc || control => {
                self.interrupt(key, is_second).await?;
            }
            KeyCode::Char('d') if control && self.composer.is_empty() => self.is_done = true,
            KeyCode::Char('g') if control => self.edit()?,
            KeyCode::Char('l') if control => self.session.clear_terminal()?,
            KeyCode::Char('r') if control => self.search_past().await?,
            KeyCode::Char('v') if control => self.attach_clipboard(),
            KeyCode::Char('z') if control => self.session.suspend()?,
            KeyCode::BackTab => self.permissions = Some(self.permissions().next()),
            KeyCode::Char('?') if self.composer.is_empty() => self.popup = Popup::Keys,
            KeyCode::Enter if key.modifiers.is_empty() => self.enter().await?,
            KeyCode::Up if self.composer.is_empty() && !self.queue.is_empty() => {
                let last = self.queue.pop_back().unwrap_or_default();
                self.composer.set(last);
            }
            _ => {
                let before = self.composer.text().to_string();
                self.composer.press(key, self.text_width());
                if self.composer.text() != before {
                    self.update_popup();
                }
            }
        }
        Ok(())
    }

    /// Esc and ctrl+c: the first thing there is to end.
    async fn interrupt(&mut self, key: KeyEvent, is_second: bool) -> Result<()> {
        if self.answer.is_some() {
            return self.stop().await;
        }
        let is_esc = key.code == KeyCode::Esc;
        if !self.composer.is_empty() {
            if is_second || !is_esc {
                self.composer.take();
                self.popup = Popup::None;
                return Ok(());
            }
            self.notify(chat::ESC_CLEARS.to_string());
        } else if is_esc {
            return Ok(());
        } else if is_second {
            self.is_done = true;
            return Ok(());
        } else {
            self.notify(chat::AGAIN_QUITS.to_string());
        }
        self.armed = Some((key.code, Instant::now()));
        Ok(())
    }

    async fn enter(&mut self) -> Result<()> {
        // A backslash before return breaks the line, in terminals that cannot tell shift+return.
        if self.composer.text().ends_with('\\') {
            let key = |code| KeyEvent::new(code, KeyModifiers::NONE);
            self.composer
                .press(key(KeyCode::Backspace), self.text_width());
            self.composer.press(key(KeyCode::Enter), self.text_width());
            return Ok(());
        }
        if let Some((slash, argument)) = slash::parse(self.composer.text()) {
            let argument = argument.to_string();
            self.composer.take();
            self.popup = Popup::None;
            return self.run_command(slash, &argument).await;
        }
        if self.composer.text().trim().is_empty() && self.attached.is_empty() {
            return Ok(());
        }
        let draft = self.composer.take();
        self.popup = Popup::None;
        if let Some(command) = draft.text.trim().strip_prefix('!').map(str::trim) {
            if !command.is_empty() {
                return self.run_shell(command).await;
            }
        }
        if self.answer.is_some() {
            self.queue.push_back(draft);
            return Ok(());
        }
        self.send(draft).await
    }

    fn paste(&mut self, text: &str) {
        self.notice = None;
        if !self.approvals.is_empty() {
            return;
        }
        // Terminals paste nothing when a picture is on the clipboard.
        if text.is_empty() {
            return self.attach_clipboard();
        }
        let paths = shell::dropped_files(text);
        if paths.is_empty() {
            self.composer.paste(text);
            return self.update_popup();
        }
        for path in paths {
            self.attach_file(path);
        }
    }

    fn attach_file(&mut self, path: PathBuf) {
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            let attachment = deck::attach_file(&deck, &path).await;
            let _ = sender.send(Job::Attachment(attachment, name.into_owned()));
        });
    }

    fn attach_clipboard(&mut self) {
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let _ = sender.send(Job::Clipboard(deck::clipboard(&deck).await));
        });
    }

    async fn answer_card(&mut self, verdict: Verdict) -> Result<()> {
        if let Some(card) = self.approvals.pop_front() {
            let call = &card.approval.call.call;
            if let Err(error) = deck::approve(&self.deck, call, verdict).await {
                self.complain(&error.into());
            }
        }
        Ok(())
    }

    // ─── The popup ───

    fn update_popup(&mut self) {
        let text = self.composer.text();
        if text.starts_with('/') && !text.contains(char::is_whitespace) {
            let entries = command_entries(&slash::matching(text));
            self.popup = if entries.is_empty() {
                Popup::None
            } else {
                Popup::Commands(List::new(entries))
            };
            return;
        }
        let Some(query) = self.composer.word_after('@') else {
            self.popup = Popup::None;
            return;
        };
        match &mut self.popup {
            Popup::Clips(finder) => finder.set_query(query),
            _ => self.popup = Popup::Clips(Finder::clips(&self.deck, query)),
        }
    }

    /// Keys for what is shown below the composer; false for those that are for the composer.
    async fn press_popup(&mut self, key: KeyEvent) -> Result<bool> {
        let chooses = key.modifiers.is_empty() && matches!(key.code, KeyCode::Enter | KeyCode::Tab);
        match &mut self.popup {
            Popup::Commands(list) => {
                if !chooses {
                    return Ok(list.press(key));
                }
                let Some(command) = list.selected().copied() else {
                    return Ok(false);
                };
                if key.code == KeyCode::Tab {
                    self.composer
                        .set(format!("{} ", command.name).as_str().into());
                    self.popup = Popup::None;
                } else {
                    self.composer.clear();
                    self.popup = Popup::None;
                    self.run_command(command.slash, "").await?;
                }
            }
            Popup::Clips(finder) => {
                if !chooses {
                    return Ok(finder.press_in_list(key));
                }
                let Some(clip) = finder.selected() else {
                    return Ok(false);
                };
                let (id, name) = (clip.item_id, clip.one_line());
                self.composer.remove_word();
                self.popup = Popup::None;
                let (deck, sender) = (self.deck.clone(), self.sender.clone());
                tokio::spawn(async move {
                    let attachment = deck::attach_clip(&deck, id).await;
                    let _ = sender.send(Job::Attachment(attachment.map_err(Into::into), name));
                });
            }
            Popup::Keys => {
                self.popup = Popup::None;
                return Ok(key.code == KeyCode::Char('?'));
            }
            Popup::None | Popup::Dismissed => return Ok(false),
        }
        Ok(true)
    }

    // ─── Commands ───

    async fn run_command(&mut self, command: Slash, argument: &str) -> Result<()> {
        let result = match command {
            Slash::New => self.start_over().await,
            Slash::Resume => self.resume().await,
            Slash::Model => self.change_model(argument).await,
            Slash::Permissions => self.change_permissions().await,
            Slash::Compact => self.compact(argument).await,
            Slash::Copy => self.copy().await,
            Slash::Export => self.export(argument).await,
            Slash::Rename => self.rename(argument).await,
            Slash::Usage => self.show_usage().await,
            Slash::Login => accounts::manage(&mut self.session, &self.deck)
                .await
                .map(|_| ()),
            Slash::Sound => {
                self.has_sound = !self.has_sound;
                let text = if self.has_sound {
                    &chat::SOUND_ON
                } else {
                    &chat::SOUND_OFF
                };
                self.notify(text.to_string());
                Ok(())
            }
            Slash::Help => {
                self.popup = Popup::Keys;
                Ok(())
            }
            Slash::Quit => {
                self.is_done = true;
                Ok(())
            }
        };
        // The terminal being gone ends the chat; everything else is said and goes on.
        match result {
            Err(error) if error.is::<std::io::Error>() => Err(error),
            Err(error) => {
                self.complain(&error);
                Ok(())
            }
            Ok(()) => Ok(()),
        }
    }

    async fn start_over(&mut self) -> Result<()> {
        if self.answer.is_some() {
            self.stop().await?;
        }
        if self.chat.take().is_some() {
            self.rule(chat::NEW_CHAT.get());
        }
        self.context = Context::default();
        self.last_answer.clear();
        self.session.set_title("Deck")?;
        Ok(())
    }

    async fn resume(&mut self) -> Result<()> {
        let Some(chosen) = choose_chat(&mut self.session, &self.deck).await? else {
            return Ok(());
        };
        if self.answer.is_some() {
            self.stop().await?;
        }
        let chat: Chat = ask(&self.deck, cmd::CHAT_GET, json!({ "chat": chosen.id })).await?;
        self.show(chat);
        Ok(())
    }

    /// Prints a chat and goes on with it.
    fn show(&mut self, chat: Chat) {
        let (columns, theme) = (self.session.columns(), self.session.theme);
        self.rule(&chat.title);
        self.finished
            .extend(transcript(&chat.messages, columns, theme));
        self.context = chat.context;
        self.last_answer.clone_from(&chat.text);
        let _ = self.session.set_title(&chat.title);
        self.chat = Some(OpenChat {
            id: chat.id.clone(),
            title: chat.title,
            model: chat.model,
        });
        if !chat.answering {
            return;
        }
        // Asked in the app or in the background, and not answered yet.
        self.notify(chat::ANSWERED_ELSEWHERE.to_string());
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let args = json!({ "chat": chat.id, "wait": true });
            let chat = deck.request_patiently(cmd::CHAT_GET, args).await;
            let _ = sender.send(Job::Elsewhere(Box::new(chat.and_then(deck::read))));
        });
    }

    fn show_answer(&mut self, chat: &Chat) {
        let (columns, theme) = (self.session.columns(), self.session.theme);
        let asked = chat
            .messages
            .iter()
            .rposition(|it| matches!(it, deck::Message::User { .. }));
        let answer = &chat.messages[asked.map_or(0, |at| at + 1)..];
        self.finished.push(Line::new());
        self.finished.extend(transcript(answer, columns, theme));
        self.context = chat.context;
        self.last_answer.clone_from(&chat.text);
    }

    async fn change_model(&mut self, name: &str) -> Result<()> {
        let changed = if name.is_empty() {
            accounts::choose_model(&mut self.session, &self.deck, &self.state).await?
        } else {
            Some(ask(&self.deck, cmd::AI_SELECT, json!({ "model": name })).await?)
        };
        if let Some(state) = changed {
            self.state = state;
            self.options.model = None;
            self.options.effort = None;
        }
        Ok(())
    }

    async fn change_permissions(&mut self) -> Result<()> {
        let choice = |mode: Permissions, name: &Text, about: &'static Text| {
            let mut title = Line::styled(name.get(), Style::PLAIN);
            title.push(format!("  {about}"), Style::DIM);
            Choice::new(mode, title, "")
        };
        let choices = vec![
            choice(Permissions::Ask, &chat::MODE_ASK, &chat::ABOUT_ASK),
            choice(Permissions::Auto, &chat::MODE_AUTO, &chat::ABOUT_AUTO),
            choice(Permissions::Full, &chat::MODE_FULL, &chat::ABOUT_FULL),
        ];
        let mut menu = Menu::new(chat::PERMISSIONS.get(), &chat::MENU_KEYS, choices);
        let current = self.permissions();
        menu.select(|mode| *mode == current);
        let Some(mode) = menu.choose(&mut self.session, |_, _| ()).await? else {
            return Ok(());
        };
        let args = json!({ "mode": mode.name() });
        self.state = ask(&self.deck, cmd::AI_PERMISSIONS, args).await?;
        self.permissions = None;
        Ok(())
    }

    async fn compact(&mut self, focus: &str) -> Result<()> {
        let Some(chat) = &self.chat else {
            self.notify(chat::NOTHING_YET.to_string());
            return Ok(());
        };
        let args = json!({ "chat": chat.id, "focus": focus });
        let work = self.deck.request_patiently(cmd::CHAT_COMPACT, args);
        let about = [Line::from(chat::SUMMARIZING.get())];
        let Some(result) = wait(&mut self.session, &about, work).await? else {
            return Ok(());
        };
        let chat: Chat = deck::read(result?)?;
        let count = chat
            .messages
            .iter()
            .rev()
            .find_map(|message| match message {
                deck::Message::Summary { count } => Some(*count),
                _ => None,
            });
        self.context = chat.context;
        self.finished.push(Line::new());
        let text = chat::SUMMARIZED.fill(&[&count.unwrap_or(0)]);
        self.finished.push(Line::styled(text, Style::DIM));
        Ok(())
    }

    async fn copy(&mut self) -> Result<()> {
        if self.last_answer.is_empty() {
            self.notify(chat::NOTHING_YET.to_string());
            return Ok(());
        }
        let args = json!({ "text": self.last_answer, "copy": true });
        self.deck.request(cmd::WRITE, args).await?;
        self.notify(chat::COPIED.to_string());
        Ok(())
    }

    async fn export(&mut self, name: &str) -> Result<()> {
        let Some(open) = &self.chat else {
            self.notify(chat::NOTHING_YET.to_string());
            return Ok(());
        };
        let chat: Chat = ask(&self.deck, cmd::CHAT_GET, json!({ "chat": open.id })).await?;
        let path = shell::new_file(name, &chat.title);
        std::fs::write(&path, as_markdown(&chat))?;
        self.notify(chat::EXPORTED.fill(&[&path.display()]));
        Ok(())
    }

    async fn rename(&mut self, title: &str) -> Result<()> {
        let Some(open) = &mut self.chat else {
            self.notify(chat::NOTHING_YET.to_string());
            return Ok(());
        };
        if title.is_empty() {
            self.composer.set("/rename ".into());
            return Ok(());
        }
        let args = json!({ "chat": open.id, "title": title });
        self.deck.request(cmd::CHAT_RENAME, args).await?;
        open.title = title.to_string();
        self.session.set_title(title)?;
        self.notify(chat::RENAMED.to_string());
        Ok(())
    }

    async fn show_usage(&mut self) -> Result<()> {
        let about = [Line::from(chat::LOOKING_UP.get())];
        let work = accounts::with_usage(&self.deck);
        let Some(state) = wait(&mut self.session, &about, work).await? else {
            return Ok(());
        };
        self.state = state?;
        let lines = accounts::usage_lines(&self.state);
        if lines.is_empty() {
            self.notify(crate::text::accounts::NO_USAGE.to_string());
            return Ok(());
        }
        self.finished.push(Line::new());
        self.finished.extend(lines);
        Ok(())
    }

    /// Writes the message in the person's editor.
    fn edit(&mut self) -> Result<()> {
        let text = self.composer.text().to_string();
        match self.session.lend(|| shell::edit(&text))? {
            Ok(text) => self.composer.replace(text.trim_end()),
            Err(error) => self.complain(&error),
        }
        self.popup = Popup::None;
        Ok(())
    }

    /// Runs a command the person typed, shows what it prints, and takes it along with the next
    /// message.
    async fn run_shell(&mut self, command: &str) -> Result<()> {
        let mut line = Line::styled("! ", Style::color(Color::Magenta));
        line.push(command, Style::PLAIN);
        let about = [line.clone()];
        let Some(output) = wait(&mut self.session, &about, shell::run(command)).await? else {
            return Ok(());
        };
        let output = output?;
        self.finished.push(Line::new());
        self.finished.push(line.truncated(self.session.columns()));
        self.finished.extend(output.lines(self.session.columns()));
        self.attached.push(output.attachment(command));
        Ok(())
    }

    /// Finds an earlier message.
    async fn search_past(&mut self) -> Result<()> {
        let choices = self.composer.past().enumerate().map(|(index, draft)| {
            let words: Vec<&str> = draft.text.split_whitespace().collect();
            Choice::new(index, words.join(" "), "")
        });
        let choices: Vec<_> = choices.collect();
        if choices.is_empty() {
            return Ok(());
        }
        let mut menu = Menu::new(chat::EARLIER_MESSAGES.get(), &chat::MENU_KEYS, choices);
        let chosen = menu.choose(&mut self.session, |_, _| ()).await?.copied();
        let draft = chosen
            .and_then(|index| self.composer.past().nth(index))
            .cloned();
        if let Some(draft) = draft {
            self.composer.set(draft);
        }
        Ok(())
    }

    // ─── Telling ───

    /// Says something for a moment, in place of the status line.
    fn notify(&mut self, text: String) {
        self.notice = Some((text, Instant::now()));
    }

    fn complain(&mut self, error: &anyhow::Error) {
        let message = explain(error);
        if message.is_empty() {
            return;
        }
        let mut line = Line::styled("✗ ", Style::color(Color::Red));
        line.push(message, Style::PLAIN);
        let lines = line.wrapped(self.session.columns(), &Line::from("  "));
        self.finished.extend(lines);
    }

    fn let_go(&mut self) {
        let is_old = |(_, since): &(String, Instant)| since.elapsed() > Duration::from_secs(4);
        if self.notice.as_ref().is_some_and(is_old) {
            self.notice = None;
        }
    }

    fn rule(&mut self, title: &str) {
        let columns = self.session.columns();
        let mut line = Line::styled("── ", Style::DIM);
        line.push(title, Style::BOLD);
        line.push(" ", Style::PLAIN);
        let line = line.truncated(columns);
        let rest = "─".repeat(columns.saturating_sub(line.width()));
        let mut line = line;
        line.push(rest, Style::DIM);
        self.finished.extend([Line::new(), line]);
    }
}

impl Popup {
    fn is_open(&self) -> bool {
        !matches!(self, Popup::None | Popup::Dismissed)
    }
}

async fn update(popup: &mut Popup) {
    match popup {
        Popup::Clips(finder) => finder.update().await,
        _ => std::future::pending().await,
    }
}

/// Commands with what they do beside them.
fn command_entries(commands: &[&'static slash::Command]) -> Vec<Entry<&'static slash::Command>> {
    let names = commands.iter().map(|command| {
        let mut name = Line::from(command.name);
        if let Some(argument) = command.argument {
            name.push(format!(" {argument}"), Style::DIM);
        }
        name
    });
    let names: Vec<Line> = names.collect();
    let room = names.iter().map(Line::width).max().unwrap_or(0);
    let entry = |(command, mut title): (&&'static slash::Command, Line)| {
        title.push(" ".repeat(room - title.width() + 3), Style::PLAIN);
        title.push(command.about.get(), Style::DIM);
        Entry::new(*command, title)
    };
    commands.iter().zip(names).map(entry).collect()
}
