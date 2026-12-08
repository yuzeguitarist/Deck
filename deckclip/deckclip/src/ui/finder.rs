//! Choosing one of many things Deck finds while the person types: clips and chats.

use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use crossterm::event::{Event, KeyCode, KeyEvent, KeyModifiers};
use deckclip_core::{DeckClient, DeckError};
use deckclip_protocol::cmd;
use serde::Deserialize;
use serde_json::json;
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};
use tokio::task::AbortHandle;

use super::{agree, is_interrupt, point_at, search_line, Entry, Field, List, Pointed};
use crate::deck::{ask, ChatSummary, Clip};
use crate::output::ago;
use crate::term::{Color, Cursor, Line, Panel, Session, Style, Theme};
use crate::text::{chat, clips, Text};

/// Typing goes on for this long before Deck is asked.
const PAUSE: Duration = Duration::from_millis(90);

type Found<T> = Result<Vec<Entry<T>>, DeckError>;
type Search<T> = dyn Fn(String) -> Pin<Box<dyn Future<Output = Found<T>> + Send>>;

pub struct Finder<T> {
    query: Field,
    list: List<T>,
    search: Box<Search<T>>,
    is_same: fn(&T, &T) -> bool,
    sender: UnboundedSender<Found<T>>,
    results: UnboundedReceiver<Found<T>>,
    running: Option<AbortHandle>,
    error: Option<DeckError>,
    /// The most rows there were. The dialog does not shrink while the person types.
    tallest: usize,
}

impl Finder<Clip> {
    /// The clips that match `query`, or the newest.
    pub fn clips(deck: &DeckClient, query: &str) -> Self {
        #[derive(Deserialize)]
        struct Page {
            items: Vec<Clip>,
        }
        let deck = deck.clone();
        let search = move |query: String| {
            let deck = deck.clone();
            async move {
                let page: Page = if query.is_empty() {
                    ask(&deck, cmd::CLIPBOARD_LIST, json!({ "limit": 60 })).await?
                } else {
                    let args = json!({ "query": query, "mode": "mixed", "limit": 60 });
                    ask(&deck, cmd::CLIPBOARD_SEARCH, args).await?
                };
                let entry = |clip: Clip| {
                    let detail = format!("{} · {}", clip.app_name, ago(clip.timestamp));
                    let title = clip.one_line();
                    Entry::new(clip, title).detail(detail)
                };
                Ok(page.items.into_iter().map(entry).collect())
            }
        };
        Self::new(query, search, |a, b| a.item_id == b.item_id)
    }
}

impl Finder<ChatSummary> {
    pub fn chats(deck: &DeckClient) -> Self {
        #[derive(Deserialize)]
        struct Page {
            chats: Vec<ChatSummary>,
        }
        let deck = deck.clone();
        let search = move |query: String| {
            let deck = deck.clone();
            async move {
                let args = json!({ "query": query, "limit": 100 });
                let page: Page = ask(&deck, cmd::CHAT_LIST, args).await?;
                let entry = |chat: ChatSummary| {
                    let (title, detail) = (chat.title.clone(), ago(chat.updated));
                    Entry::new(chat, title).detail(detail)
                };
                Ok(page.chats.into_iter().map(entry).collect())
            }
        };
        Self::new("", search, |a, b| a.id == b.id)
    }
}

impl<T: Clone + Send + 'static> Finder<T> {
    fn new<F>(
        query: &str,
        search: impl Fn(String) -> F + 'static,
        is_same: fn(&T, &T) -> bool,
    ) -> Self
    where
        F: Future<Output = Found<T>> + Send + 'static,
    {
        let (sender, results) = unbounded_channel();
        let mut finder = Self {
            query: Field::with(query),
            list: List::new(Vec::new()),
            search: Box::new(move |query| Box::pin(search(query))),
            is_same,
            sender,
            results,
            running: None,
            error: None,
            tallest: 1,
        };
        finder.start(Duration::ZERO);
        finder
    }

    pub fn selected(&self) -> Option<&T> {
        self.list.selected()
    }

    /// Waits for what a search found.
    pub async fn update(&mut self) {
        // The sender is kept beside the receiver, so there is always something to wait for.
        let Some(found) = self.results.recv().await else {
            return;
        };
        self.running = None;
        match found {
            Ok(entries) => {
                self.error = None;
                self.list.replace(entries, self.is_same);
                self.tallest = self.tallest.max(self.list.height());
            }
            Err(error) => self.error = Some(error),
        }
    }

    /// Moves the choice or changes the search; false for other keys.
    pub fn press(&mut self, key: KeyEvent) -> bool {
        if self.list.press(key) {
            return true;
        }
        let before = self.query.text().to_string();
        let is_used = self.query.press(key);
        if self.query.text() != before {
            self.start(PAUSE);
        }
        is_used
    }

    /// Moves the choice only, where the query is typed elsewhere.
    pub fn press_in_list(&mut self, key: KeyEvent) -> bool {
        self.list.press(key)
    }

    pub fn set_query(&mut self, query: &str) {
        if self.query.text() != query {
            self.query = Field::with(query);
            self.start(PAUSE);
        }
    }

    fn start(&mut self, pause: Duration) {
        if let Some(running) = self.running.take() {
            running.abort();
        }
        let search = (self.search)(self.query.text().trim().to_string());
        let sender = self.sender.clone();
        let task = tokio::spawn(async move {
            tokio::time::sleep(pause).await;
            let _ = sender.send(search.await);
        });
        self.running = Some(task.abort_handle());
    }

    /// What was found, in at most `height` rows.
    pub fn lines(&mut self, width: usize, height: usize, theme: Theme) -> Vec<Line> {
        let note = match &self.error {
            Some(error) => error.to_string(),
            None if !self.list.is_empty() => return self.list.lines(width, height, theme),
            None if self.running.is_some() => clips::SEARCHING.to_string(),
            None => clips::NOTHING_FOUND.to_string(),
        };
        vec![Line::styled(format!("  {note}"), Style::DIM).truncated(width)]
    }

    /// Chooses what is in a row that was drawn; false when that is nothing.
    pub fn point(&mut self, row: usize) -> bool {
        self.list.point(row)
    }

    pub fn scroll(&mut self, down: bool) {
        self.list.scroll(down);
    }

    /// Lets the person search and choose. The second value is true when they want it deleted.
    async fn choose(
        &mut self,
        session: &mut Session,
        about: &Dialog<T>,
    ) -> std::io::Result<Option<(T, bool)>> {
        /// The search field and an empty row.
        const ABOVE: usize = 2;
        const PREVIEW: usize = 5;
        loop {
            let (width, room) = session.room();
            let has_preview = room >= 12;
            let below = if has_preview { PREVIEW + 1 } else { 0 };
            let height = self.tallest.clamp(1, room - ABOVE - below);
            let (first, column) = search_line(&self.query, about.hint, width);
            let mut lines = vec![first, Line::new()];
            lines.extend(self.lines(width, height, session.theme));
            lines.resize(ABOVE + height, Line::new());
            if has_preview {
                let rule = "─".repeat(width.saturating_sub(4));
                lines.push(Line::styled(
                    format!("  {rule}"),
                    Style::color(Color::Tone(22)),
                ));
                let text = self.selected().map_or("", about.preview);
                let text = text.trim_matches('\n');
                let room = width.saturating_sub(4);
                let shown = text.lines().take(PREVIEW).flat_map(|line| {
                    let line = Line::styled(line, Style::DIM);
                    line.wrapped(room, &Line::new())
                });
                lines.extend(shown.take(PREVIEW).map(|line| line.after(2)));
                lines.resize(ABOVE + height + below, Line::new());
            }
            let panel = Panel::new(about.title.get())
                .with(lines)
                .keys(about.keys.get())
                .cursor(Some(Cursor { row: 0, column }));
            let place = session.show(panel)?;

            tokio::select! {
                () = self.update() => {}
                event = session.next() => match event? {
                    Event::Key(key) if key.code == KeyCode::Esc || is_interrupt(key) => {
                        return Ok(None);
                    }
                    Event::Key(key) if key.code == KeyCode::Enter => {
                        if let Some(chosen) = self.list.selected().cloned() {
                            return Ok(Some((chosen, false)));
                        }
                    }
                    Event::Key(key) if about.can_delete && is_deletion(key) => {
                        if let Some(chosen) = self.list.selected().cloned() {
                            return Ok(Some((chosen, true)));
                        }
                    }
                    Event::Key(key) => {
                        self.press(key);
                    }
                    Event::Paste(text) => {
                        self.query.insert(&text);
                        self.start(Duration::ZERO);
                    }
                    Event::Mouse(mouse) => match point_at(&mut self.list, place, ABOVE, mouse) {
                        Pointed::Nothing => {}
                        Pointed::Outside => return Ok(None),
                        Pointed::Chosen => {
                            return Ok(self.list.selected().cloned().map(|chosen| (chosen, false)));
                        }
                    },
                    _ => {}
                }
            }
        }
    }
}

/// What a dialog to search in says and does.
struct Dialog<T> {
    title: &'static Text,
    /// In the field while that is empty.
    hint: &'static Text,
    keys: &'static Text,
    /// Shown below the list.
    preview: fn(&T) -> &str,
    can_delete: bool,
}

fn is_deletion(key: KeyEvent) -> bool {
    key.code == KeyCode::Char('d') && key.modifiers == KeyModifiers::CONTROL
}

pub async fn choose_clip(
    session: &mut Session,
    deck: &DeckClient,
    query: &str,
) -> std::io::Result<Option<Clip>> {
    let about = Dialog {
        title: &clips::HISTORY,
        hint: &clips::SEARCH_HERE,
        keys: &clips::PICK_KEYS,
        preview: |clip: &Clip| &clip.text,
        can_delete: false,
    };
    let chosen = Finder::clips(deck, query).choose(session, &about).await?;
    Ok(chosen.map(|(clip, _)| clip))
}

/// Lets the person choose a chat, and delete others on the way. `deleted` gets the ids of those.
pub async fn choose_chat(
    session: &mut Session,
    deck: &DeckClient,
    deleted: &mut Vec<String>,
) -> anyhow::Result<Option<ChatSummary>> {
    let about = Dialog {
        title: &chat::CHATS,
        hint: &chat::SEARCH_CHATS,
        keys: &chat::CHATS_KEYS,
        preview: |chat: &ChatSummary| &chat.snippet,
        can_delete: true,
    };
    let mut finder = Finder::chats(deck);
    loop {
        let Some((chosen, is_to_go)) = finder.choose(session, &about).await? else {
            return Ok(None);
        };
        if !is_to_go {
            return Ok(Some(chosen));
        }
        let title = chat::DELETE_CHAT.get();
        let lines = [
            Line::from(chosen.title.as_str()),
            Line::styled(chat::CANNOT_UNDO.get(), Style::DIM),
        ];
        if agree(session, title, &lines, chat::DELETE_KEYS.get()).await? {
            let args = json!({ "chat": chosen.id });
            deck.request(cmd::CHAT_DELETE, args).await?;
            deleted.push(chosen.id);
        }
        finder.start(Duration::ZERO);
    }
}
