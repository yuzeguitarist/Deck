//! Actions of the chat, run from the action list, a key binding or a slash command.

use std::future::Future;
use std::time::Instant;

use anyhow::Result;
use deckclip_protocol::cmd;
use serde_json::json;
use tokio::task::AbortHandle;

use super::block::{Block, Content};
use super::slash::{self, Action};
use super::{shell, ChatView, Editing, Job, OpenChat, Popup, Work};
use crate::cli::Permissions;
use crate::commands::accounts;
use crate::commands::chats::as_markdown;
use crate::deck::{self, ask, Chat, Context, Message};
use crate::term::{Line, Panel, Style};
use crate::text::{accounts as account_texts, chat, Text};
use crate::ui::{choose_chat, wait, Choice, Field, Form, Menu};

impl ChatView {
    pub(super) async fn run_action(&mut self, action: Action, argument: &str) -> Result<()> {
        self.popup = Popup::None;
        // A dialog stands in front of what was drawn last.
        self.draw()?;
        let result = match action {
            Action::New => self.start_over().await,
            Action::Resume => self.resume().await,
            Action::Rename => self.rename(argument).await,
            Action::Export => self.export(argument).await,
            Action::Model => self.change_model(argument).await,
            Action::Permissions => self.change_permissions().await,
            Action::Login => self.change_accounts().await,
            Action::Usage => self.show_usage().await,
            Action::Copy => {
                self.copy_answer(self.transcript.blocks().len());
                Ok(())
            }
            Action::Retry => self.try_again().await,
            Action::Edit => {
                self.choose_message();
                Ok(())
            }
            Action::Find => {
                self.search = Some((Field::default(), 0));
                Ok(())
            }
            Action::Details => {
                self.transcript.toggle_all();
                Ok(())
            }
            Action::Compact => {
                self.compact(argument);
                Ok(())
            }
            Action::Attach => self.attach_path(argument).await,
            Action::Clipboard => {
                self.attach_clipboard();
                Ok(())
            }
            Action::Editor => self.edit_outside(),
            Action::Sound => {
                self.has_sound = !self.has_sound;
                let text = if self.has_sound {
                    &chat::SOUND_ON
                } else {
                    &chat::SOUND_OFF
                };
                self.say(text.get());
                Ok(())
            }
            Action::Help => self.show_keys().await,
            Action::Quit => {
                self.is_done = true;
                Ok(())
            }
        };
        // A closed terminal ends the chat. Other errors are shown, and the chat continues.
        match result {
            Err(error) if error.is::<std::io::Error>() => Err(error),
            Err(error) => {
                self.complain(&error);
                Ok(())
            }
            Ok(()) => Ok(()),
        }
    }

    /// Lists all actions with their keys.
    pub(super) async fn choose_action(&mut self) -> Result<()> {
        let choices = slash::COMMANDS.iter().map(|command| {
            let key = command.key_name();
            let key = key.unwrap_or_else(|| command.name.to_string());
            Choice::new(command, command.about.get(), key)
                .in_group(command.group.get())
                .also(command.name)
        });
        let mut menu = Menu::new(chat::ACTIONS.get(), &chat::MENU_KEYS, choices.collect());
        let chosen = self.choose(&mut menu, |_, _| ()).await?;
        match chosen {
            Some(command) => Box::pin(self.run_action(command.action, "")).await,
            None => Ok(()),
        }
    }

    // ─── Chats ───

    async fn start_over(&mut self) -> Result<()> {
        self.leave_chat().await?;
        self.chat = None;
        self.context = Context::default();
        self.transcript.clear();
        self.ask_for_recent();
        self.fill_home().await?;
        self.session.set_title("Deck")?;
        Ok(())
    }

    /// Ends what goes on in the chat that is open.
    async fn leave_chat(&mut self) -> Result<()> {
        // A turn of another client continues without this process.
        self.is_answered_elsewhere = false;
        if self.answer.is_some() {
            self.stop().await?;
        }
        self.stop_work();
        // Messages that wait were meant for this chat.
        self.take_back_queue();
        self.editing = None;
        self.search = None;
        Ok(())
    }

    pub(super) async fn resume(&mut self) -> Result<()> {
        let mut deleted = Vec::new();
        let chosen = choose_chat(&mut self.session, &self.deck, &mut deleted).await?;
        if let Some(chosen) = chosen {
            return self.open(&chosen.id).await;
        }
        let open = self.chat.as_ref().map(|chat| &chat.id);
        if open.is_some_and(|id| deleted.contains(id)) {
            return self.start_over().await;
        }
        self.ask_for_recent();
        Ok(())
    }

    pub(super) async fn open(&mut self, id: &str) -> Result<()> {
        self.leave_chat().await?;
        let chat: Chat = ask(&self.deck, cmd::CHAT_GET, json!({ "chat": id })).await?;
        self.show(chat);
        Ok(())
    }

    /// Shows a chat and goes on with it.
    pub(super) fn show(&mut self, chat: Chat) {
        self.prepared = None;
        self.home.has_keys = false;
        self.transcript.clear();
        let mut was_interrupted = false;
        for message in chat.messages {
            match message {
                Message::User {
                    id,
                    text,
                    attachments,
                } => self.transcript.push(Content::Message {
                    id,
                    text,
                    attachments,
                }),
                Message::Assistant { text, interrupted } => {
                    self.transcript.push_block(Block::answer(&text));
                    self.transcript.complete();
                    was_interrupted = interrupted;
                }
                Message::Tool(call) => self.transcript.show_call(&call),
                Message::Summary { count } => {
                    let text = chat::SUMMARIZED.fill(&[&count]);
                    self.transcript.push(Content::Divider(text));
                }
            }
        }
        let is_answered = self
            .transcript
            .blocks()
            .last()
            .is_some_and(|last| matches!(last.content, Content::Answer(_)));
        if is_answered {
            self.transcript.push(Content::End {
                about: if was_interrupted {
                    chat::STOPPED.to_string()
                } else {
                    chat.model.model_name.clone()
                },
                has_answer: true,
                is_last: true,
            });
        }
        self.context = chat.context;
        let _ = self.session.set_title(&chat.title);
        self.chat = Some(OpenChat {
            id: chat.id.clone(),
            title: chat.title,
            model: chat.model,
        });
        if chat.answering {
            self.wait_for_answer(chat.id);
        }
    }

    /// Waits for an answer that was asked for in the app or in the background.
    fn wait_for_answer(&mut self, chat: String) {
        self.is_answered_elsewhere = true;
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let args = json!({ "chat": chat, "wait": true });
            let chat = deck.request_patiently(cmd::CHAT_GET, args).await;
            let _ = sender.send(Job::Elsewhere(Box::new(chat.and_then(deck::read))));
        });
    }

    async fn export(&mut self, name: &str) -> Result<()> {
        let Some(open) = &self.chat else {
            self.mention(chat::NOTHING_YET.get());
            return Ok(());
        };
        let chat: Chat = ask(&self.deck, cmd::CHAT_GET, json!({ "chat": open.id })).await?;
        let path = shell::new_file(name, &chat.title);
        std::fs::write(&path, as_markdown(&chat))?;
        self.say(&chat::EXPORTED.fill(&[&path.display()]));
        Ok(())
    }

    async fn rename(&mut self, title: &str) -> Result<()> {
        let Some(open) = &mut self.chat else {
            self.mention(chat::NOTHING_YET.get());
            return Ok(());
        };
        let mut title = title.to_string();
        if title.is_empty() {
            let mut form = Form::new(chat::SLASH_RENAME.get()).field(
                chat::TITLE.get(),
                Field::with(&open.title),
                "",
            );
            if !form.fill(&mut self.session).await? || form.value(0).is_empty() {
                return Ok(());
            }
            title = form.value(0).to_string();
        }
        let args = json!({ "chat": open.id, "title": title });
        self.deck.request(cmd::CHAT_RENAME, args).await?;
        self.session.set_title(&title)?;
        open.title = title;
        self.say(chat::RENAMED.get());
        Ok(())
    }

    // ─── The AI ───

    async fn change_model(&mut self, name: &str) -> Result<()> {
        let changed = if name.is_empty() {
            let mut menu = accounts::model_menu(&self.state)?;
            match self.choose(&mut menu, accounts::change_effort).await? {
                Some(chosen) => Some(accounts::select_model(&self.deck, &chosen).await?),
                None => None,
            }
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

    async fn change_accounts(&mut self) -> Result<()> {
        let connected = accounts::manage(&mut self.session, &self.deck).await?;
        self.state = accounts::state(&self.deck).await?;
        if let Some(name) = connected {
            self.say(&account_texts::CONNECTED.fill(&[&name]));
        }
        Ok(())
    }

    async fn change_permissions(&mut self) -> Result<()> {
        let choice = |mode: Permissions, name: &Text, about: &'static Text| {
            Choice::new(mode, name.get(), about.get())
        };
        let choices = vec![
            choice(Permissions::Ask, &chat::MODE_ASK, &chat::ABOUT_ASK),
            choice(Permissions::Auto, &chat::MODE_AUTO, &chat::ABOUT_AUTO),
            choice(Permissions::Full, &chat::MODE_FULL, &chat::ABOUT_FULL),
        ];
        let mut menu = Menu::new(chat::PERMISSIONS.get(), &chat::MENU_KEYS, choices);
        let current = self.permissions();
        menu.select(|mode| *mode == current);
        let Some(mode) = self.choose(&mut menu, |_, _| ()).await? else {
            return Ok(());
        };
        let args = json!({ "mode": mode.name() });
        self.state = ask(&self.deck, cmd::AI_PERMISSIONS, args).await?;
        self.permissions = None;
        Ok(())
    }

    async fn show_usage(&mut self) -> Result<()> {
        let title = chat::SLASH_USAGE.get();
        let about = [Line::from(chat::LOOKING_UP.get())];
        let work = accounts::with_usage(&self.deck);
        let Some(state) = wait(&mut self.session, title, &about, work).await? else {
            return Ok(());
        };
        self.state = state?;
        let lines = accounts::usage_lines(&self.state);
        if lines.is_empty() {
            self.mention(account_texts::NO_USAGE.get());
            return Ok(());
        }
        self.read_lines(title, lines).await
    }

    // ─── Messages ───

    /// Copies the answer above a place in the transcript.
    pub(super) fn copy_answer(&mut self, below: usize) {
        let above = self.transcript.blocks()[..below].iter().rev();
        let mut answers = above.skip_while(|block| !matches!(block.content, Content::Answer(_)));
        // What was said between tool calls belongs to it.
        let parts = answers
            .by_ref()
            .take_while(|block| !block.is_message())
            .filter(|block| matches!(block.content, Content::Answer(_)));
        let mut parts: Vec<String> = parts.map(Block::text).collect();
        parts.reverse();
        if parts.is_empty() {
            return self.mention(chat::NOTHING_YET.get());
        }
        self.copy(parts.join("\n\n"));
    }

    /// Puts text on the clipboard, and in Deck's history like everything else that is copied.
    pub(super) fn copy(&self, text: String) {
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        tokio::spawn(async move {
            let args = json!({ "text": text, "copy": true });
            let copied = deck.request(cmd::WRITE, args).await;
            let _ = sender.send(Job::Copied(copied.map(|_| ())));
        });
    }

    /// Has the last message answered again.
    pub(super) async fn try_again(&mut self) -> Result<()> {
        let blocks = self.transcript.blocks();
        let Some(index) = blocks.iter().rposition(Block::is_message) else {
            self.mention(chat::NOTHING_YET.get());
            return Ok(());
        };
        let Content::Message {
            id,
            text,
            attachments,
        } = &blocks[index].content
        else {
            return Ok(());
        };
        let turn = deck::Turn {
            instead: id.clone(),
            text: text.clone(),
            attachments: attachments.clone(),
            ..self.options.clone()
        };
        if self.answer.is_some() {
            self.stop().await?;
        }
        self.transcript.cut(index);
        self.ask_for_answer(turn).await
    }

    /// Goes to the last message, to write it again.
    pub(super) fn choose_message(&mut self) {
        self.transcript.choose(None);
        self.transcript.choose_next(false, true);
        if self.transcript.chosen().is_none() {
            self.mention(chat::NOTHING_YET.get());
        }
    }

    /// Takes a message back into the composer. Sent again, it replaces what came after it.
    pub(super) fn edit_message(&mut self, block: usize) {
        let Some(Content::Message {
            id: Some(id),
            text,
            attachments,
        }) = self.transcript.blocks().get(block).map(|it| &it.content)
        else {
            return;
        };
        let before = match self.editing.take() {
            Some(editing) => editing.before,
            None => self.composer.draft(),
        };
        self.editing = Some(Editing {
            id: id.clone(),
            block,
            before,
        });
        self.attached.clone_from(attachments);
        self.composer.set(text.as_str().into());
        self.transcript.choose(None);
    }

    pub(super) fn end_editing(&mut self) {
        if let Some(editing) = self.editing.take() {
            self.composer.set(editing.before);
            self.attached.clear();
        }
    }

    fn compact(&mut self, focus: &str) {
        let Some(chat) = &self.chat else {
            return self.mention(chat::NOTHING_YET.get());
        };
        if self.is_busy() {
            return self.mention(chat::AFTER_THIS.get());
        }
        let args = json!({ "chat": chat.id, "focus": focus });
        let (deck, sender) = (self.deck.clone(), self.sender.clone());
        self.start_work(chat::SUMMARIZING.get(), async move {
            let chat = deck.request_patiently(cmd::CHAT_COMPACT, args).await;
            let _ = sender.send(Job::Compacted(Box::new(chat.and_then(deck::read))));
        });
    }

    fn start_work(&mut self, about: &str, work: impl Future<Output = ()> + Send + 'static) {
        let task: AbortHandle = tokio::spawn(work).abort_handle();
        self.work = Some(Work {
            about: about.to_string(),
            started: Instant::now(),
            task,
        });
    }

    /// Ends a command, or summarizing.
    pub(super) fn stop_work(&mut self) {
        let Some(work) = self.work.take() else {
            return;
        };
        work.task.abort();
        self.transcript.change(|block| match &mut block.content {
            Content::Shell { output, .. } if output.is_none() => {
                *output = Some(shell::Output {
                    text: chat::STOPPED.to_string(),
                    code: None,
                });
                true
            }
            _ => false,
        });
        self.take_back_queue();
    }

    /// Runs a command the person typed, and takes what it prints along with the next message.
    pub(super) fn run_shell(&mut self, command: &str) {
        self.transcript.push(Content::Shell {
            command: command.to_string(),
            output: None,
        });
        self.transcript.go_to_end();
        let (command, sender) = (command.to_string(), self.sender.clone());
        self.start_work(chat::RUNNING.get(), async move {
            let _ = sender.send(Job::Shell(shell::run(&command).await));
        });
    }

    pub(super) fn take_output(&mut self, result: Result<shell::Output>) {
        let mut result = Some(match result {
            Ok(output) => output,
            Err(error) => return self.complain(&error),
        });
        let mut attachment = None;
        self.transcript.change(|block| match &mut block.content {
            Content::Shell { command, output } if output.is_none() => {
                attachment = result.as_ref().map(|output| output.attachment(command));
                *output = result.take();
                true
            }
            _ => false,
        });
        self.attached.extend(attachment);
    }

    /// Attaches a file or folder: the one that was named, or the one the person is in.
    async fn attach_path(&mut self, path: &str) -> Result<()> {
        let mut path = path.to_string();
        if path.is_empty() {
            let here = std::env::current_dir().unwrap_or_default();
            let mut form = Form::new(chat::SLASH_ATTACH.get()).field(
                chat::PATH.get(),
                Field::with(&here.to_string_lossy()),
                "",
            );
            if !form.fill(&mut self.session).await? || form.value(0).is_empty() {
                return Ok(());
            }
            path = form.value(0).to_string();
        }
        self.attach_file(shell::expanded(&path));
        Ok(())
    }

    /// Writes the message in the person's editor.
    fn edit_outside(&mut self) -> Result<()> {
        let text = self.composer.text().to_string();
        let text = self.session.lend(|| shell::edit(&text))??;
        self.composer.replace(text.trim_end());
        Ok(())
    }

    /// Finds an earlier message.
    pub(super) async fn search_past(&mut self) -> Result<()> {
        let choices = self.composer.past().enumerate().map(|(index, draft)| {
            let words: Vec<&str> = draft.text.split_whitespace().collect();
            Choice::new(index, words.join(" "), "")
        });
        let choices: Vec<_> = choices.collect();
        if choices.is_empty() {
            self.mention(chat::NOTHING_YET.get());
            return Ok(());
        }
        let mut menu = Menu::new(chat::EARLIER_MESSAGES.get(), &chat::MENU_KEYS, choices);
        let chosen = self.choose(&mut menu, |_, _| ()).await?;
        let draft = chosen
            .and_then(|index| self.composer.past().nth(index))
            .cloned();
        if let Some(draft) = draft {
            self.composer.set(draft);
        }
        Ok(())
    }

    // ─── Reading ───

    async fn show_keys(&mut self) -> Result<()> {
        let writing = key_lines(
            &chat::KEYS_WRITING,
            &[
                ("/", &chat::KEY_COMMANDS),
                ("@", &chat::KEY_CLIPS),
                ("!", &chat::KEY_SHELL),
                ("shift+enter", &chat::KEY_NEW_LINE),
                ("↑ ↓", &chat::KEY_EARLIER),
                ("ctrl+r", &chat::KEY_SEARCH),
                ("ctrl+v", &chat::KEY_PICTURE),
                ("ctrl+g", &chat::KEY_EDITOR),
                ("ctrl+s", &chat::KEY_STASH),
                ("ctrl+_", &chat::KEY_UNDO),
            ],
        );
        let reading = key_lines(
            &chat::KEYS_READING,
            &[
                ("tab", &chat::KEY_READ),
                ("fn+↑ fn+↓", &chat::KEY_PAGE),
                ("option+↑ ↓", &chat::KEY_JUMP),
                ("ctrl+f", &chat::KEY_FIND),
                ("ctrl+o", &chat::KEY_DETAILS),
                ("esc esc", &chat::KEY_EDIT),
            ],
        );
        let other = key_lines(
            &chat::KEYS_OTHER,
            &[
                ("ctrl+p", &chat::KEY_ACTIONS),
                ("ctrl+n", &chat::SLASH_NEW),
                ("ctrl+t", &chat::SLASH_RESUME),
                ("ctrl+x", &chat::SLASH_MODEL),
                ("shift+tab", &chat::KEY_PERMISSIONS),
                ("esc", &chat::KEY_STOP),
                ("ctrl+c ctrl+c", &chat::KEY_QUIT),
            ],
        );
        let right = [reading, vec![Line::new()], other].concat();
        let mut lines = beside(writing, right, self.session.room().0.saturating_sub(4));
        lines.push(Line::new());
        let about_mouse = Line::styled(chat::MOUSE.get(), Style::DIM);
        lines.push(about_mouse);
        self.read_lines(chat::KEYS.get(), lines).await
    }

    /// Shows a scrollable dialog until it is dismissed.
    async fn read_lines(&mut self, title: &str, lines: Vec<Line>) -> Result<()> {
        let mut top = 0;
        loop {
            let (width, height) = self.session.room();
            let mut rows = Vec::new();
            for line in &lines {
                let wrapped = line.clone().wrapped(width.saturating_sub(4), &Line::new());
                rows.extend(wrapped.into_iter().map(|line| line.after(2)));
            }
            let last_top = rows.len().saturating_sub(height);
            top = top.min(last_top);
            let shown = rows.into_iter().skip(top).take(height).collect();
            let keys = if last_top > 0 {
                &chat::SCROLL_KEYS
            } else {
                &chat::CLOSE_KEYS
            };
            let panel = Panel::new(title).with(shown).keys(keys.get());
            let (page, _) = self.page();
            self.session.put_behind(page);
            let place = self.session.show(panel)?;
            let Some(event) = self.next_event().await? else {
                continue;
            };
            match super::input::reading(&event, place) {
                super::input::Reading::Scroll(rows) => top = top.saturating_add_signed(rows),
                super::input::Reading::Close => return Ok(()),
                super::input::Reading::Nothing => {}
            }
        }
    }
}

/// Keys and what they do, under a heading.
fn key_lines(title: &Text, keys: &[(&str, &Text)]) -> Vec<Line> {
    let mut lines = vec![Line::styled(title.get(), Style::DIM)];
    for (key, about) in keys {
        let mut line = Line::styled(*key, Style::BOLD).filled(15, None);
        line.push(about.get(), Style::PLAIN);
        lines.push(line);
    }
    lines
}

/// Two parts side by side, or below each other where they do not fit.
fn beside(left: Vec<Line>, right: Vec<Line>, width: usize) -> Vec<Line> {
    const GAP: usize = 4;
    let widest = |lines: &[Line]| lines.iter().map(Line::width).max().unwrap_or(0);
    let start = (widest(&left) + GAP).max(width / 2);
    if start + widest(&right) > width {
        return [left, vec![Line::new()], right].concat();
    }
    let height = left.len().max(right.len());
    let mut rows = left;
    rows.resize(height, Line::new());
    for (row, line) in rows.iter_mut().zip(right) {
        *row = std::mem::take(row).filled(start, None);
        row.append(line);
    }
    rows
}
