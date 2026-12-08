//! What can be typed after `deckclip`.

use std::path::PathBuf;

use clap::{Args, Parser, Subcommand, ValueEnum};
use clap_complete::Shell;

use crate::text::help;

/// Styles that fit the rest of deckclip: bold names, nothing coloured.
const STYLES: clap::builder::Styles = clap::builder::Styles::styled()
    .header(anstyle::Style::new().bold())
    .usage(anstyle::Style::new().bold())
    .literal(anstyle::Style::new().bold())
    .placeholder(anstyle::Style::new().dimmed());

#[derive(Parser)]
#[command(
    name = "deckclip",
    version,
    about = help::ABOUT.get(),
    override_usage = "deckclip [OPTIONS] [PROMPT]\n  deckclip <COMMAND>",
    styles = STYLES,
    args_conflicts_with_subcommands = true,
    disable_help_subcommand = true,
    after_help = help::EXAMPLES.get(),
)]
pub struct Cli {
    #[command(flatten)]
    pub chat: ChatArgs,

    #[arg(long, global = true, help = help::JSON.get(), help_heading = help::GENERAL.get())]
    pub json: bool,

    #[command(subcommand)]
    pub command: Option<Command>,
}

#[derive(Args, Default, Clone)]
#[command(next_help_heading = help::CHATTING.get())]
pub struct ChatArgs {
    #[arg(value_name = "PROMPT", help = help::PROMPT.get())]
    pub prompt: Option<String>,

    #[arg(short, long, help = help::PRINT.get())]
    pub print: bool,

    #[arg(short, long = "continue", help = help::CONTINUE.get(), conflicts_with = "resume")]
    pub continue_last: bool,

    #[arg(short, long, value_name = "CHAT", num_args = 0..=1, default_missing_value = "", help = help::RESUME.get())]
    pub resume: Option<String>,

    #[arg(short, long, env = "DECKCLIP_MODEL", hide_env = true, help = help::MODEL.get())]
    pub model: Option<String>,

    #[arg(short, long, help = help::EFFORT.get())]
    pub effort: Option<String>,

    #[arg(long, value_enum, value_name = "MODE", help = help::PERMISSIONS.get())]
    pub permissions: Option<Permissions>,

    #[arg(short, long, help = help::YES.get(), conflicts_with = "permissions")]
    pub yes: bool,

    #[arg(long, value_name = "NAMES", value_delimiter = ',', help = help::TOOLS.get())]
    pub tools: Option<Vec<String>>,

    #[arg(long, value_name = "TEXT", help = help::SYSTEM.get())]
    pub system: Option<String>,

    #[arg(long = "clip", value_name = "ID", help = help::CLIP.get())]
    pub clips: Vec<ClipName>,

    #[arg(short, long = "file", value_name = "PATH", help = help::FILE.get())]
    pub files: Vec<PathBuf>,

    #[arg(short, long, value_enum, value_name = "FORMAT", help = help::OUTPUT.get())]
    pub output: Option<Format>,

    #[arg(long, help = help::COPY_ANSWER.get())]
    pub copy: bool,

    #[arg(long, help = help::SAVE_ANSWER.get())]
    pub save: bool,

    #[arg(short, long, help = help::BACKGROUND.get())]
    pub background: bool,

    #[arg(long, help = help::NOTIFY.get(), requires = "background")]
    pub notify: bool,

    #[arg(short, long, help = help::QUIET.get())]
    pub quiet: bool,
}

/// What the AI may do without asking.
#[derive(ValueEnum, Clone, Copy, PartialEq, Eq, Debug)]
pub enum Permissions {
    Ask,
    Auto,
    Full,
}

#[derive(ValueEnum, Clone, Copy, PartialEq, Eq, Debug)]
pub enum Format {
    Text,
    Json,
    StreamJson,
}

/// A clip by its id, or by its place in the history as `@1` for the newest.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum ClipName {
    Id(i64),
    Place(u32),
}

impl std::str::FromStr for ClipName {
    type Err = String;

    fn from_str(text: &str) -> Result<Self, String> {
        let name = match text.strip_prefix('@') {
            Some(place) => place.parse().ok().filter(|it| *it > 0).map(Self::Place),
            None => text.trim_start_matches('#').parse().ok().map(Self::Id),
        };
        name.ok_or_else(|| help::BAD_CLIP_NAME.to_string())
    }
}

#[derive(Subcommand)]
pub enum Command {
    #[command(about = help::CMD_LIST.get(), visible_alias = "ls")]
    List(ListArgs),
    #[command(about = help::CMD_SEARCH.get())]
    Search(SearchArgs),
    #[command(about = help::CMD_GET.get(), visible_alias = "cat")]
    Get(GetArgs),
    #[command(about = help::CMD_PICK.get())]
    Pick(PickArgs),
    #[command(about = help::CMD_COPY.get())]
    Copy(CopyArgs),
    #[command(about = help::CMD_WRITE.get())]
    Write(WriteArgs),
    #[command(about = help::CMD_READ.get())]
    Read,
    #[command(about = help::CMD_WATCH.get())]
    Watch(WatchArgs),
    #[command(about = help::CMD_TAG.get())]
    Tag(TagArgs),
    #[command(about = help::CMD_TAGS.get())]
    Tags,
    #[command(about = help::CMD_DELETE.get(), visible_alias = "rm")]
    Delete(DeleteArgs),
    #[command(about = help::CMD_PASTE.get())]
    Paste(PasteArgs),
    #[command(about = help::CMD_TRANSFORM.get())]
    Transform(TransformArgs),
    #[command(about = help::CMD_PANEL.get())]
    Panel(PanelArgs),
    #[command(about = help::CMD_CHAT.get())]
    Chat(ChatArgs),
    #[command(about = help::CMD_CHATS.get())]
    Chats(ChatsArgs),
    #[command(about = help::CMD_LOGIN.get())]
    Login(LoginArgs),
    #[command(about = help::CMD_LOGOUT.get())]
    Logout(LogoutArgs),
    #[command(about = help::CMD_MODEL.get())]
    Model(ModelArgs),
    #[command(about = help::CMD_USAGE.get())]
    Usage,
    #[command(about = help::CMD_AI.get(), hide = true)]
    Ai(AiArgs),
    #[command(about = help::CMD_MCP.get())]
    Mcp(McpArgs),
    #[command(about = help::CMD_COMPLETION.get())]
    Completion { shell: Shell },
    #[command(about = help::CMD_HEALTH.get())]
    Health,
    #[command(about = help::CMD_VERSION.get())]
    Version,
    #[command(about = help::CMD_HELP.get())]
    Help { command: Vec<String> },
}

// ─── Clips ───

/// Which clips, and how to print them.
#[derive(Args)]
pub struct Printing {
    #[arg(short = 'n', long, default_value_t = 20, help = help::LIMIT.get())]
    pub limit: u32,

    #[arg(long, value_name = "TEMPLATE", help = help::TEMPLATE.get())]
    pub format: Option<String>,

    #[arg(short = '0', long, help = help::NUL.get(), conflicts_with = "format")]
    pub null: bool,
}

#[derive(Args)]
pub struct Filters {
    #[arg(long = "type", value_name = "TYPE", help = help::FILTER_TYPE.get())]
    pub types: Vec<String>,

    #[arg(long = "app", value_name = "NAME", help = help::FILTER_APP.get())]
    pub apps: Vec<String>,

    #[arg(long, value_name = "DATE", help = help::FILTER_DATE.get())]
    pub date: Option<String>,

    #[arg(long = "lang", value_name = "LANGUAGE", help = help::FILTER_LANG.get())]
    pub languages: Vec<String>,
}

#[derive(Args)]
pub struct ListArgs {
    #[command(flatten)]
    pub filters: Filters,

    #[arg(long, value_name = "ID", help = help::BEFORE.get())]
    pub before: Option<i64>,

    #[command(flatten)]
    pub printing: Printing,
}

#[derive(Args)]
pub struct SearchArgs {
    #[arg(help = help::QUERY.get(), required = true)]
    pub query: Vec<String>,

    #[arg(short, long, value_enum, default_value_t = SearchMode::Mixed, help = help::SEARCH_MODE.get())]
    pub mode: SearchMode,

    #[command(flatten)]
    pub filters: Filters,

    #[command(flatten)]
    pub printing: Printing,
}

#[derive(ValueEnum, Clone, Copy, PartialEq, Eq, Debug)]
pub enum SearchMode {
    Mixed,
    Exact,
    Fuzzy,
    Regex,
    Semantic,
}

#[derive(Args)]
pub struct GetArgs {
    #[arg(value_name = "CLIP", default_value = "@1", help = help::CLIP_NAME.get())]
    pub clip: ClipName,

    #[arg(short, long, value_name = "PATH", help = help::SAVE_TO.get())]
    pub output: Option<PathBuf>,
}

#[derive(Args)]
pub struct PickArgs {
    #[arg(help = help::PICK_QUERY.get())]
    pub query: Vec<String>,

    #[arg(short, long, help = help::PICK_COPY.get())]
    pub copy: bool,
}

#[derive(Args)]
pub struct CopyArgs {
    #[arg(value_name = "CLIP", default_value = "@1", help = help::CLIP_NAME.get())]
    pub clip: ClipName,

    #[arg(long, help = help::PLAIN.get())]
    pub plain: bool,
}

#[derive(Args)]
pub struct WriteArgs {
    #[arg(help = help::WRITE_TEXT.get())]
    pub text: Option<String>,

    #[arg(long, help = help::TAG_NAME.get())]
    pub tag: Option<String>,

    #[arg(long, hide = true)]
    pub tag_id: Option<String>,

    #[arg(long, help = help::CLIP_TITLE.get())]
    pub title: Option<String>,

    #[arg(short, long, help = help::WRITE_COPY.get())]
    pub copy: bool,

    #[arg(long, help = help::RAW.get())]
    pub raw: bool,
}

#[derive(Args)]
pub struct WatchArgs {
    #[arg(long, value_name = "TEMPLATE", help = help::TEMPLATE.get())]
    pub format: Option<String>,

    #[arg(short = '0', long, help = help::NUL.get(), conflicts_with = "format")]
    pub null: bool,
}

#[derive(Args)]
pub struct TagArgs {
    #[arg(value_name = "CLIP", required = true, help = help::CLIP_NAMES.get())]
    pub clips: Vec<ClipName>,

    #[arg(short, long, required_unless_present = "title", help = help::TAG_NAME.get())]
    pub tag: Option<String>,

    #[arg(long, help = help::CLIP_TITLE.get())]
    pub title: Option<String>,
}

#[derive(Args)]
pub struct DeleteArgs {
    #[arg(value_name = "CLIP", required = true, help = help::CLIP_NAMES.get())]
    pub clips: Vec<ClipName>,

    #[arg(short, long, help = help::DELETE_YES.get())]
    pub yes: bool,
}

#[derive(Args)]
pub struct PasteArgs {
    #[arg(value_parser = clap::value_parser!(u32).range(1..=9), help = help::PASTE_INDEX.get())]
    pub index: u32,

    #[arg(long, help = help::PLAIN.get())]
    pub plain: bool,

    #[arg(long, value_name = "BUNDLE ID", help = help::PASTE_TARGET.get())]
    pub target: Option<String>,
}

#[derive(Args)]
pub struct TransformArgs {
    #[arg(help = help::TRANSFORM_NAME.get())]
    pub name: Option<String>,

    #[arg(help = help::TRANSFORM_TEXT.get())]
    pub text: Option<String>,
}

#[derive(Args)]
pub struct PanelArgs {
    #[command(subcommand)]
    pub action: PanelAction,
}

#[derive(Subcommand)]
pub enum PanelAction {
    #[command(about = help::CMD_PANEL_TOGGLE.get())]
    Toggle,
}

// ─── Chats and accounts ───

#[derive(Args)]
pub struct ChatsArgs {
    #[command(subcommand)]
    pub action: Option<ChatsAction>,
}

#[derive(Subcommand)]
pub enum ChatsAction {
    #[command(about = help::CMD_CHATS_LIST.get(), visible_alias = "ls")]
    List {
        #[arg(help = help::CHATS_QUERY.get())]
        query: Option<String>,
        #[arg(short = 'n', long, default_value_t = 20, help = help::LIMIT.get())]
        limit: u32,
    },
    #[command(about = help::CMD_CHATS_SHOW.get())]
    Show {
        #[arg(default_value = "last", help = help::CHAT_NAME.get())]
        chat: String,
    },
    #[command(about = help::CMD_CHATS_WAIT.get())]
    Wait {
        #[arg(default_value = "last", help = help::CHAT_NAME.get())]
        chat: String,
    },
    #[command(about = help::CMD_CHATS_STOP.get())]
    Stop {
        #[arg(default_value = "last", help = help::CHAT_NAME.get())]
        chat: String,
    },
    #[command(about = help::CMD_CHATS_RENAME.get())]
    Rename {
        #[arg(help = help::CHAT_NAME.get())]
        chat: String,
        #[arg(help = help::CHAT_TITLE.get())]
        title: String,
    },
    #[command(about = help::CMD_CHATS_DELETE.get(), visible_alias = "rm")]
    Delete {
        #[arg(required = true, help = help::CHAT_NAME.get())]
        chats: Vec<String>,
        #[arg(short, long, help = help::DELETE_YES.get())]
        yes: bool,
    },
}

#[derive(Args)]
pub struct LoginArgs {
    #[arg(help = help::ACCOUNT.get())]
    pub account: Option<String>,

    #[arg(long, help = help::KEY_FROM_STDIN.get())]
    pub key_stdin: bool,

    #[arg(long, value_name = "URL", help = help::BASE_URL.get())]
    pub base_url: Option<String>,

    #[arg(long, value_name = "APP", help = help::LOCAL_CLIENT.get())]
    pub client: Option<String>,

    #[arg(long, help = help::LOGIN_STATUS.get(), conflicts_with_all = ["account", "key_stdin"])]
    pub status: bool,
}

#[derive(Args)]
pub struct LogoutArgs {
    #[arg(help = help::ACCOUNT.get())]
    pub account: String,
}

#[derive(Args)]
pub struct ModelArgs {
    #[arg(help = help::MODEL_NAME.get())]
    pub name: Option<String>,

    #[arg(short, long, help = help::EFFORT.get())]
    pub effort: Option<String>,

    #[arg(short, long, help = help::ACCOUNT.get())]
    pub account: Option<String>,

    #[arg(short, long, help = help::MODEL_LIST.get(), conflicts_with = "name")]
    pub list: bool,
}

// ─── Commands from before `deckclip -p` ───

#[derive(Args)]
pub struct AiArgs {
    #[command(subcommand)]
    pub action: AiAction,
}

#[derive(Subcommand)]
pub enum AiAction {
    #[command(about = help::CMD_AI_RUN.get())]
    Run {
        #[arg(help = help::PROMPT.get())]
        prompt: String,
        #[arg(long, help = help::AI_TEXT.get())]
        text: Option<String>,
        #[arg(long, help = help::SAVE_ANSWER.get())]
        save: bool,
        #[arg(long, hide = true)]
        tag_id: Option<String>,
    },
    #[command(about = help::CMD_AI_SEARCH.get())]
    Search {
        #[arg(help = help::QUERY.get())]
        query: String,
        #[arg(long, help = help::SEARCH_MODE.get())]
        mode: Option<String>,
        #[arg(long, default_value_t = 10, help = help::LIMIT.get())]
        limit: u32,
    },
    #[command(about = help::CMD_AI_TRANSFORM.get())]
    Transform {
        #[arg(help = help::PROMPT.get())]
        prompt: String,
        #[arg(long, help = help::AI_TEXT.get())]
        text: Option<String>,
        #[arg(long, hide = true)]
        plugin: Option<String>,
    },
}

// ─── MCP ───

#[derive(Args)]
pub struct McpArgs {
    #[command(subcommand)]
    pub action: Option<McpAction>,
}

#[derive(Subcommand)]
pub enum McpAction {
    #[command(hide = true, about = help::CMD_MCP_SERVE.get())]
    Serve,
    #[command(about = help::CMD_MCP_TOOLS.get())]
    Tools,
    #[command(about = help::CMD_MCP_DOCTOR.get())]
    Doctor,
    #[command(about = help::CMD_MCP_CLEANUP.get())]
    Cleanup(McpCleanupArgs),
    #[command(about = help::CMD_MCP_SETUP.get())]
    Setup(McpSetupArgs),
    #[command(hide = true, about = help::CMD_MCP_AGENT.get())]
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

#[derive(Args)]
pub struct McpSetupArgs {
    #[arg(long, value_enum, default_value = "all", help = help::MCP_CLIENT.get())]
    pub client: McpSetupClient,

    #[arg(long, help = help::MCP_WRITE.get())]
    pub write: bool,

    #[arg(long, help = help::MCP_PATH.get())]
    pub path: Option<PathBuf>,

    #[arg(long, help = help::MCP_COMMAND.get())]
    pub command: Option<String>,
}

#[derive(Args)]
pub struct McpCleanupArgs {
    #[arg(long, default_value_t = 2.0, help = help::MCP_IDLE_HOURS.get())]
    pub idle_hours: f64,

    #[arg(long, help = help::MCP_DRY_RUN.get())]
    pub dry_run: bool,
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::CommandFactory;

    #[test]
    fn the_definition_holds_together() {
        Cli::command().debug_assert();
    }

    #[test]
    fn clips_are_named_by_id_or_place() {
        assert_eq!("812".parse(), Ok(ClipName::Id(812)));
        assert_eq!("#812".parse(), Ok(ClipName::Id(812)));
        assert_eq!("@3".parse(), Ok(ClipName::Place(3)));
        for wrong in ["@0", "@x", "x", ""] {
            assert!(wrong.parse::<ClipName>().is_err(), "{wrong}");
        }
    }

    #[test]
    fn a_prompt_and_a_command_are_told_apart() {
        let cli = Cli::parse_from(["deckclip", "-p", "why does this fail", "-m", "opus"]);
        assert_eq!(cli.chat.prompt.as_deref(), Some("why does this fail"));
        assert!(cli.chat.print && cli.command.is_none());
        let cli = Cli::parse_from(["deckclip", "list", "-n", "3", "--json"]);
        assert!(matches!(cli.command, Some(Command::List(_))) && cli.json);
        let cli = Cli::parse_from(["deckclip", "-r", "-p", "go on"]);
        assert_eq!(cli.chat.resume.as_deref(), Some(""));
    }
}
