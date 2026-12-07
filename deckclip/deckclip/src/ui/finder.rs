//! Choosing one of many things Deck finds while the person types: clips and chats.

use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use crossterm::event::{Event, KeyCode, KeyEvent};
use deckclip_core::{DeckClient, DeckError};
use deckclip_protocol::cmd;
use serde::Deserialize;
use serde_json::json;
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};
use tokio::task::AbortHandle;

use super::{is_interrupt, search_line, Entry, Field, List};
use crate::deck::{ask, ChatSummary, Clip};
use crate::output::ago;
use crate::term::{Cursor, Line, Session, Style, Theme};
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

impl<T: Send + 'static> Finder<T> {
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

    /// Lets the person search and choose. `preview` is shown below the list.
    async fn choose(
        mut self,
        session: &mut Session,
        hint: &Text,
        preview: fn(&T) -> &str,
    ) -> std::io::Result<Option<T>> {
        loop {
            let (columns, rows) = (session.columns(), session.rows());
            let (first, column) = search_line(&self.query, hint, columns);
            let mut live = vec![first];
            live.extend(self.lines(columns, (rows / 2).clamp(3, 14), session.theme));
            let text = self.selected().map_or("", preview).trim_matches('\n');
            if !text.is_empty() && rows >= 18 {
                live.push(Line::styled("─".repeat(columns), Style::DIM));
                let mut shown: Vec<Line> = text.lines().take(6).map(Line::from).collect();
                shown.resize(6, Line::new());
                live.extend(shown.into_iter().map(|line| line.truncated(columns)));
            }
            live.push(Line::styled(clips::PICK_KEYS.get(), Style::DIM).truncated(columns));
            session.draw_dialog(live, Some(Cursor { row: 0, column }))?;

            tokio::select! {
                () = self.update() => {}
                event = session.next() => match event? {
                    Event::Key(key) if key.code == KeyCode::Esc || is_interrupt(key) => {
                        return Ok(None);
                    }
                    Event::Key(key) if key.code == KeyCode::Enter => {
                        if let Some(chosen) = self.list.take_selected() {
                            return Ok(Some(chosen));
                        }
                    }
                    Event::Key(key) => {
                        self.press(key);
                    }
                    Event::Paste(text) => {
                        self.query.insert(&text);
                        self.start(Duration::ZERO);
                    }
                    _ => {}
                }
            }
        }
    }
}

pub async fn choose_clip(
    session: &mut Session,
    deck: &DeckClient,
    query: &str,
) -> std::io::Result<Option<Clip>> {
    let finder = Finder::clips(deck, query);
    let preview: fn(&Clip) -> &str = |clip| &clip.text;
    finder.choose(session, &clips::SEARCH_HERE, preview).await
}

pub async fn choose_chat(
    session: &mut Session,
    deck: &DeckClient,
) -> std::io::Result<Option<ChatSummary>> {
    let finder = Finder::chats(deck);
    let preview: fn(&ChatSummary) -> &str = |chat| &chat.snippet;
    finder.choose(session, &chat::SEARCH_CHATS, preview).await
}
