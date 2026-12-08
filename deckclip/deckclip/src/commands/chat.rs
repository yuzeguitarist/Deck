//! Chatting with the AI in the terminal. The chats are Deck's: the app shows them too, with the same
//! accounts and models, and one begun here goes on there.

mod actions;
mod approval;
mod block;
mod composer;
mod draw;
mod home;
mod input;
mod input_layout;
#[cfg(test)]
mod input_layout_tests;
mod shell;
mod slash;
mod tools;
mod transcript;

use std::collections::VecDeque;
use std::time::{Duration, Instant};

use anyhow::Result;
use crossterm::event::{Event, KeyCode, KeyEvent};
use deckclip_core::{DeckClient, DeckError, Exchange, Message};
use deckclip_protocol::cmd;
use serde_json::json;
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};
use tokio::task::AbortHandle;
use tokio::time::{timeout, timeout_at, Interval, MissedTickBehavior};

use super::accounts;
use super::ask::{attachments, options, short};
use crate::cli::{ChatArgs, Permissions};
use crate::completion_sound;
use crate::deck::{self, ask, Attachment, Chat, Clipboard, Context, Model, State, Turn, TurnEvent};
use crate::output::{self, explain};
use crate::term::{Color, Line, Session, Style};
use crate::text::chat;
use crate::ui::{duration, Field, Finder, List, Menu, Step, FRAME};
use approval::Card;
use block::{Block, Content};
use composer::{Composer, Draft};
use draw::Places;
use home::Home;
use input::Pointer;
use slash::Action;
use transcript::Transcript;

/// How long a second ctrl+c or esc belongs to the first.
const AGAIN: Duration = Duration::from_secs(2);
/// How long a status message is shown.
const NOTICE: Duration = Duration::from_secs(4);
/// How long the offer to attach a copied item is shown.
const OFFER: Duration = Duration::from_secs(8);
/// Maximum delay before the start page is drawn.
const HOME_PATIENCE: Duration = Duration::from_millis(150);
/// How often Deck is looked for after it quit.
const RECONNECT: Duration = Duration::from_secs(2);
/// Interval of `chat.prepare` requests while the person types.
const PREPARE: Duration = Duration::from_secs(15);
/// Approval cards appear only after this pause in typing, so that a keystroke cannot answer one by
/// accident.
const CALM: Duration = Duration::from_millis(900);
/// Silence after which the status says that Deck is waiting for the model.
const SILENCE: Duration = Duration::from_secs(20);
/// Interval at which buffered text is revealed.
const PACE: Duration = Duration::from_millis(33);
/// Maximum number of events that are handled before a redraw.
const AT_ONCE: usize = 64;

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
    view.home.version = version["version"].as_str().unwrap_or_default().to_string();
    view.attached = attached;
    view.fill_home().await?;
    view.draw()?;
    if args.resume.as_deref() == Some("") {
        view.resume().await?;
    }
    if let Some(chat) = resumed {
        view.show(chat);
    }
    if !view.state.selection.usable && view.options.model.is_none() {
        view.run_action(Action::Login, "").await?;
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
    /// When Deck was last told that a message is being written.
    prepared: Option<Instant>,

    /// What the command line said about every message.
    options: Turn,
    /// Other permissions than Deck's, for this session.
    permissions: Option<Permissions>,
    chat: Option<OpenChat>,
    context: Context,
    transcript: Transcript,
    home: Home,

    composer: Composer,
    popup: Popup,
    /// What the next message takes along besides what its text mentions.
    attached: Vec<Attachment>,
    /// The message that is being written again.
    editing: Option<Editing>,
    /// What is searched for in the chat, and how many places have it.
    search: Option<(Field, usize)>,
    /// A message put aside for later.
    stash: Option<Draft>,

    answer: Option<Answering>,
    /// Set while another client's turn is running in this chat.
    is_answered_elsewhere: bool,
    approvals: VecDeque<Card>,
    /// When the person last wrote something.
    wrote: Option<Instant>,
    /// Messages written while an answer is.
    queue: VecDeque<Draft>,
    /// Something else that takes a while: a command, or summarizing.
    work: Option<Work>,

    notice: Option<(Line, Instant)>,
    /// What was copied elsewhere can be attached: which clip that is, and since when it is offered.
    offer: Option<(deck::Clip, Instant)>,
    /// The clip that was the newest when the person was here last.
    seen: Option<i64>,
    /// The key that does something when pressed again.
    armed: Option<(KeyCode, Instant)>,
    places: Places,
    pointer: Pointer,
    has_sound: bool,
    has_focus: bool,
    is_done: bool,
    sender: UnboundedSender<Job>,
    jobs: UnboundedReceiver<Job>,
    /// Timers for animations and for revealing buffered text.
    clock: Interval,
    pace: Interval,
}

struct OpenChat {
    id: String,
    title: String,
    model: Model,
}

struct Answering {
    exchange: Exchange,
    /// Text that has arrived and is not shown yet.
    arriving: String,
    started: Instant,
    /// When something came last.
    heard: Instant,
    /// What it is doing, where that is not to be seen in the chat.
    doing: Doing,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Doing {
    Thinking,
    Writing,
    Summarizing,
}

struct Editing {
    /// Message id assigned by Deck.
    id: String,
    /// Its place in the transcript.
    block: usize,
    /// What was being written before.
    before: Draft,
}

struct Work {
    about: String,
    started: Instant,
    task: AbortHandle,
}

/// What is shown above the composer.
enum Popup {
    None,
    Commands(List<&'static slash::Command>),
    Clips(Box<Finder<deck::Clip>>),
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
    /// The newest chats.
    Recent(Vec<deck::ChatSummary>),
    /// What was copied last.
    Newest(Option<deck::Clip>),
    /// An answer that was being written when the chat was opened is complete.
    Elsewhere(Box<Result<Chat, DeckError>>),
    /// A command ended.
    Shell(Result<shell::Output>),
    Compacted(Box<Result<Chat, DeckError>>),
    /// Something was copied, or not.
    Copied(Result<(), DeckError>),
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

async fn update(popup: &mut Popup) {
    match popup {
        Popup::Clips(finder) => finder.update().await,
        _ => std::future::pending().await,
    }
}

impl ChatView {
    fn new(deck: DeckClient, state: State, options: Turn) -> Result<Self> {
        let (sender, jobs) = unbounded_channel();
        let permissions = options.permissions.map(Permissions::named);
        let view = Self {
            deck,
            session: Session::start_full()?,
            state,
            states: None,
            prepared: None,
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
            transcript: Transcript::default(),
            home: Home::default(),
            composer: Composer::new(),
            popup: Popup::None,
            attached: Vec::new(),
            editing: None,
            search: None,
            stash: None,
            answer: None,
            is_answered_elsewhere: false,
            approvals: VecDeque::new(),
            wrote: None,
            queue: VecDeque::new(),
            work: None,
            notice: None,
            offer: None,
            seen: None,
            armed: None,
            places: Places::default(),
            pointer: Pointer::default(),
            has_sound: true,
            has_focus: true,
            is_done: false,
            sender,
            jobs,
            clock: every(FRAME),
            pace: every(PACE),
        };
        view.ask_for_past();
        view.ask_for_recent();
        Ok(view)
    }

    async fn run(&mut self) -> Result<()> {
        while !self.is_done {
            self.draw()?;
            let Some(event) = self.next_event().await? else {
                continue;
            };
            self.handle(event).await?;
            for _ in 0..AT_ONCE {
                let Some(event) = self.session.next_now().await? else {
                    break;
                };
                self.handle(event).await?;
            }
        }
        Ok(())
    }

    /// Returns the next input event, or None after handling another event.
    async fn next_event(&mut self) -> Result<Option<Event>> {
        self.stay_connected().await;
        let answer = self.answer.as_ref();
        let is_arriving = answer.is_some_and(|it| !it.arriving.is_empty());
        let is_moving = self.is_busy()
            || self.notice.is_some()
            || self.offer.is_some()
            || self.states.is_none()
            || self.pointer.is_scrolling()
            || !self.approvals.is_empty() && !self.has_card()
            || self.session.owes_picture()
            || self.transcript.is_empty() && self.home.is_moving();
        tokio::select! {
            event = self.session.next() => return Ok(Some(event?)),
            message = next_of(&mut self.answer) => self.take(message).await?,
            state = next_state(&mut self.states) => self.take_state(state),
            Some(job) = self.jobs.recv() => self.finish_job(job).await?,
            () = update(&mut self.popup) => {}
            _ = self.pace.tick(), if is_arriving => self.show_arriving(false),
            _ = self.clock.tick(), if is_moving => self.tick(),
        }
        Ok(None)
    }

    /// Runs a modal menu. Background events are still handled.
    async fn choose<T: Clone>(
        &mut self,
        menu: &mut Menu<T>,
        press: impl Fn(&mut Menu<T>, KeyEvent),
    ) -> Result<Option<T>> {
        loop {
            let (page, _) = self.page();
            self.session.put_behind(page);
            menu.draw(&mut self.session)?;
            let Some(event) = self.next_event().await? else {
                continue;
            };
            match menu.step(event, &press) {
                Step::Go => {}
                Step::Cancel => return Ok(None),
                Step::Choose => return Ok(menu.selected().map(|choice| choice.value.clone())),
            }
        }
    }

    /// Whether an approval card is visible. It is withheld while the person types.
    fn has_card(&self) -> bool {
        !self.approvals.is_empty() && self.wrote.is_none_or(|at| at.elapsed() >= CALM)
    }

    /// Whether something goes on that the person can wait for or stop.
    fn is_busy(&self) -> bool {
        self.answer.is_some() || self.work.is_some() || self.is_answered_elsewhere
    }

    fn tick(&mut self) {
        let is_old = |(_, since): &(Line, Instant)| since.elapsed() > NOTICE;
        if self.notice.as_ref().is_some_and(is_old) {
            self.notice = None;
        }
        let is_over = |(_, since): &(deck::Clip, Instant)| since.elapsed() > OFFER;
        if self.offer.as_ref().is_some_and(is_over) {
            self.offer = None;
        }
        self.scroll_while_marking();
    }

    /// Says how to come back.
    fn leave(self) -> Result<()> {
        let mut last = Vec::new();
        if let Some(chat) = &self.chat {
            let mut line = Line::styled(format!("{} ", chat::COME_BACK), Style::DIM);
            line.push(format!("deckclip -r {}", short(&chat.id)), Style::PLAIN);
            last.push(line);
        }
        self.session.finish(&last)?;
        Ok(())
    }

    // ─── What Deck says ───

    fn ask_for_past(&self) {
        #[derive(serde::Deserialize)]
        struct Past {
            prompts: Vec<String>,
        }
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            if let Ok(found) = ask::<Past>(&deck, cmd::CHAT_PROMPTS, json!({})).await {
                let _ = sender.send(Job::Past(found.prompts));
            }
        });
    }

    fn ask_for_recent(&self) {
        #[derive(serde::Deserialize)]
        struct Page {
            chats: Vec<deck::ChatSummary>,
        }
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let args = json!({ "limit": home::RECENT });
            if let Ok(page) = ask::<Page>(&deck, cmd::CHAT_LIST, args).await {
                let _ = sender.send(Job::Recent(page.chats));
            }
            ask_for_newest(&deck, &sender).await;
        });
    }

    /// Waits a moment for what the start page shows, so that it does not move once it is there.
    async fn fill_home(&mut self) -> Result<()> {
        let until = tokio::time::Instant::now() + HOME_PATIENCE;
        let mut missing = 2;
        while missing > 0 {
            let Ok(Some(job)) = timeout_at(until, self.jobs.recv()).await else {
                break;
            };
            missing -= usize::from(matches!(job, Job::Recent(_) | Job::Newest(_)));
            self.finish_job(job).await?;
        }
        self.home.begin();
        Ok(())
    }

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
                self.end_with(String::new(), false);
                self.take_back_queue();
                return Ok(());
            }
        };
        if !matches!(event, TurnEvent::Text(_)) {
            self.show_arriving(true);
        }
        if let Some(answer) = &mut self.answer {
            answer.heard = Instant::now();
        }
        match event {
            TurnEvent::Chat(started) => {
                self.session.set_title(&format!("● {}", started.title))?;
                self.take_in(started);
            }
            TurnEvent::Text(text) => {
                if let Some(answer) = &mut self.answer {
                    answer.arriving.push_str(&text);
                    answer.doing = Doing::Writing;
                }
            }
            TurnEvent::Tool(call) => {
                self.set_doing(Doing::Thinking);
                self.transcript.show_call(&call);
            }
            TurnEvent::Compacting { active, count } => {
                self.set_doing(if active {
                    Doing::Summarizing
                } else {
                    Doing::Thinking
                });
                if let Some(count) = count {
                    let text = chat::SUMMARIZED.fill(&[&count]);
                    self.transcript.push(Content::Divider(text));
                }
            }
            TurnEvent::Approval(approval) => {
                self.approvals.push_back(Card::new(approval));
                self.session.ring()?;
            }
            TurnEvent::Done(answer) => {
                self.context = answer.context;
                let took = self.end_answer().unwrap_or_default();
                let about = format!("{} · {}", self.model(), exactly(took));
                self.end_with(about, true);
                if self.has_sound {
                    completion_sound::play();
                }
                if !self.has_focus && took > AGAIN {
                    self.session.ring()?;
                }
                if let Some(next) = self.queue.pop_front() {
                    self.send(next).await?;
                }
            }
        }
        Ok(())
    }

    /// Deck has the message and says what it is called.
    fn take_in(&mut self, started: deck::StartedChat) {
        let sent = started.message;
        self.transcript.change(|block| match &mut block.content {
            Content::Message { id, .. } => {
                id.clone_from(&sent);
                true
            }
            _ => false,
        });
        self.chat = Some(OpenChat {
            id: started.id,
            title: started.title,
            model: started.model,
        });
    }

    /// Reveals buffered text at an even pace. The pace grows with the buffer, so the display never
    /// falls far behind.
    fn show_arriving(&mut self, all: bool) {
        let Some(answer) = &mut self.answer else {
            return;
        };
        let count = answer.arriving.chars().count();
        let shown = if all { count } else { (count * 3 / 10).max(3) };
        let end = answer.arriving.char_indices().nth(shown);
        let end = end.map_or(answer.arriving.len(), |(at, _)| at);
        let text: String = answer.arriving.drain(..end).collect();
        self.transcript.write(&text);
    }

    fn set_doing(&mut self, doing: Doing) {
        if let Some(answer) = &mut self.answer {
            answer.doing = doing;
        }
    }

    /// Nothing more is written. Returns how long the answer took.
    fn end_answer(&mut self) -> Option<Duration> {
        self.show_arriving(true);
        self.approvals.clear();
        self.transcript.complete();
        // Tools that still ran have been stopped, too.
        while self.transcript.change(|block| match &mut block.content {
            Content::Tools(calls) if tools::is_running(calls) => {
                for call in calls.iter_mut().filter(|call| call.state == "running") {
                    call.state = "stopped".into();
                }
                true
            }
            _ => false,
        }) {}
        let title = self.chat.as_ref().map_or("Deck", |chat| &chat.title);
        let _ = self.session.set_title(title);
        self.answer.take().map(|answer| answer.started.elapsed())
    }

    /// Says below the answer what it is, and what can be done with it.
    fn end_with(&mut self, about: String, has_answer: bool) {
        self.transcript.push(Content::End {
            about,
            has_answer,
            is_last: true,
        });
    }

    /// Whether there is something below the last message.
    fn has_answer(&self) -> bool {
        let blocks = self.transcript.blocks().iter().rev();
        let mut answer = blocks.take_while(|block| !block.is_message());
        answer.any(|block| matches!(block.content, Content::Answer(_)))
    }

    async fn finish_job(&mut self, job: Job) -> Result<()> {
        match job {
            Job::Past(texts) => self.composer.set_past(&texts),
            Job::Recent(chats) => self.home.set_recent(chats),
            Job::Newest(clip) => {
                let newest = clip.as_ref().map(|clip| clip.item_id);
                if let Some(clip) = clip
                    .clone()
                    .filter(|_| self.seen.is_some() && newest > self.seen)
                {
                    self.offer = Some((clip, Instant::now()));
                }
                self.seen = newest.or(self.seen);
                self.home.set_newest(clip);
            }
            Job::Clipboard(Ok(Clipboard::Text(text))) => self.composer.paste(&text),
            Job::Clipboard(Ok(Clipboard::Attachment(attachment))) => {
                let name = attachment.display_text.clone();
                self.composer.attach(attachment, &name);
            }
            Job::Attachment(Ok(attachment), name) => self.composer.attach(attachment, &name),
            Job::Clipboard(Err(error)) => self.warn(explain(&error.into())),
            Job::Attachment(Err(error), _) => self.warn(explain(&error)),
            Job::Copied(Ok(())) => self.say(chat::TEXT_COPIED.get()),
            Job::Copied(Err(error)) => self.warn(explain(&error.into())),
            Job::Elsewhere(result) => {
                self.is_answered_elsewhere = false;
                match *result {
                    Ok(chat) if self.chat.as_ref().is_some_and(|it| it.id == chat.id) => {
                        self.show(chat);
                        if !self.is_busy() {
                            if let Some(next) = self.queue.pop_front() {
                                self.send(next).await?;
                            }
                        }
                    }
                    Ok(_) => {}
                    Err(error) => {
                        self.complain(&error.into());
                        self.take_back_queue();
                    }
                }
            }
            Job::Shell(result) => {
                if self.work.take().is_none() {
                    return Ok(());
                }
                self.take_output(result);
                if let Some(next) = self.queue.pop_front() {
                    self.send(next).await?;
                }
            }
            Job::Compacted(result) => {
                // Another chat was opened while this one came in.
                if self.work.take().is_none() {
                    return Ok(());
                }
                match *result {
                    Ok(chat) => self.show(chat),
                    Err(error) => {
                        self.complain(&error.into());
                        self.take_back_queue();
                    }
                }
                if let Some(next) = self.queue.pop_front() {
                    self.send(next).await?;
                }
            }
        }
        Ok(())
    }

    // ─── Sending ───

    async fn send(&mut self, draft: Draft) -> Result<()> {
        let mut attachments = std::mem::take(&mut self.attached);
        attachments.extend(draft.attachments());
        let mut turn = self.options.clone();
        if let Some(editing) = self.editing.take() {
            self.transcript.cut(editing.block);
            turn.instead = Some(editing.id);
            self.composer.set(editing.before);
        }
        turn.text = draft.text.trim().to_string();
        turn.attachments = attachments;
        self.ask_for_answer(turn).await
    }

    /// Sends a message and waits for the answer from here on.
    async fn ask_for_answer(&mut self, mut turn: Turn) -> Result<()> {
        turn.chat = self.chat.as_ref().map(|chat| chat.id.clone());
        turn.permissions = Some(self.permissions().name());
        self.transcript.change(|block| match &mut block.content {
            Content::End { is_last, .. } => std::mem::take(is_last),
            _ => false,
        });
        self.transcript.push(Content::Message {
            id: turn.instead.clone(),
            text: turn.text.clone(),
            attachments: turn.attachments.clone(),
        });
        self.transcript.choose(None);
        self.transcript.go_to_end();
        match deck::send(&self.deck, &turn).await {
            Ok(exchange) => {
                self.answer = Some(Answering {
                    exchange,
                    arriving: String::new(),
                    started: Instant::now(),
                    heard: Instant::now(),
                    doing: Doing::Thinking,
                });
            }
            Err(error) => self.complain(&error.into()),
        }
        Ok(())
    }

    /// Has Deck get the model ready while the message is being written, so its answer comes sooner.
    fn prepare(&mut self) {
        let is_recent = |at: Instant| at.elapsed() < PREPARE;
        if self.is_busy()
            || self.options.model.is_some()
            || self.composer.text().starts_with('/')
            || self.prepared.is_some_and(is_recent)
        {
            return;
        }
        self.prepared = Some(Instant::now());
        let args = match &self.chat {
            Some(chat) => json!({ "chat": chat.id }),
            None => json!({}),
        };
        let deck = self.deck.clone();
        tokio::spawn(async move { deck.request(cmd::CHAT_PREPARE, args).await });
    }

    /// Ends the answer. What there is of it stays in the chat.
    async fn stop(&mut self) -> Result<()> {
        if let Some(chat) = &self.chat {
            // Deck has saved the rest when this is answered, so the next message finds it.
            let args = json!({ "chat": chat.id });
            let _ = self.deck.request(cmd::CHAT_STOP, args).await;
            self.take_rest().await;
        }
        self.is_answered_elsewhere = false;
        if self.end_answer().is_some() {
            let blocks = self.transcript.blocks();
            let is_free = self.composer.is_empty() && self.queue.is_empty();
            match blocks.last().map(|last| &last.content) {
                // Nothing came of it yet: the message is the person's again.
                Some(Content::Message { id, text, .. }) if is_free => {
                    let (index, is_known, text) = (blocks.len() - 1, id.is_some(), text.clone());
                    if is_known {
                        self.edit_message(index);
                    } else {
                        self.transcript.cut(index);
                        self.composer.set(text.as_str().into());
                    }
                }
                _ => self.end_with(chat::STOPPED.to_string(), self.has_answer()),
            }
        }
        self.take_back_queue();
        Ok(())
    }

    /// Shows what there was of the answer when it was stopped.
    async fn take_rest(&mut self) {
        while self.answer.is_some() {
            let Ok(message) = timeout(PACE * 5, next_of(&mut self.answer)).await else {
                return;
            };
            match message.and_then(TurnEvent::read) {
                Ok(Some(TurnEvent::Tool(call))) => self.transcript.show_call(&call),
                Ok(Some(TurnEvent::Chat(started))) => self.take_in(started),
                Ok(Some(TurnEvent::Done(_))) | Err(_) => return,
                Ok(_) => {}
            }
        }
    }

    /// Sends the first of the waiting messages instead of waiting for the answer to end.
    async fn send_next_now(&mut self) -> Result<()> {
        let Some(next) = self.queue.pop_front() else {
            return Ok(());
        };
        let others = std::mem::take(&mut self.queue);
        self.stop().await?;
        self.queue = others;
        self.send(next).await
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

    /// The model that answers, with how hard it thinks.
    fn model(&self) -> String {
        let Some(asked) = &self.options.model else {
            return accounts::describe(&self.state);
        };
        match &self.chat {
            Some(chat) if !chat.model.model_name.is_empty() => chat.model.model_name.clone(),
            _ => asked.clone(),
        }
    }

    // ─── Telling ───

    /// Says for a moment that something was done.
    fn say(&mut self, text: &str) {
        let mut line = Line::styled("✓ ", Style::color(Color::Green));
        line.push(text, Style::PLAIN);
        self.notice = Some((line, Instant::now()));
    }

    /// Says for a moment what is to be known.
    fn mention(&mut self, text: &str) {
        self.notice = Some((Line::from(text), Instant::now()));
    }

    /// Says for a moment that something could not be done.
    fn warn(&mut self, text: String) {
        let mut line = Line::styled("! ", Style::color(Color::Yellow));
        line.push(text, Style::PLAIN);
        self.notice = Some((line, Instant::now()));
    }

    /// Puts what went wrong in the chat, where it can be read for as long as it takes.
    fn complain(&mut self, error: &anyhow::Error) {
        let message = explain(error);
        if !message.is_empty() {
            let note = Block::note("✗", Style::color(Color::Red), message);
            self.transcript.push_block(note);
        }
    }
}

/// Asks which clip is the newest.
async fn ask_for_newest(deck: &DeckClient, sender: &UnboundedSender<Job>) {
    #[derive(serde::Deserialize)]
    struct Newest {
        clip: Option<deck::Clip>,
    }
    if let Ok(newest) = ask::<Newest>(deck, cmd::CHAT_NEWEST, json!({})).await {
        let _ = sender.send(Job::Newest(newest.clip));
    }
}

fn every(period: Duration) -> Interval {
    let mut interval = tokio::time::interval(period);
    interval.set_missed_tick_behavior(MissedTickBehavior::Delay);
    interval
}

/// How long something took that is over.
fn exactly(took: Duration) -> String {
    if took < Duration::from_secs(10) {
        format!("{:.1}s", took.as_secs_f32())
    } else {
        duration(took)
    }
}

impl Popup {
    fn is_open(&self) -> bool {
        !matches!(self, Popup::None | Popup::Dismissed)
    }
}
