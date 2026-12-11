//! What deckclip asks Deck, and what Deck answers. Deck keeps the accounts, the chats and the
//! history; deckclip keeps nothing and shows what Deck says.

use std::path::Path;

use anyhow::{Context as _, Result};
use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use deckclip_core::{Config, DeckClient, DeckError, Exchange};
use deckclip_protocol::{cmd, event};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::cli::{ClipName, Permissions};
use crate::text::{app, clips};

pub fn connect() -> DeckClient {
    DeckClient::new(Config::from_environment())
}

// ─── Accounts ───

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct State {
    pub accounts: Vec<Account>,
    pub selection: Model,
    pub permissions: String,
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default)]
pub struct Account {
    pub id: String,
    pub name: String,
    /// `plan`, `key` or `local`.
    pub kind: String,
    pub connected: bool,
    /// `checking`, `ready`, `signed_out`, `missing_tool`, `unreachable` or `failed`.
    pub status: String,
    pub problem: Option<String>,
    pub email: Option<String>,
    pub plan: Option<String>,
    pub detail: Option<String>,
    /// The command line tool behind a plan.
    pub tool: Option<String>,
    pub base_url: Option<String>,
    pub client: Option<String>,
    pub clients: Vec<LocalClient>,
    /// The reasoning effort chosen for this account's models.
    pub effort: String,
    pub models: Vec<ModelInfo>,
    pub usage: Option<Vec<Usage>>,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct LocalClient {
    pub id: String,
    pub name: String,
    pub base_url: String,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct ModelInfo {
    pub id: String,
    pub name: String,
    pub context: Option<u64>,
    pub efforts: Vec<Effort>,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct Effort {
    pub id: String,
    pub name: String,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct Usage {
    pub name: String,
    /// From 0 to 1.
    pub used: f64,
    pub resets_at: Option<i64>,
}

/// The model of a chat, or the one chosen for new ones.
#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default)]
pub struct Model {
    pub provider: String,
    pub provider_name: String,
    pub model: String,
    pub model_name: String,
    pub effort: String,
    pub effort_name: String,
    pub usable: bool,
}

impl State {
    pub fn account(&self, id: &str) -> Option<&Account> {
        self.accounts.iter().find(|account| account.id == id)
    }

    pub fn connected(&self) -> impl Iterator<Item = &Account> {
        self.accounts.iter().filter(|account| account.connected)
    }
}

// ─── Clips ───

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct Clip {
    pub item_id: i64,
    #[serde(rename = "type")]
    pub kind: String,
    pub text: String,
    #[serde(default)]
    pub text_truncated: bool,
    pub app_name: String,
    pub timestamp: i64,
    #[serde(default)]
    pub custom_title: Option<String>,
}

impl Clip {
    /// Appends the title, or the text without its line breaks, directly into `out`.
    pub fn write_one_line(&self, out: &mut String) {
        match self.kind.as_str() {
            "image" => {
                out.push('[');
                out.push_str(clips::IMAGE.get());
                out.push_str("] ");
            }
            "file" => {
                out.push('[');
                out.push_str(clips::FILE.get());
                out.push_str("] ");
            }
            _ => {}
        }
        let title = self.custom_title.as_deref().unwrap_or_default().trim();
        let text = if title.is_empty() { &self.text } else { title };
        let mut first = true;
        for word in text.split_whitespace() {
            if !first {
                out.push(' ');
            }
            first = false;
            out.push_str(word);
        }
    }

    /// The title, or the text without its line breaks.
    pub fn one_line(&self) -> String {
        let mut out = String::with_capacity(self.text.len().min(256) + 16);
        self.write_one_line(&mut out);
        out
    }
}

// ─── Chats ───

#[derive(Deserialize, Clone, Debug)]
pub struct ChatSummary {
    pub id: String,
    pub title: String,
    pub model: String,
    /// How the last message begins.
    pub snippet: String,
    pub updated: i64,
    pub answering: bool,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Chat {
    pub id: String,
    pub title: String,
    pub messages: Vec<Message>,
    /// Whether another is being written.
    pub answering: bool,
    pub model: Model,
    pub context: Context,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(tag = "role", rename_all = "lowercase")]
pub enum Message {
    User {
        #[serde(default)]
        id: Option<String>,
        text: String,
        #[serde(default)]
        attachments: Vec<Attachment>,
    },
    Assistant {
        text: String,
        #[serde(default)]
        interrupted: bool,
    },
    Tool(ToolCall),
    /// Where the part before it was summarized.
    Summary {
        count: usize,
    },
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct ToolCall {
    pub call: String,
    pub tool: String,
    pub title: String,
    pub detail: Option<String>,
    /// `running`, `done`, `failed`, `denied` or `stopped`.
    pub state: String,
    pub outcome: Option<String>,
    /// What it found or changed.
    #[serde(default)]
    pub result: Vec<PreviewLine>,
    /// Whether it only looks something up.
    #[serde(default)]
    pub reads: bool,
}

/// A tool call that waits for the person.
#[derive(Deserialize, Clone, Debug)]
pub struct Approval {
    /// What the answer is for. The id of a call comes from the model and can occur twice.
    #[serde(rename = "approval")]
    pub id: String,
    #[serde(flatten)]
    pub call: ToolCall,
    #[serde(default)]
    pub preview: Vec<PreviewLine>,
    /// What an approval for the chat covers, if it is narrower than the tool.
    #[serde(default)]
    pub scope: Option<String>,
}

impl Approval {
    /// What the call is about, unless the preview says so.
    pub fn unseen_detail(&self) -> Option<&str> {
        let detail = self.call.detail.as_deref()?;
        let shown = self
            .preview
            .iter()
            .flat_map(|it| it.text.split_whitespace());
        let shown = shown.collect::<Vec<_>>().join(" ");
        let about = detail.trim_end_matches('…');
        (!shown.contains(about)).then_some(detail)
    }
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct PreviewLine {
    /// `text`, `label`, `added`, `removed` or `warning`.
    pub kind: String,
    pub text: String,
}

/// How much of the model's context a chat takes.
#[derive(Deserialize, Serialize, Clone, Copy, Debug, Default, PartialEq)]
pub struct Context {
    pub tokens: u64,
    pub window: u64,
}

impl Context {
    pub fn percent(self) -> u64 {
        (self.tokens * 100)
            .checked_div(self.window)
            .unwrap_or_default()
    }
}

#[derive(Deserialize, Serialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Attachment {
    #[serde(rename = "type")]
    pub kind: String,
    pub display_text: String,
    pub full_content: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ocr_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_item_id: Option<String>,
    /// The name Deck keeps a picture under until it is sent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub picture: Option<String>,
    /// Path of an attached folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

impl Attachment {
    /// Text that goes along with a message under a name.
    pub fn text(name: String, content: String) -> Self {
        Self {
            kind: "text".into(),
            display_text: name,
            full_content: content,
            ocr_text: None,
            source_item_id: None,
            picture: None,
            path: None,
        }
    }
}

#[derive(Deserialize, Clone, Debug)]
pub struct StartedChat {
    pub id: String,
    pub title: String,
    pub model: Model,
    /// Id assigned to the sent message.
    #[serde(default)]
    pub message: Option<String>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Answer {
    pub chat: StartedChat,
    pub text: String,
    pub context: Context,
}

/// A message for a chat and how it is to be answered, as `chat.send` takes it.
#[derive(Serialize, Default, Clone, Debug)]
pub struct Turn {
    /// The chat to go on with; a new one without it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chat: Option<String>,
    /// The message this one takes the place of. Everything after that is gone too.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub instead: Option<String>,
    pub text: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub attachments: Vec<Attachment>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub effort: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub permissions: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tools: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub instructions: Option<String>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub background: bool,
    /// Puts the answer on the clipboard.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub copy: bool,
    /// Puts the answer in the history.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub save: bool,
    /// The tag of a saved answer, by its id.
    #[serde(rename = "tagId", skip_serializing_if = "Option::is_none")]
    pub tag: Option<String>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub notify: bool,
}

/// What happens while a message is answered.
#[derive(Clone, Debug)]
pub enum TurnEvent {
    Chat(StartedChat),
    Text(String),
    /// A tool call that started or ended.
    Tool(ToolCall),
    /// A tool call that waits for `approve`.
    Approval(Approval),
    /// Earlier messages are being summarized, or were.
    Compacting {
        active: bool,
        count: Option<usize>,
    },
    /// The last event.
    Done(Answer),
}

impl TurnEvent {
    /// `None` for events this version does not know.
    pub fn read(message: deckclip_core::Message) -> Result<Option<Self>, DeckError> {
        #[derive(Deserialize)]
        struct Piece {
            text: String,
        }
        #[derive(Deserialize)]
        struct Compacting {
            active: bool,
            count: Option<usize>,
        }
        let (name, data) = match message {
            deckclip_core::Message::Event { name, data } => (name, data),
            deckclip_core::Message::Result(data) => return Ok(Some(Self::Done(read(data)?))),
        };
        Ok(Some(match name.as_str() {
            event::CHAT => Self::Chat(read(data)?),
            event::TEXT => Self::Text(read::<Piece>(data)?.text),
            event::TOOL => Self::Tool(read(data)?),
            event::APPROVAL => Self::Approval(read(data)?),
            event::COMPACTING => {
                let Compacting { active, count } = read(data)?;
                Self::Compacting { active, count }
            }
            _ => return Ok(None),
        }))
    }
}

/// Sends a message. Dropping the exchange stops the answer.
pub async fn send(deck: &DeckClient, turn: &Turn) -> Result<Exchange, DeckError> {
    deck.open(cmd::CHAT_SEND, serde_json::to_value(turn)?).await
}

/// What the person says to a tool call.
#[derive(Serialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    Allow,
    AllowForChat,
    Deny,
}

/// `reason` is what the person wants instead of what they do not allow.
pub async fn approve(
    deck: &DeckClient,
    approval: &str,
    answer: Verdict,
    reason: Option<&str>,
) -> Result<(), DeckError> {
    let args = json!({ "approval": approval, "answer": answer, "reason": reason });
    deck.request(cmd::CHAT_APPROVE, args).await.map(|_| ())
}

impl Permissions {
    pub fn name(self) -> &'static str {
        match self {
            Permissions::Ask => "ask",
            Permissions::Auto => "auto",
            Permissions::Full => "full",
        }
    }

    pub fn named(name: &str) -> Self {
        match name {
            "ask" => Permissions::Ask,
            "full" => Permissions::Full,
            _ => Permissions::Auto,
        }
    }

    /// The next one, when the person goes through them.
    pub fn next(self) -> Self {
        match self {
            Permissions::Ask => Permissions::Auto,
            Permissions::Auto => Permissions::Full,
            Permissions::Full => Permissions::Ask,
        }
    }
}

// ─── Requests ───

/// Reads Deck's answer. One that does not fit means the two are not of the same version.
pub fn read<T: DeserializeOwned>(data: Value) -> Result<T, DeckError> {
    serde_json::from_value(data).map_err(DeckError::from)
}

pub async fn ask<T: DeserializeOwned>(
    deck: &DeckClient,
    command: &str,
    args: Value,
) -> Result<T, DeckError> {
    read(deck.request(command, args).await?)
}

/// The arguments that name a clip.
pub fn clip_args(clip: ClipName) -> Value {
    match clip {
        ClipName::Id(id) => json!({ "id": id }),
        ClipName::Place(place) => json!({ "index": place }),
    }
}

/// The ids of clips that may be named by their place.
pub async fn clip_ids(deck: &DeckClient, clips: &[ClipName]) -> Result<Vec<i64>, DeckError> {
    let mut ids = Vec::with_capacity(clips.len());
    for clip in clips {
        ids.push(match clip {
            ClipName::Id(id) => *id,
            ClipName::Place(_) => {
                let found: Clip = ask(deck, cmd::CLIPBOARD_GET, clip_args(*clip)).await?;
                found.item_id
            }
        });
    }
    Ok(ids)
}

/// A clip as something to attach to a message.
pub async fn attach_clip(deck: &DeckClient, id: i64) -> Result<Attachment, DeckError> {
    attachment(deck, json!({ "id": id })).await
}

pub async fn attachment(deck: &DeckClient, args: Value) -> Result<Attachment, DeckError> {
    #[derive(Deserialize)]
    struct Reply {
        attachment: Attachment,
    }
    let reply: Reply = read(deck.request_patiently(cmd::CHAT_ATTACHMENT, args).await?)?;
    Ok(reply.attachment)
}

/// What is on the clipboard, as something to write with.
pub enum Clipboard {
    Text(String),
    Attachment(Attachment),
}

pub async fn clipboard(deck: &DeckClient) -> Result<Clipboard, DeckError> {
    let data = deck
        .request_patiently(cmd::CHAT_ATTACHMENT, json!({}))
        .await?;
    match data["text"].as_str() {
        Some(text) => Ok(Clipboard::Text(text.to_string())),
        None => Ok(Clipboard::Attachment(read(data["attachment"].clone())?)),
    }
}

/// The largest file that is attached. A message between deckclip and Deck holds a little more.
const MAX_FILE: u64 = 10 * 1024 * 1024;

/// A file as something to attach: its text, which Deck finds in documents, or the picture in it. Into a
/// folder the AI can look.
pub async fn attach_file(deck: &DeckClient, path: &Path) -> Result<Attachment> {
    let shown = path.display().to_string();
    let about = std::fs::metadata(path).with_context(|| shown.clone())?;
    if about.is_dir() {
        let path = std::fs::canonicalize(path).with_context(|| shown.clone())?;
        return Ok(attachment(deck, json!({ "folder": path })).await?);
    }
    let size = about.len();
    anyhow::ensure!(size <= MAX_FILE, app::FILE_TOO_LARGE.fill(&[&shown]));
    let data = std::fs::read(path).with_context(|| shown.clone())?;
    let name = path
        .file_name()
        .map_or(shown.clone(), |name| name.to_string_lossy().into_owned());
    let is_plain = !data.contains(&0) && !data.starts_with(b"%PDF") && !data.starts_with(b"{\\rtf");
    if let (true, Ok(text)) = (is_plain, std::str::from_utf8(&data)) {
        return Ok(Attachment::text(name, format!("{shown}:\n{text}")));
    }
    let args = json!({ "data": BASE64.encode(data), "name": name });
    let found = attachment(deck, args).await;
    Ok(found.map_err(|error| match error {
        DeckError::Refused { code, message } => DeckError::Refused {
            code,
            message: format!("{name}: {message}"),
        },
        other => other,
    })?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_turn_names_only_what_differs_from_the_settings() {
        let turn = Turn {
            text: "hi".into(),
            permissions: Some(Permissions::Full.name()),
            ..Turn::default()
        };
        let sent = serde_json::to_value(&turn).unwrap();
        assert_eq!(sent, json!({ "text": "hi", "permissions": "full" }));
    }

    #[test]
    fn messages_are_told_apart_by_their_role() {
        let messages: Vec<Message> = read(json!([
            { "role": "user", "text": "find it", "time": 1 },
            { "role": "tool", "call": "1", "tool": "search_clipboard", "title": "Search", "state": "done", "outcome": "3" },
            { "role": "assistant", "text": "Here", "interrupted": true },
            { "role": "summary", "text": "…", "count": 4 }
        ]))
        .unwrap();
        assert!(matches!(&messages[0], Message::User { text, .. } if text == "find it"));
        assert!(
            matches!(&messages[1], Message::Tool(call) if call.outcome.as_deref() == Some("3"))
        );
        assert!(matches!(
            &messages[2],
            Message::Assistant {
                interrupted: true,
                ..
            }
        ));
        assert!(matches!(&messages[3], Message::Summary { count: 4 }));
    }
}
