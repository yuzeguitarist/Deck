use std::path::PathBuf;

use clap::{Parser, Subcommand, ValueEnum};
use clap_complete::Shell;

#[derive(Parser)]
#[command(
    name = "deckclip",
    about = "DeckClip — Deck 剪贴板管理工具的命令行接口",
    long_about = "DeckClip — Deck 剪贴板管理工具的命令行接口\n\n\
                  AI Agent 可直接调用上述命令操作 Deck 剪贴板。\n\
                  详细用法: deckclip <command> --help",
    version = env!("CARGO_PKG_VERSION"),
    propagate_version = true
)]
pub struct Cli {
    /// Output in JSON format (for scripts)
    #[arg(long, global = true)]
    pub json: bool,

    #[command(subcommand)]
    pub command: Option<Commands>,
}

#[derive(Subcommand)]
pub enum Commands {
    /// Check Deck App connection status
    Health,

    /// Write text to Deck clipboard
    Write(WriteArgs),

    /// Read latest clipboard entry
    Read,

    /// Quick-paste a panel item (1-9)
    Paste(PasteArgs),

    /// Control the panel
    Panel {
        /// Panel action
        #[command(subcommand)]
        action: PanelAction,
    },

    /// AI features (run/search/transform)
    Ai(AiCommand),

    /// Interactive AI chat
    Chat,

    /// Configure AI login and model providers
    Login,

    /// Deck MCP bridge and client setup
    Mcp(McpCommand),

    /// Generate shell completion script
    Completion {
        /// Shell type
        shell: Shell,
    },

    /// Show version info
    Version,
}

// ─── Write ───

#[derive(clap::Args)]
pub struct WriteArgs {
    /// Text to write (reads from stdin if omitted)
    pub text: Option<String>,

    /// Tag name
    #[arg(long)]
    pub tag: Option<String>,

    /// Tag ID
    #[arg(long)]
    pub tag_id: Option<String>,

    /// Skip smart rules
    #[arg(long)]
    pub raw: bool,
}

// ─── Paste ───

#[derive(clap::Args)]
pub struct PasteArgs {
    /// Panel item index (1-9)
    #[arg(value_parser = clap::value_parser!(u32).range(1..=9))]
    pub index: u32,

    /// Paste as plain text
    #[arg(long)]
    pub plain: bool,

    /// Target app (Bundle ID)
    #[arg(long)]
    pub target: Option<String>,
}

// ─── Panel ───

#[derive(Subcommand)]
pub enum PanelAction {
    /// Toggle panel visibility
    Toggle,
}

// ─── AI ───

#[derive(clap::Args)]
pub struct AiCommand {
    #[command(subcommand)]
    pub action: AiAction,
}

#[derive(Subcommand)]
pub enum AiAction {
    /// Run AI processing
    Run(AiRunArgs),

    /// AI search clipboard history
    Search(AiSearchArgs),

    /// AI text transformation
    Transform(AiTransformArgs),
}

// ─── MCP ───

#[derive(clap::Args)]
pub struct McpCommand {
    #[command(subcommand)]
    pub action: Option<McpAction>,
}

#[derive(Subcommand)]
pub enum McpAction {
    #[command(hide = true)]
    /// Run the Deck MCP bridge in the foreground over stdio
    Serve,

    /// List MCP tools and their parameters
    Tools,

    /// Check the Deck MCP runtime and configuration
    Doctor,

    /// Stop Deck MCP serve processes that look idle
    Cleanup(McpCleanupArgs),

    /// Print or write MCP client configuration snippets
    Setup(McpSetupArgs),

    #[command(hide = true)]
    /// Run the MCP server a Deck AI chat's agent uses to reach Deck's tools
    Agent,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
pub enum McpSetupClient {
    ClaudeDesktop,
    Cursor,
    Codex,
    Opencode,
    All,
}

#[derive(clap::Args)]
pub struct McpSetupArgs {
    /// Target MCP client
    #[arg(long, value_enum, default_value = "all")]
    pub client: McpSetupClient,

    /// Write to the default configuration file
    #[arg(long)]
    pub write: bool,

    /// Override the configuration file path
    #[arg(long)]
    pub path: Option<PathBuf>,

    /// Override the deckclip launch command
    #[arg(long)]
    pub command: Option<String>,
}

#[derive(clap::Args)]
pub struct McpCleanupArgs {
    /// Stop deckclip mcp serve processes running longer than this many hours
    #[arg(long, default_value_t = 2.0)]
    pub idle_hours: f64,

    /// Only list the processes that would be stopped; send no SIGTERM
    #[arg(long)]
    pub dry_run: bool,
}

#[derive(clap::Args)]
pub struct AiRunArgs {
    /// AI prompt
    pub prompt: String,

    /// Input text (reads from stdin if omitted)
    #[arg(long)]
    pub text: Option<String>,

    /// Auto-save result to clipboard
    #[arg(long)]
    pub save: bool,

    /// Save to tag ID
    #[arg(long)]
    pub tag_id: Option<String>,
}

#[derive(clap::Args)]
pub struct AiSearchArgs {
    /// Search query
    pub query: String,

    /// Search mode
    #[arg(long)]
    pub mode: Option<String>,

    /// Result count (default 10, max 50)
    #[arg(long, default_value = "10")]
    pub limit: u32,
}

#[derive(clap::Args)]
pub struct AiTransformArgs {
    /// AI prompt
    pub prompt: String,

    /// Text to transform (reads from stdin if omitted)
    #[arg(long)]
    pub text: Option<String>,

    /// Plugin ID
    #[arg(long)]
    pub plugin: Option<String>,
}
