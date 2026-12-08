use serde::{Deserialize, Serialize};
use serde_json::Value;

// ─── Handshake ───

/// deckclip's first frame: a nonce for Deck to prove itself with.
#[derive(Debug, Serialize, Deserialize)]
pub struct Hello {
    pub v: u32,
    pub nonce: String,
}

/// Deck's answer: its own nonce, and proof that it knows the shared token.
#[derive(Debug, Serialize, Deserialize)]
pub struct Welcome {
    pub v: u32,
    pub nonce: String,
    pub proof: String,
    /// Deck's version.
    #[serde(default)]
    pub app: String,
}

/// deckclip's proof that it knows the token too.
#[derive(Debug, Serialize, Deserialize)]
pub struct Proof {
    pub proof: String,
}

// ─── Requests ───

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Request {
    pub id: u64,
    pub cmd: String,
    #[serde(default)]
    pub args: Value,
}

/// What Deck sends for a request: any number of events, then one result.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Reply {
    pub id: u64,
    /// The name of an event; absent in the result.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub event: Option<String>,
    /// Whether the request succeeded; only in the result.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ok: Option<bool>,
    #[serde(default, skip_serializing_if = "Value::is_null")]
    pub data: Value,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<ErrorInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ErrorInfo {
    pub code: String,
    pub message: String,
}

// ─── Commands ───

pub mod cmd {
    pub const HEALTH: &str = "health";

    pub const READ: &str = "read";
    pub const WRITE: &str = "write";
    pub const PASTE: &str = "paste";
    pub const PANEL: &str = "panel";

    pub const CLIPBOARD_LATEST: &str = "clipboard.latest";
    pub const CLIPBOARD_LIST: &str = "clipboard.list";
    pub const CLIPBOARD_SEARCH: &str = "clipboard.search";
    pub const CLIPBOARD_GET: &str = "clipboard.get";
    pub const CLIPBOARD_COPY: &str = "clipboard.copy";
    pub const CLIPBOARD_UPDATE: &str = "clipboard.update";
    pub const CLIPBOARD_DELETE: &str = "clipboard.delete";
    /// Sends every new clip as an event until the request is cancelled.
    pub const CLIPBOARD_WATCH: &str = "clipboard.watch";
    pub const TAGS_LIST: &str = "tags.list";
    pub const TRANSFORMS_LIST: &str = "transforms.list";
    pub const TRANSFORM_RUN: &str = "transform.run";

    pub const SCRIPT_PLUGINS_LIST: &str = "script.plugins.list";
    pub const SCRIPT_PLUGIN_READ: &str = "script.plugin.read";
    pub const SCRIPT_TRANSFORM_RUN: &str = "script.transform.run";

    /// The AI accounts, their models and usage, and the chosen model.
    pub const AI_STATE: &str = "ai.state";
    /// Sends that state now and whenever it changes, wherever it was changed.
    pub const AI_WATCH: &str = "ai.watch";
    pub const AI_SELECT: &str = "ai.select";
    pub const AI_PERMISSIONS: &str = "ai.permissions";
    /// Signs in to a plan; events tell how far it is.
    pub const AI_SIGN_IN: &str = "ai.sign_in";
    /// Saves an API key, or the address of a local server.
    pub const AI_SAVE_KEY: &str = "ai.save_key";
    pub const AI_REMOVE: &str = "ai.remove";
    pub const AI_REFRESH: &str = "ai.refresh";

    /// Answers a message; events carry the answer as it is written.
    pub const CHAT_SEND: &str = "chat.send";
    /// Gets the model ready while a message is being written.
    pub const CHAT_PREPARE: &str = "chat.prepare";
    pub const CHAT_APPROVE: &str = "chat.approve";
    pub const CHAT_STOP: &str = "chat.stop";
    pub const CHAT_LIST: &str = "chat.list";
    pub const CHAT_GET: &str = "chat.get";
    pub const CHAT_RENAME: &str = "chat.rename";
    pub const CHAT_DELETE: &str = "chat.delete";
    pub const CHAT_COMPACT: &str = "chat.compact";
    /// The clip that was copied last, to begin a chat with.
    pub const CHAT_NEWEST: &str = "chat.newest";
    /// What the person wrote in their newest chats.
    pub const CHAT_PROMPTS: &str = "chat.prompts";
    /// The current clipboard, or a file's bytes, as something to attach to a message.
    pub const CHAT_ATTACHMENT: &str = "chat.attachment";

    /// The tools Deck offers the agent of one AI chat, for the MCP server that agent started.
    pub const AGENT_TOOLS: &str = "ai.agent.tools";
    /// Runs one of those tools within the turn the chat is answering.
    pub const AGENT_CALL: &str = "ai.agent.call";

    /// Ends another request of this connection.
    pub const CANCEL: &str = "cancel";
}

pub mod event {
    /// The chat a message went to, with its id and title.
    pub const CHAT: &str = "chat";
    pub const TEXT: &str = "text";
    /// A tool call that started or ended.
    pub const TOOL: &str = "tool";
    /// A tool call that waits for `chat.approve`.
    pub const APPROVAL: &str = "approval";
    pub const COMPACTING: &str = "compacting";
    pub const STATE: &str = "state";
    pub const CLIP: &str = "clip";
    pub const SIGN_IN: &str = "sign_in";
}
