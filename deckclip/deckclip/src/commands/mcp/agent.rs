//! The MCP server the agent of a Deck AI chat starts to reach Deck's tools.
//!
//! Deck starts the agent (Claude Code, the Cursor CLI or the Antigravity CLI) with this server and
//! names the chat's session in `DECKCLIP_AGENT_SESSION`, and its socket and token in
//! `DECKCLIP_SOCKET` and `DECKCLIP_TOKEN`. The tool list and every call are passed on to Deck, which
//! runs each call within the turn the chat is answering, approvals included.

use std::env;
use std::sync::Arc;

use anyhow::{Context, Result};
use deckclip_core::DeckClient;
use deckclip_protocol::cmd;
use rmcp::model::{
    CallToolRequestParams, CallToolResponse, CallToolResult, ContentBlock, ErrorData,
    Implementation, ListToolsResult, PaginatedRequestParams, ServerCapabilities, ServerConfig,
    Tool,
};
use rmcp::service::{serve_server, RequestContext};
use rmcp::transport::io::stdio;
use rmcp::{RoleServer, ServerHandler};
use serde_json::{json, Map, Value};

const SESSION_ENV: &str = "DECKCLIP_AGENT_SESSION";

pub(super) async fn serve(deck: DeckClient) -> Result<()> {
    let session = env::var(SESSION_ENV)
        .ok()
        .filter(|value| !value.trim().is_empty())
        .with_context(|| format!("{SESSION_ENV} is not set; Deck starts this server for a chat"))?;
    let running = serve_server(AgentRelay { deck, session }, stdio()).await?;
    let _ = running.waiting().await?;
    Ok(())
}

struct AgentRelay {
    deck: DeckClient,
    session: String,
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
        let args = json!({ "session": self.session });
        let data = self
            .deck
            .request(cmd::AGENT_TOOLS, args)
            .await
            .map_err(|error| ErrorData::internal_error(error.to_string(), None))?;
        let tools = data["tools"].as_array().into_iter().flatten();
        let listed = tools.filter_map(tool_from_json).collect();
        Ok(ListToolsResult::with_all_items(listed))
    }

    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        _context: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, ErrorData> {
        let arguments = request.arguments.unwrap_or_default();
        let args = json!({
            "session": self.session, "name": request.name, "arguments": arguments,
        });
        // A call may wait for the person, so it is given all the time it takes.
        let result = match self.deck.request_patiently(cmd::AGENT_CALL, args).await {
            Ok(data) => answer(&data),
            Err(error) => CallToolResult::error(vec![ContentBlock::text(format!(
                "Deck could not run the tool: {error}"
            ))]),
        };
        Ok(result.into())
    }
}

/// Deck's answer to a call, as the tool's result.
fn answer(data: &Value) -> CallToolResult {
    let text = data["text"].as_str().unwrap_or_default();
    let content = vec![ContentBlock::text(text)];
    if data["isError"] == true {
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
        let failed = answer(&json!({"text": "denied", "isError": true}));
        assert_eq!(failed.is_error, Some(true));
        let done = answer(&json!({"text": "ok"}));
        assert_eq!(done.is_error, Some(false));
    }
}
