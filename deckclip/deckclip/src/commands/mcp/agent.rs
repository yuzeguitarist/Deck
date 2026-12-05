//! The MCP server the agent of a Deck AI chat starts to reach Deck's tools.
//!
//! Deck starts the agent (Claude Code, the Cursor CLI or the Antigravity CLI) with this server and
//! names the chat's session in `DECKCLIP_AGENT_SESSION`, and its socket and token in
//! `DECKCLIP_SOCKET` and `DECKCLIP_TOKEN`. The tool list and every call are passed on to Deck, which
//! runs each call within the turn the chat is answering, approvals included.

use std::env;
use std::path::PathBuf;
use std::sync::Arc;

use anyhow::{anyhow, Result};
use deckclip_core::{Config, DeckClient};
use rmcp::model::{
    CallToolRequestParams, CallToolResponse, CallToolResult, ContentBlock, ErrorData,
    Implementation, ListToolsResult, PaginatedRequestParams, ServerCapabilities, ServerConfig,
    Tool,
};
use rmcp::service::{serve_server, RequestContext};
use rmcp::transport::io::stdio;
use rmcp::{RoleServer, ServerHandler};
use serde_json::{Map, Value};

const SESSION_ENV: &str = "DECKCLIP_AGENT_SESSION";
const SOCKET_ENV: &str = "DECKCLIP_SOCKET";
const TOKEN_ENV: &str = "DECKCLIP_TOKEN";

pub(super) async fn serve() -> Result<()> {
    let relay = AgentRelay::from_env()?;
    let running = serve_server(relay, stdio()).await?;
    let _ = running.waiting().await?;
    Ok(())
}

#[derive(Clone)]
struct AgentRelay {
    session: String,
    config: Config,
}

impl AgentRelay {
    fn from_env() -> Result<Self> {
        let session = env::var(SESSION_ENV)
            .ok()
            .filter(|value| !value.trim().is_empty())
            .ok_or_else(|| {
                anyhow!("{SESSION_ENV} is not set; Deck starts this server for an AI chat")
            })?;
        let mut config = Config::default();
        if let Some(path) = env::var_os(SOCKET_ENV) {
            config.socket_path = PathBuf::from(path);
        }
        if let Some(path) = env::var_os(TOKEN_ENV) {
            config.token_path = PathBuf::from(path);
        }
        Ok(Self { session, config })
    }

    /// A connection of its own for each request, so calls the agent makes at once run at once.
    fn client(&self) -> DeckClient {
        DeckClient::new(self.config.clone())
    }
}

impl ServerHandler for AgentRelay {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new("deck", env!("CARGO_PKG_VERSION")))
    }

    async fn list_tools(
        &self,
        _request: Option<PaginatedRequestParams>,
        _context: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, ErrorData> {
        let response = self
            .client()
            .agent_tools(&self.session)
            .await
            .map_err(|error| ErrorData::internal_error(error.to_string(), None))?;
        let listed = response
            .data
            .as_ref()
            .and_then(|data| data.get("tools"))
            .and_then(Value::as_array)
            .map(|tools| tools.iter().filter_map(tool_from_json).collect())
            .unwrap_or_default();
        Ok(ListToolsResult::with_all_items(listed))
    }

    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        _context: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, ErrorData> {
        let arguments = Value::Object(request.arguments.unwrap_or_default());
        let result = match self
            .client()
            .agent_call(&self.session, &request.name, arguments)
            .await
        {
            Ok(response) => answer(response.data.as_ref()),
            Err(error) => CallToolResult::error(vec![ContentBlock::text(format!(
                "Deck could not run the tool: {error}"
            ))]),
        };
        Ok(result.into())
    }
}

/// Deck's answer to a call, as the tool's result.
fn answer(data: Option<&Value>) -> CallToolResult {
    let text = data
        .and_then(|data| data.get("text"))
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let failed = data
        .and_then(|data| data.get("isError"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let content = vec![ContentBlock::text(text)];
    if failed {
        CallToolResult::error(content)
    } else {
        CallToolResult::success(content)
    }
}

/// A tool as Deck lists it: name, description and the JSON Schema of its arguments.
fn tool_from_json(value: &Value) -> Option<Tool> {
    let name = value.get("name")?.as_str()?.to_string();
    let description = value
        .get("description")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let schema = value
        .get("inputSchema")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_else(|| Map::from_iter([("type".to_string(), Value::from("object"))]));
    Some(Tool::new(name, description, Arc::new(schema)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn tools_keep_their_schema() {
        let tool = tool_from_json(&json!({
            "name": "search_clipboard",
            "description": "Search",
            "inputSchema": {"type": "object", "properties": {"query": {"type": "string"}}}
        }))
        .expect("a tool");
        assert_eq!(tool.name, "search_clipboard");
        assert_eq!(tool.description.as_deref(), Some("Search"));
        assert!(tool.input_schema.get("properties").is_some());
    }

    #[test]
    fn a_tool_without_a_schema_takes_an_object() {
        let tool = tool_from_json(&json!({"name": "list"})).expect("a tool");
        assert_eq!(tool.input_schema.get("type"), Some(&json!("object")));
        assert!(tool_from_json(&json!({"description": "no name"})).is_none());
    }

    #[test]
    fn deck_reports_failed_calls_as_tool_errors() {
        let failed = answer(Some(&json!({"text": "denied", "isError": true})));
        assert_eq!(failed.is_error, Some(true));
        let done = answer(Some(&json!({"text": "ok"})));
        assert_eq!(done.is_error, Some(false));
    }
}
