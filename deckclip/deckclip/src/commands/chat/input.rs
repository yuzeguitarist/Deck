//! Keys, the mouse, and what is pasted or dropped.

use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use anyhow::Result;
use crossterm::event::{
    Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseButton, MouseEvent, MouseEventKind,
};

use super::approval::Reply;
use super::block::{COPY_ANSWER, TRY_AGAIN};
use super::draw::{Spot, Target};
use super::home::Start;
use super::slash::{self, Action};
use super::transcript::Unit;
use super::{ChatView, Job, Popup, AGAIN};
use crate::deck;
use crate::markdown::{code_blocks, COPY_CODE};
use crate::term::{Line, Place, Style};
use crate::text::chat;
use crate::ui::{is_interrupt, Entry, Finder, List};

/// Clicks closer together than this are one.
const CLICKS: Duration = Duration::from_millis(400);
const WHEEL: isize = 3;

/// What the mouse is doing.
#[derive(Default)]
pub struct Pointer {
    /// Where it is, as row and column.
    pub at: (usize, usize),
    pressed: Option<Pressed>,
    /// The last click, and how many there were in a row.
    clicks: Option<(Instant, (usize, usize), usize)>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Pressed {
    Transcript,
    Composer,
    Bar,
}

impl Pointer {
    /// Whether the conversation moves because the mouse holds its edge.
    pub fn is_scrolling(&self) -> bool {
        self.pressed == Some(Pressed::Transcript)
    }

    fn count(&mut self, at: (usize, usize)) -> Unit {
        let count = match self.clicks {
            Some((when, place, count)) if place == at && when.elapsed() < CLICKS => count % 3 + 1,
            _ => 1,
        };
        self.clicks = Some((Instant::now(), at, count));
        match count {
            1 => Unit::Character,
            2 => Unit::Word,
            _ => Unit::Line,
        }
    }
}

impl ChatView {
    pub(super) async fn handle(&mut self, event: Event) -> Result<()> {
        match event {
            Event::Key(key) if key.kind != KeyEventKind::Release => self.press(key).await?,
            Event::Mouse(mouse) => self.point(mouse).await?,
            Event::Paste(text) => self.paste(&text),
            Event::FocusGained => {
                self.has_focus = true;
                self.session.renew_picture();
                let (deck, sender) = (self.deck.clone(), self.sender.clone());
                tokio::spawn(async move { super::ask_for_newest(&deck, &sender).await });
            }
            Event::FocusLost => self.has_focus = false,
            _ => {}
        }
        Ok(())
    }

    // ─── Keys ───

    async fn press(&mut self, key: KeyEvent) -> Result<()> {
        let armed = self
            .armed
            .take()
            .filter(|(_, since)| since.elapsed() < AGAIN);
        let is_second = armed.is_some_and(|(code, _)| code == key.code);
        self.notice = None;
        self.home.has_keys &= self.transcript.is_empty();
        if slash::with_key(key) == Some(Action::Clipboard) {
            self.offer = None;
        }
        if self.move_view(key) {
            return Ok(());
        }
        let has_card = self.has_card();
        if let Some(card) = self.approvals.front_mut().filter(|_| has_card) {
            if slash::with_key(key) == Some(Action::Details) {
                card.toggle();
            } else if let Some(reply) = card.press(key) {
                self.answer_card(reply).await?;
            }
            return Ok(());
        }
        if self.search.is_some() {
            self.press_search(key);
            return Ok(());
        }
        if self.transcript.chosen().is_some() && self.press_reading(key).await? {
            return Ok(());
        }
        if self.home.has_keys && self.press_home(key).await? {
            return Ok(());
        }
        if self.popup.is_open() && self.press_popup(key).await? {
            return Ok(());
        }
        let control = key.modifiers == KeyModifiers::CONTROL;
        match key.code {
            KeyCode::Esc => self.interrupt(key, is_second).await?,
            KeyCode::Char('c') if control => self.interrupt(key, is_second).await?,
            // With text before the cursor it deletes what is after it.
            KeyCode::Char('d') if control && !self.composer.is_empty() => self.edit(key),
            KeyCode::Char('p') if control => self.choose_action().await?,
            KeyCode::Char('r') if control => self.search_past().await?,
            KeyCode::Char('s') if control => self.put_aside(),
            KeyCode::Char('l') if control => self.session.redraw()?,
            KeyCode::Char('z') if control => self.session.suspend()?,
            KeyCode::Char('c' | 'x') if key.modifiers.contains(KeyModifiers::SUPER) => {
                self.copy_selected(key.code == KeyCode::Char('x'));
            }
            KeyCode::BackTab => self.permissions = Some(self.permissions().next()),
            KeyCode::Tab if self.composer.is_empty() => self.start_reading(),
            KeyCode::Char('?') if self.composer.is_empty() => {
                self.run_action(Action::Help, "").await?;
            }
            KeyCode::Enter if key.modifiers.is_empty() => self.enter().await?,
            KeyCode::Down if self.composer.is_empty() && self.transcript.is_empty() => {
                self.home.has_keys = true;
            }
            KeyCode::Up if self.composer.is_empty() && !self.queue.is_empty() => {
                self.take_from_queue(self.queue.len() - 1);
            }
            _ => match slash::with_key(key) {
                Some(action) => self.run_action(action, "").await?,
                None => self.edit(key),
            },
        }
        Ok(())
    }

    fn edit(&mut self, key: KeyEvent) {
        let before = self.composer.text().to_string();
        self.composer.press(key, self.places.text.width);
        if self.composer.text() != before {
            self.wrote = Some(Instant::now());
            self.update_popup();
            self.prepare();
        }
    }

    /// Moves the conversation, whatever else the keys are for.
    fn move_view(&mut self, key: KeyEvent) -> bool {
        if self.popup.is_open() {
            return false;
        }
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        let alt = key.modifiers.contains(KeyModifiers::ALT);
        match key.code {
            KeyCode::PageUp => self.transcript.page(false),
            KeyCode::PageDown => self.transcript.page(true),
            KeyCode::Home if control => self.transcript.go_to_start(),
            KeyCode::End if control => self.transcript.go_to_end(),
            KeyCode::Up if alt => self.transcript.go_to_message(false),
            KeyCode::Down if alt => self.transcript.go_to_message(true),
            _ => return false,
        }
        true
    }

    /// Handles esc and ctrl+c, which end the innermost state.
    async fn interrupt(&mut self, key: KeyEvent, is_second: bool) -> Result<()> {
        if self.transcript.unmark() {
            return Ok(());
        }
        if self.work.is_some() {
            self.stop_work();
            return Ok(());
        }
        if self.answer.is_some() || self.is_answered_elsewhere {
            return self.stop().await;
        }
        if self.editing.is_some() {
            self.end_editing();
            return Ok(());
        }
        let is_esc = key.code == KeyCode::Esc;
        if !self.composer.is_empty() || !self.attached.is_empty() {
            if is_second || !is_esc {
                self.composer.take();
                self.attached.clear();
                self.popup = Popup::None;
                return Ok(());
            }
            self.mention(chat::ESC_CLEARS.get());
        } else if is_esc {
            if is_second {
                self.choose_message();
                return Ok(());
            }
            if !self.transcript.is_empty() {
                self.mention(chat::ESC_EDITS.get());
            }
        } else if is_second {
            self.is_done = true;
            return Ok(());
        } else {
            self.mention(chat::AGAIN_QUITS.get());
        }
        self.armed = Some((key.code, Instant::now()));
        Ok(())
    }

    async fn enter(&mut self) -> Result<()> {
        // A backslash before return breaks the line, in terminals that cannot tell shift+return.
        if self.composer.text().ends_with('\\') {
            let key = |code| KeyEvent::new(code, KeyModifiers::NONE);
            let width = self.places.text.width;
            self.composer.press(key(KeyCode::Backspace), width);
            self.composer.press(key(KeyCode::Enter), width);
            return Ok(());
        }
        if let Some((action, argument)) = slash::parse(self.composer.text()) {
            let argument = argument.to_string();
            self.composer.take();
            return self.run_action(action, &argument).await;
        }
        if self.composer.text().trim().is_empty() && self.attached.is_empty() {
            if self.answer.is_some() && !self.queue.is_empty() {
                return self.send_next_now().await;
            }
            return Ok(());
        }
        let draft = self.composer.take();
        self.popup = Popup::None;
        let command = draft.text.trim().strip_prefix('!').map(str::trim);
        if let Some(command) = command.filter(|command| !command.is_empty()) {
            if self.is_busy() {
                self.mention(chat::AFTER_THIS.get());
                self.composer.set(draft);
                return Ok(());
            }
            self.run_shell(command);
            return Ok(());
        }
        if self.editing.is_some() && self.is_busy() {
            self.stop().await?;
        } else if self.is_busy() {
            self.queue.push_back(draft);
            return Ok(());
        }
        self.send(draft).await
    }

    /// Puts the message aside, or takes up the one that was.
    fn put_aside(&mut self) {
        if self.composer.is_empty() {
            if let Some(draft) = self.stash.take() {
                self.composer.set(draft);
            }
            return;
        }
        self.stash = Some(self.composer.draft());
        self.composer.clear();
        self.mention(chat::STASHED.get());
    }

    fn copy_selected(&mut self, cuts: bool) {
        if let Some(text) = self.transcript.marked_text() {
            return self.copy(text);
        }
        if let Some(text) = self.composer.selected_text().map(str::to_string) {
            self.copy(text);
            if cuts {
                self.composer.delete_selected();
            }
        }
    }

    pub(super) fn take_from_queue(&mut self, index: usize) {
        if let Some(draft) = self.queue.remove(index) {
            self.composer.put_before(draft);
        }
    }

    async fn answer_card(&mut self, (verdict, instead): Reply) -> Result<()> {
        if let Some(card) = self.approvals.pop_front() {
            let call = &card.approval.call.call;
            let reply = deck::approve(&self.deck, call, verdict, instead.as_deref());
            if let Err(error) = reply.await {
                self.complain(&error.into());
            }
        }
        Ok(())
    }

    // ─── Reading ───

    /// Lets the keys go through the conversation instead of the message.
    fn start_reading(&mut self) {
        if self.transcript.is_empty() {
            self.home.has_keys = true;
        } else {
            self.transcript.choose_next(false, false);
        }
    }

    /// Keys for the chosen part of the conversation; false for those that go on with the message.
    async fn press_reading(&mut self, key: KeyEvent) -> Result<bool> {
        let Some(index) = self.transcript.chosen() else {
            return Ok(false);
        };
        let shift = key.modifiers.contains(KeyModifiers::SHIFT);
        let control = key.modifiers.contains(KeyModifiers::CONTROL);
        let block = &self.transcript.blocks()[index];
        let (is_message, is_open, can_open) = (block.is_message(), block.is_open, block.can_open());
        match key.code {
            KeyCode::Char('u') if control => self.transcript.page(false),
            KeyCode::Char('d') if control => self.transcript.page(true),
            KeyCode::Char('c') if control => self.transcript.choose(None),
            _ if control => return Ok(false),
            KeyCode::Up | KeyCode::Char('k') => self.transcript.choose_next(false, shift),
            KeyCode::Down | KeyCode::Char('j') => self.transcript.choose_next(true, shift),
            KeyCode::Char('K' | '[') => self.transcript.choose_next(false, true),
            KeyCode::Char('J' | ']') => self.transcript.choose_next(true, true),
            KeyCode::Char('g') | KeyCode::Home => {
                self.transcript.choose(Some(0));
                self.transcript.go_to_start();
            }
            KeyCode::Char('G') | KeyCode::End => {
                self.transcript.choose(None);
                self.transcript.choose_next(false, false);
                self.transcript.go_to_end();
            }
            KeyCode::Right | KeyCode::Char('l') if !is_open && can_open => {
                self.transcript.toggle(index);
            }
            KeyCode::Left | KeyCode::Char('h') if is_open => self.transcript.toggle(index),
            KeyCode::Enter | KeyCode::Char('e' | ' ') if is_message => self.edit_message(index),
            KeyCode::Enter | KeyCode::Char(' ') if can_open => self.transcript.toggle(index),
            KeyCode::Char('c' | 'y') | KeyCode::Enter => {
                self.copy(self.transcript.blocks()[index].text());
            }
            KeyCode::Char('r') => self.run_action(Action::Retry, "").await?,
            KeyCode::Char('/') => self.run_action(Action::Find, "").await?,
            KeyCode::Esc | KeyCode::Tab | KeyCode::Char('i') => self.transcript.choose(None),
            KeyCode::Left | KeyCode::Right | KeyCode::Char('h' | 'l' | 'e' | ' ') => {}
            // Writing goes on where it was.
            _ => {
                self.transcript.choose(None);
                return Ok(false);
            }
        }
        Ok(true)
    }

    async fn press_home(&mut self, key: KeyEvent) -> Result<bool> {
        if self.home.items().press(key) {
            return Ok(true);
        }
        match key.code {
            KeyCode::Enter => {
                self.begin_with_chosen().await?;
                Ok(true)
            }
            KeyCode::Esc | KeyCode::Tab => {
                self.home.has_keys = false;
                Ok(true)
            }
            _ => {
                self.home.has_keys = false;
                Ok(false)
            }
        }
    }

    /// Opens the chosen chat, or asks the chosen question.
    async fn begin_with_chosen(&mut self) -> Result<()> {
        self.home.has_keys = false;
        match self.home.items().selected().cloned() {
            Some(Start::Idea(question)) => self.send(question.into()).await?,
            Some(Start::Chat(chat)) => {
                if let Err(error) = self.open(&chat.id).await {
                    self.warn(crate::output::explain(&error));
                }
            }
            None => {}
        }
        Ok(())
    }

    fn press_search(&mut self, key: KeyEvent) {
        let Some((field, count)) = &mut self.search else {
            return;
        };
        let shift = key.modifiers.contains(KeyModifiers::SHIFT);
        let is_find = slash::with_key(key) == Some(Action::Find);
        match key.code {
            KeyCode::Esc => {
                self.search = None;
                self.transcript.end_search();
            }
            _ if is_interrupt(key) => {
                self.search = None;
                self.transcript.end_search();
            }
            // The newest is found first, so the next one is further up.
            KeyCode::Enter | KeyCode::Up | KeyCode::Down | KeyCode::Char(_)
                if key.code == KeyCode::Enter
                    || is_find
                    || matches!(key.code, KeyCode::Up | KeyCode::Down) =>
            {
                let down = key.code == KeyCode::Down || (key.code == KeyCode::Enter && shift);
                self.transcript.go_to_hit(down);
            }
            _ => {
                let before = field.text().to_string();
                field.press(key);
                if field.text() != before {
                    *count = self.transcript.find(field.text());
                }
            }
        }
    }

    // ─── The popup ───

    pub(super) fn update_popup(&mut self) {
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
            _ => self.popup = Popup::Clips(Box::new(Finder::clips(&self.deck, query))),
        }
    }

    /// Keys for what is shown above the composer; false for those that are for the composer.
    async fn press_popup(&mut self, key: KeyEvent) -> Result<bool> {
        if key.code == KeyCode::Esc {
            self.popup = Popup::Dismissed;
            return Ok(true);
        }
        if key.modifiers.is_empty() && matches!(key.code, KeyCode::Enter | KeyCode::Tab) {
            return self.take_from_popup(key.code == KeyCode::Tab).await;
        }
        Ok(match &mut self.popup {
            Popup::Commands(list) => list.press(key),
            Popup::Clips(finder) => finder.press_in_list(key),
            Popup::None | Popup::Dismissed => false,
        })
    }

    /// Runs the chosen command, or only `completes` its name; attaches the chosen clip.
    async fn take_from_popup(&mut self, completes: bool) -> Result<bool> {
        match &self.popup {
            Popup::Commands(list) => {
                let Some(command) = list.selected().copied() else {
                    return Ok(false);
                };
                self.popup = Popup::None;
                if completes {
                    let name = format!("{} ", command.name);
                    self.composer.set(name.as_str().into());
                } else {
                    self.composer.clear();
                    self.run_action(command.action, "").await?;
                }
            }
            Popup::Clips(finder) => {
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
            Popup::None | Popup::Dismissed => return Ok(false),
        }
        Ok(true)
    }

    // ─── The mouse ───

    async fn point(&mut self, mouse: MouseEvent) -> Result<()> {
        let at = (usize::from(mouse.row), usize::from(mouse.column));
        self.pointer.at = at;
        match mouse.kind {
            MouseEventKind::Down(MouseButton::Left) => self.click(at).await?,
            MouseEventKind::Drag(MouseButton::Left) => self.drag(at),
            MouseEventKind::Up(MouseButton::Left) => self.release(at).await?,
            MouseEventKind::ScrollUp => self.turn_wheel(at, false),
            MouseEventKind::ScrollDown => self.turn_wheel(at, true),
            MouseEventKind::Moved => self.hover(at),
            _ => {}
        }
        Ok(())
    }

    fn hover(&mut self, at: (usize, usize)) {
        let Target { spot, row, .. } = self.places.find(at);
        match spot {
            Some(Spot::Popup) => match &mut self.popup {
                Popup::Commands(list) => {
                    list.point(row);
                }
                Popup::Clips(finder) => {
                    finder.point(row);
                }
                Popup::None | Popup::Dismissed => {}
            },
            Some(Spot::Card) => {
                if let Some(card) = self.approvals.front_mut() {
                    card.hover(row);
                }
            }
            Some(Spot::Home) => {
                self.home.point(row);
            }
            _ => {}
        }
    }

    async fn click(&mut self, at: (usize, usize)) -> Result<()> {
        self.notice = None;
        let unit = self.pointer.count(at);
        let Target { spot, row, column } = self.places.find(at);
        self.transcript.unmark();
        match spot {
            Some(Spot::Popup) => {
                let is_hit = match &mut self.popup {
                    Popup::Commands(list) => list.point(row),
                    Popup::Clips(finder) => finder.point(row),
                    Popup::None | Popup::Dismissed => false,
                };
                if is_hit {
                    self.take_from_popup(false).await?;
                }
            }
            Some(Spot::Card) => {
                let card = self.approvals.front_mut();
                let reply = card.and_then(|card| card.point(row).then(|| card.choose())?);
                if let Some(reply) = reply {
                    self.answer_card(reply).await?;
                }
            }
            Some(Spot::Home) if self.home.point(row) => self.begin_with_chosen().await?,
            Some(Spot::Transcript) => {
                self.transcript.mark_from(row, column, unit);
                self.pointer.pressed = Some(Pressed::Transcript);
            }
            Some(Spot::Bar) => {
                self.transcript.go_to_share(row);
                self.pointer.pressed = Some(Pressed::Bar);
            }
            Some(Spot::Composer) => {
                self.transcript.choose(None);
                self.home.has_keys = false;
                self.composer
                    .click(row, column, self.places.text.width, unit);
                self.pointer.pressed = Some(Pressed::Composer);
            }
            Some(Spot::Queued(index)) => self.take_from_queue(index),
            Some(Spot::End) => self.transcript.go_to_end(),
            Some(Spot::Permissions) => self.permissions = Some(self.permissions().next()),
            Some(Spot::Action(action)) => self.run_action(action, "").await?,
            Some(Spot::Actions) => self.choose_action().await?,
            Some(Spot::Home) | None => {}
        }
        Ok(())
    }

    fn drag(&mut self, at: (usize, usize)) {
        match self.pointer.pressed {
            Some(Pressed::Transcript) => self.mark_to_pointer(),
            Some(Pressed::Bar) => {
                let row = at.0.saturating_sub(self.places.view.row);
                self.transcript.go_to_share(row);
            }
            Some(Pressed::Composer) => {
                let text = self.places.text;
                let row = at.0.saturating_sub(text.row);
                let column = at.1.saturating_sub(text.column);
                self.composer.drag(row, column, text.width);
            }
            None => {}
        }
    }

    fn mark_to_pointer(&mut self) {
        let view = self.places.view;
        let row = self
            .pointer
            .at
            .0
            .clamp(view.row, view.row + view.height - 1);
        let column = self.pointer.at.1.saturating_sub(view.column);
        self.transcript.mark_to(row - view.row, column);
    }

    /// Goes on past the edge while the mouse is held there.
    pub(super) fn scroll_while_marking(&mut self) {
        if !self.pointer.is_scrolling() {
            return;
        }
        let view = self.places.view;
        if self.pointer.at.0 < view.row {
            self.transcript.scroll(-1);
        } else if self.pointer.at.0 >= view.row + view.height {
            self.transcript.scroll(1);
        } else {
            return;
        }
        self.mark_to_pointer();
    }

    async fn release(&mut self, at: (usize, usize)) -> Result<()> {
        if self.pointer.pressed.take() != Some(Pressed::Transcript) {
            return Ok(());
        }
        if let Some(text) = self.transcript.marked_text() {
            self.copy(text);
            return Ok(());
        }
        let Target {
            spot: Some(Spot::Transcript),
            row,
            column,
        } = self.places.find(at)
        else {
            return Ok(());
        };
        let index = self.transcript.block_in_view(row);
        match self.transcript.link_in_view(row, column) {
            Some(COPY_ANSWER) => {
                let index = index.unwrap_or_default();
                self.copy_answer(index);
            }
            Some(TRY_AGAIN) => self.run_action(Action::Retry, "").await?,
            Some(COPY_CODE) => {
                let found = self.transcript.code_in_view(row).and_then(|(block, code)| {
                    let source = self.transcript.blocks()[block].text();
                    code_blocks(&source).into_iter().nth(code)
                });
                if let Some(code) = found {
                    self.copy(code.trim_end_matches('\n').to_string());
                }
            }
            Some(link) => open_address(link),
            None => {
                let can_open = |index: &usize| self.transcript.blocks()[*index].can_open();
                if let Some(index) = index.filter(can_open) {
                    self.transcript.toggle(index);
                }
            }
        }
        Ok(())
    }

    fn turn_wheel(&mut self, at: (usize, usize), down: bool) {
        match (self.places.find(at).spot, &mut self.popup) {
            (Some(Spot::Popup), Popup::Commands(list)) => list.scroll(down),
            (Some(Spot::Popup), Popup::Clips(finder)) => finder.scroll(down),
            _ => self.transcript.scroll(if down { WHEEL } else { -WHEEL }),
        }
    }

    // ─── Pasting ───

    fn paste(&mut self, text: &str) {
        self.notice = None;
        let has_card = self.has_card();
        if let Some(card) = self.approvals.front_mut().filter(|_| has_card) {
            return card.paste(text);
        }
        if let Some((field, count)) = &mut self.search {
            field.insert(text);
            *count = self.transcript.find(field.text());
            return;
        }
        self.transcript.choose(None);
        // Terminals paste nothing when a picture is on the clipboard.
        if text.is_empty() {
            return self.attach_clipboard();
        }
        let paths = super::shell::dropped_files(text);
        if paths.is_empty() {
            self.composer.paste(text);
            self.wrote = Some(Instant::now());
            self.prepare();
            return self.update_popup();
        }
        for path in paths {
            self.attach_file(path);
        }
    }

    pub(super) fn attach_file(&mut self, path: PathBuf) {
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            let attachment = deck::attach_file(&deck, &path).await;
            let _ = sender.send(Job::Attachment(attachment, name.into_owned()));
        });
    }

    pub(super) fn attach_clipboard(&mut self) {
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let _ = sender.send(Job::Clipboard(deck::clipboard(&deck).await));
        });
    }
}

/// Result of an event in a read-only dialog.
pub enum Reading {
    Nothing,
    Scroll(isize),
    Close,
}

pub fn reading(event: &Event, place: Place) -> Reading {
    match event {
        Event::Key(key) if key.kind == KeyEventKind::Release => Reading::Nothing,
        Event::Key(key) => match key.code {
            KeyCode::Up | KeyCode::Char('k') => Reading::Scroll(-1),
            KeyCode::Down | KeyCode::Char('j') => Reading::Scroll(1),
            KeyCode::PageUp => Reading::Scroll(-10),
            KeyCode::PageDown | KeyCode::Char(' ') => Reading::Scroll(10),
            _ => Reading::Close,
        },
        Event::Mouse(mouse) => match mouse.kind {
            MouseEventKind::ScrollUp => Reading::Scroll(-1),
            MouseEventKind::ScrollDown => Reading::Scroll(1),
            MouseEventKind::Down(_) if !place.is_around(mouse.row.into(), mouse.column.into()) => {
                Reading::Close
            }
            _ => Reading::Nothing,
        },
        _ => Reading::Nothing,
    }
}

/// Opens only http, https and mailto URLs, because other schemes can launch any app.
fn open_address(address: &str) {
    let is_safe = ["https://", "http://", "mailto:"];
    if is_safe.iter().any(|start| address.starts_with(start)) {
        let _ = Command::new("/usr/bin/open")
            .arg(address)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn();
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
    let entry = |(command, title): (&&'static slash::Command, Line)| {
        let mut title = title.filled(room + 3, None);
        title.push(command.about.get(), Style::DIM);
        let entry = Entry::new(*command, title);
        match command.key_name() {
            Some(key) => entry.detail(key),
            None => entry,
        }
    };
    commands.iter().zip(names).map(entry).collect()
}
