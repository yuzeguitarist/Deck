//! The MCP server that lets other AI apps use Deck.

use std::borrow::Cow;
use std::time::Duration;

use anyhow::{bail, Result};
use deckclip_core::{DeckClient, DeckError};
use deckclip_protocol::cmd;
use rmcp::handler::server::wrapper::{Json, Parameters};
use rmcp::handler::server::ServerHandler;
use rmcp::model::{
    ErrorData, Implementation, ListToolsResult, ServerCapabilities, ServerConfig, Tool,
};
use rmcp::service::serve_server;
use rmcp::transport::io::stdio;
use rmcp::{tool, tool_handler, tool_router};
use schemars::{json_schema, JsonSchema, Schema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use tokio::time::timeout;

use crate::commands::ask::{answer_quietly, searching, transforming};
use crate::deck::Turn;
use crate::output::{self, explain};
use crate::term::{Line, Style};
use crate::text::mcp as text;

const INITIALIZE_TIMEOUT_ENV: &str = "DECKCLIP_MCP_INITIALIZE_TIMEOUT_SECONDS";
const DEFAULT_INITIALIZE_TIMEOUT_SECS: u64 = 60;

pub async fn serve(deck: DeckClient) -> Result<()> {
    let server = DeckMcpServer { deck };
    let seconds = std::env::var(INITIALIZE_TIMEOUT_ENV)
        .ok()
        .and_then(|raw| raw.trim().parse().ok())
        .unwrap_or(DEFAULT_INITIALIZE_TIMEOUT_SECS);
    let running = if seconds == 0 {
        serve_server(server, stdio()).await?
    } else {
        match timeout(Duration::from_secs(seconds), serve_server(server, stdio())).await {
            Ok(result) => result?,
            Err(_) => bail!(text::ERROR_INITIALIZE_TIMEOUT.fill(&[&seconds])),
        }
    };
    let _ = running.waiting().await?;
    Ok(())
}

/// Server instructions sent to MCP clients.
const INSTRUCTIONS: &str = "Deck keeps the history of everything copied on this Mac. These tools read, search, change and add to it, and run the text transforms and script plugins installed in Deck.";

/// How a tool is described, to models and to the people who set them up.
struct About {
    name: &'static str,
    title: &'static str,
    description: &'static str,
    input: &'static str,
}

macro_rules! about {
    ($($name:literal: $title:literal, $description:literal, $input:literal;)*) => {
        &[$(About {
            name: $name,
            title: $title,
            description: $description,
            input: $input,
        }),*]
    };
}

static TOOLS: &[About] = about! {
    "deck_health_status": "Check Connection", "Check whether Deck is running and can be reached.", "No parameters";
    "deck_read_latest_clipboard": "Read Newest Item", "Read the newest item of the clipboard history, with its item_id, type, app and time.", "No parameters";
    "deck_list_clipboard_items": "List Items", "List the newest items of the clipboard history.", "limit?, before?";
    "deck_search_clipboard_items": "Search Items", "Search the clipboard history and return the items found.", "query, mode?, limit?";
    "deck_read_clipboard_item": "Read Item", "Read the whole text of one item. Lists and searches shorten long texts.", "item_id";
    "deck_write_clipboard_text": "Save Text", "Save text in the clipboard history.", "text, tag?, tag_id?, title?, copy?, raw?";
    "deck_copy_clipboard_item": "Copy Item", "Copy an item of the history to the system clipboard, ready to paste.", "item_id, plain?";
    "deck_update_clipboard_items": "Update Items", "Set the tag or the title of items.", "item_ids, tag?, title?";
    "deck_list_tags": "List Tags", "List the tags.", "No parameters";
    "deck_search_clipboard_history": "Ask About Clipboard History", "Ask Deck's AI a question about the clipboard history.", "query, mode?, limit?";
    "deck_transform_clipboard_text": "Rewrite Text", "Rewrite text with Deck's AI. Without text, the newest item is used.", "prompt, text?, plugin?";
    "deck_list_transforms": "List Text Transforms", "List the built-in text transforms, such as formatting JSON or decoding Base64.", "No parameters";
    "deck_run_transform": "Run Text Transform", "Convert text with a built-in transform. It runs on this Mac, without AI.", "transform, input";
    "deck_list_script_plugins": "List Script Plugins", "List the installed script plugins.", "query?, limit?";
    "deck_read_script_plugin": "Read Script Plugin", "Read the manifest and the files of a script plugin.", "plugin_id";
    "deck_run_script_transform": "Run Script Plugin", "Convert text with a script plugin. A plugin that uses the network has to be allowed in Deck first.", "plugin_id, input";
};

fn described(mut tool: Tool) -> Tool {
    if let Some(about) = TOOLS.iter().find(|about| about.name == tool.name) {
        tool.title = Some(about.title.to_string());
        tool.description = Some(Cow::Borrowed(about.description));
    }
    tool
}

/// Prints the tools for people who set up an AI app.
pub fn print_tools(as_json: bool) {
    let tools = DeckMcpServer::tool_router().list_all();
    let is_read_only = |about: &About| {
        let tool = tools.iter().find(|tool| tool.name == about.name);
        let annotations = tool.and_then(|tool| tool.annotations.as_ref());
        annotations
            .and_then(|it| it.read_only_hint)
            .unwrap_or(false)
    };
    if as_json {
        let described = TOOLS.iter().map(|about| {
            json!({
                "name": about.name, "description": about.description,
                "input": about.input, "read_only": is_read_only(about),
            })
        });
        output::print_json(&Value::Array(described.collect()));
        return;
    }
    for about in TOOLS {
        let mut line = Line::styled(about.name, Style::BOLD);
        if is_read_only(about) {
            line.push(format!("  {}", text::TOOLS_LABEL_READ_ONLY), Style::DIM);
        }
        output::print(&line);
        output::print(&Line::from(format!("  {}", about.description)));
        output::print(&Line::styled(format!("  {}", about.input), Style::DIM));
        output::print(&Line::new());
    }
    output::print(&Line::styled(text::TOOLS_FOOTER.get(), Style::DIM));
}

struct DeckMcpServer {
    deck: DeckClient,
}

type Reply = Result<Json<ToolPayload>, ErrorData>;

impl DeckMcpServer {
    async fn ask(&self, tool: &str, command: &str, args: Value) -> Reply {
        let data = self.deck.request_patiently(command, args).await;
        data.map(|data| payload(tool, data)).map_err(tool_error)
    }

    /// Lets Deck's AI answer.
    async fn answer(&self, tool: &str, turn: &Turn) -> Reply {
        let answer = answer_quietly(&self.deck, turn).await.map_err(|error| {
            let message = explain(&error);
            ErrorData::internal_error(message.clone(), Some(json!({ "message": message })))
        })?;
        let data = json!({ "text": answer.text, "conversation_id": answer.chat.id });
        Ok(payload(tool, data))
    }
}

fn payload(tool: &str, data: Value) -> Json<ToolPayload> {
    Json(ToolPayload {
        tool: tool.to_string(),
        text: data["text"].as_str().map(str::to_string),
        data: match data {
            Value::Object(fields) => Some(fields),
            other => Some(Map::from_iter([("value".to_string(), other)])),
        },
    })
}

fn tool_error(error: DeckError) -> ErrorData {
    let message = explain(&error.into());
    ErrorData::internal_error(message.clone(), Some(json!({ "message": message })))
}

// The macro finds the schema of the results by their type as it is written here.
#[tool_router]
impl DeckMcpServer {
    #[tool(
        name = "deck_health_status",
        description = "Check whether the local Deck App bridge is available.",
        annotations(read_only_hint = true)
    )]
    async fn health_status(&self) -> Result<Json<ToolPayload>, ErrorData> {
        self.ask("deck_health_status", cmd::HEALTH, json!({})).await
    }

    #[tool(
        name = "deck_read_latest_clipboard",
        description = "Read the latest clipboard item from Deck.",
        annotations(read_only_hint = true)
    )]
    async fn read_latest_clipboard(&self) -> Result<Json<ToolPayload>, ErrorData> {
        let name = "deck_read_latest_clipboard";
        self.ask(name, cmd::CLIPBOARD_LATEST, json!({})).await
    }

    #[tool(
        name = "deck_list_clipboard_items",
        description = "List recent clipboard items from Deck as structured metadata.",
        annotations(read_only_hint = true)
    )]
    async fn list_clipboard_items(
        &self,
        params: Parameters<ListItems>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "limit": params.0.limit, "before": params.0.before });
        let name = "deck_list_clipboard_items";
        self.ask(name, cmd::CLIPBOARD_LIST, args).await
    }

    #[tool(
        name = "deck_search_clipboard_items",
        description = "Search clipboard history and return structured items instead of a natural-language summary.",
        annotations(read_only_hint = true)
    )]
    async fn search_clipboard_items(
        &self,
        params: Parameters<Search>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let Search { query, mode, limit } = params.0;
        let args = json!({ "query": query, "mode": mode, "limit": limit });
        let name = "deck_search_clipboard_items";
        self.ask(name, cmd::CLIPBOARD_SEARCH, args).await
    }

    #[tool(
        name = "deck_read_clipboard_item",
        description = "Read the whole text of one clipboard item.",
        annotations(read_only_hint = true)
    )]
    async fn read_clipboard_item(
        &self,
        params: Parameters<ItemId>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "id": params.0.item_id });
        let name = "deck_read_clipboard_item";
        self.ask(name, cmd::CLIPBOARD_GET, args).await
    }

    #[tool(
        name = "deck_write_clipboard_text",
        description = "Write text into Deck's clipboard history."
    )]
    async fn write_clipboard_text(
        &self,
        params: Parameters<WriteText>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let params = params.0;
        let args = json!({
            "text": params.text, "tag": params.tag, "tagId": params.tag_id,
            "title": params.title, "copy": params.copy, "raw": params.raw,
        });
        self.ask("deck_write_clipboard_text", cmd::WRITE, args)
            .await
    }

    #[tool(
        name = "deck_copy_clipboard_item",
        description = "Put a clipboard item back on the system clipboard, ready to paste."
    )]
    async fn copy_clipboard_item(
        &self,
        params: Parameters<CopyItem>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "id": params.0.item_id, "plain": params.0.plain });
        let name = "deck_copy_clipboard_item";
        self.ask(name, cmd::CLIPBOARD_COPY, args).await
    }

    #[tool(
        name = "deck_update_clipboard_items",
        description = "Give clipboard items a tag or a title."
    )]
    async fn update_clipboard_items(
        &self,
        params: Parameters<UpdateItems>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let UpdateItems {
            item_ids,
            tag,
            title,
        } = params.0;
        let args = json!({ "ids": item_ids, "tag": tag, "title": title });
        let name = "deck_update_clipboard_items";
        self.ask(name, cmd::CLIPBOARD_UPDATE, args).await
    }

    #[tool(
        name = "deck_list_tags",
        description = "List the tags of Deck's clipboard history.",
        annotations(read_only_hint = true)
    )]
    async fn list_tags(&self) -> Result<Json<ToolPayload>, ErrorData> {
        self.ask("deck_list_tags", cmd::TAGS_LIST, json!({})).await
    }

    #[tool(
        name = "deck_search_clipboard_history",
        description = "Search clipboard history using Deck AI.",
        annotations(read_only_hint = true)
    )]
    async fn search_clipboard_history(
        &self,
        params: Parameters<Search>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let Search { query, mode, limit } = params.0;
        let turn = searching(&query, mode.as_deref().unwrap_or("auto"), limit.min(50));
        self.answer("deck_search_clipboard_history", &turn).await
    }

    #[tool(
        name = "deck_transform_clipboard_text",
        description = "Transform text with Deck AI or an installed script plugin. If text is omitted, Deck uses the latest clipboard item."
    )]
    async fn transform_clipboard_text(
        &self,
        params: Parameters<TransformWithAI>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let params = params.0;
        let text = match params.text {
            Some(text) => text,
            None => {
                let latest = self.deck.request(cmd::READ, json!({})).await;
                let latest = latest.map_err(tool_error)?;
                let missing = || "The newest item has no text.".to_string();
                let text = latest["text"].as_str().map(str::to_string);
                text.ok_or_else(|| ErrorData::internal_error(missing(), None))?
            }
        };
        let name = "deck_transform_clipboard_text";
        if let Some(plugin) = params.plugin {
            let args = json!({ "plugin_id": plugin, "input": text });
            return self.ask(name, cmd::SCRIPT_TRANSFORM_RUN, args).await;
        }
        self.answer(name, &transforming(params.prompt, text)).await
    }

    #[tool(
        name = "deck_list_transforms",
        description = "List Deck's built-in text transforms, such as formatting JSON or decoding Base64.",
        annotations(read_only_hint = true)
    )]
    async fn list_transforms(&self) -> Result<Json<ToolPayload>, ErrorData> {
        self.ask("deck_list_transforms", cmd::TRANSFORMS_LIST, json!({}))
            .await
    }

    #[tool(
        name = "deck_run_transform",
        description = "Convert text with one of Deck's built-in transforms.",
        annotations(read_only_hint = true)
    )]
    async fn run_transform(
        &self,
        params: Parameters<RunTransform>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "operation": params.0.transform, "input": params.0.input });
        self.ask("deck_run_transform", cmd::TRANSFORM_RUN, args)
            .await
    }

    #[tool(
        name = "deck_list_script_plugins",
        description = "List installed Deck script plugins so external agents can discover available automation capabilities.",
        annotations(read_only_hint = true)
    )]
    async fn list_script_plugins(
        &self,
        params: Parameters<ListPlugins>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "query": params.0.query, "limit": params.0.limit });
        let name = "deck_list_script_plugins";
        self.ask(name, cmd::SCRIPT_PLUGINS_LIST, args).await
    }

    #[tool(
        name = "deck_read_script_plugin",
        description = "Read a Deck script plugin manifest and main file contents for analysis or review.",
        annotations(read_only_hint = true)
    )]
    async fn read_script_plugin(
        &self,
        params: Parameters<PluginId>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "plugin_id": params.0.plugin_id });
        let name = "deck_read_script_plugin";
        self.ask(name, cmd::SCRIPT_PLUGIN_READ, args).await
    }

    #[tool(
        name = "deck_run_script_transform",
        description = "Run an installed Deck script plugin to transform, clean, format, or template text."
    )]
    async fn run_script_transform(
        &self,
        params: Parameters<RunPlugin>,
    ) -> Result<Json<ToolPayload>, ErrorData> {
        let args = json!({ "plugin_id": params.0.plugin_id, "input": params.0.input });
        let name = "deck_run_script_transform";
        self.ask(name, cmd::SCRIPT_TRANSFORM_RUN, args).await
    }
}

#[tool_handler(
    name = "deckclip-mcp",
    instructions = "Bridge Deck's local clipboard and AI workflow tools into the Deck app running on this machine."
)]
impl ServerHandler for DeckMcpServer {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new(
                "deckclip-mcp",
                env!("CARGO_PKG_VERSION"),
            ))
            .with_instructions(INSTRUCTIONS)
    }

    async fn list_tools(
        &self,
        _request: Option<rmcp::model::PaginatedRequestParams>,
        _context: rmcp::service::RequestContext<rmcp::RoleServer>,
    ) -> Result<ListToolsResult, ErrorData> {
        let tools = Self::tool_router().list_all();
        let tools = tools.into_iter().map(described).collect();
        Ok(ListToolsResult::with_all_items(tools))
    }

    fn get_tool(&self, name: &str) -> Option<Tool> {
        Self::tool_router().get(name).cloned().map(described)
    }
}

#[derive(Debug, Deserialize, JsonSchema)]
struct ItemId {
    item_id: i64,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct CopyItem {
    item_id: i64,
    /// Without formatting.
    #[serde(default)]
    plain: bool,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct UpdateItems {
    item_ids: Vec<i64>,
    /// A tag's name. It is made if there is none, and an empty name takes the tag off.
    #[serde(default)]
    tag: Option<String>,
    #[serde(default)]
    title: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct WriteText {
    text: String,
    #[serde(default)]
    tag: Option<String>,
    #[serde(default)]
    tag_id: Option<String>,
    #[serde(default)]
    title: Option<String>,
    /// Also put the text on the system clipboard.
    #[serde(default)]
    copy: bool,
    #[serde(default)]
    raw: bool,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct ListItems {
    #[serde(default = "twenty")]
    limit: u32,
    /// Start after this item, to page through the history.
    #[serde(default)]
    before: Option<i64>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct Search {
    query: String,
    #[serde(default)]
    mode: Option<String>,
    #[serde(default = "ten")]
    limit: u32,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct TransformWithAI {
    prompt: String,
    #[serde(default)]
    text: Option<String>,
    #[serde(default)]
    plugin: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct RunTransform {
    transform: String,
    input: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct ListPlugins {
    #[serde(default)]
    query: Option<String>,
    #[serde(default = "thirty")]
    limit: u32,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct PluginId {
    plugin_id: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct RunPlugin {
    plugin_id: String,
    input: String,
}

fn ten() -> u32 {
    10
}

fn twenty() -> u32 {
    20
}

fn thirty() -> u32 {
    30
}

#[derive(Debug, Serialize, JsonSchema)]
struct ToolPayload {
    tool: String,
    text: Option<String>,
    #[schemars(schema_with = "object_schema")]
    data: Option<Map<String, Value>>,
}

fn object_schema(_: &mut SchemaGenerator) -> Schema {
    json_schema!({ "type": "object", "additionalProperties": true })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_tool_is_described_in_every_language() {
        let mut served: Vec<String> = DeckMcpServer::tool_router()
            .list_all()
            .into_iter()
            .map(|tool| tool.name.to_string())
            .collect();
        let mut described: Vec<&str> = TOOLS.iter().map(|about| about.name).collect();
        served.sort_unstable();
        described.sort_unstable();
        assert_eq!(served, described);
    }

    #[test]
    fn results_are_objects() {
        let Json(listed) = payload("x", json!(["a", "b"]));
        assert_eq!(listed.data.unwrap()["value"], json!(["a", "b"]));
        let Json(read) = payload("x", json!({ "text": "hello" }));
        assert_eq!(read.text.as_deref(), Some("hello"));
        let tools = DeckMcpServer::tool_router().list_all();
        let schema = tools[0].output_schema.as_ref().unwrap();
        assert_eq!(schema["properties"]["data"]["type"], "object");
    }

    #[test]
    fn plugin_tools_are_not_marked_read_only() {
        let tools = DeckMcpServer::tool_router().list_all();
        for name in ["deck_transform_clipboard_text", "deck_run_script_transform"] {
            let tool = tools
                .iter()
                .find(|t| t.name.as_ref() == name)
                .unwrap_or_else(|| panic!("missing MCP tool {name}"));
            let is_read_only = tool
                .annotations
                .as_ref()
                .and_then(|a| a.read_only_hint)
                .unwrap_or(false);
            assert!(
                !is_read_only,
                "{name} must not advertise read_only_hint = true"
            );
        }
    }
}
