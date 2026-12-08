//! Deck for AI apps that speak MCP: the server they start, and setting them up to do so.

mod agent;
mod processes;
mod server;
mod setup;

use anyhow::Result;
use deckclip_core::DeckClient;

use crate::cli::McpAction;

pub async fn run(deck: DeckClient, action: Option<McpAction>, as_json: bool) -> Result<()> {
    match action {
        Some(McpAction::Serve) => server::serve(deck).await,
        Some(McpAction::Agent) => agent::serve(deck).await,
        Some(McpAction::Tools) => {
            server::print_tools(as_json);
            Ok(())
        }
        Some(McpAction::Doctor) => processes::run_doctor(&deck, as_json).await,
        Some(McpAction::Cleanup(args)) => processes::run_cleanup(args, as_json),
        Some(McpAction::Setup(args)) => setup::run(args, as_json),
        None => setup::choose_and_write(as_json).await,
    }
}
