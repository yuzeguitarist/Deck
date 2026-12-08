//! Connecting Deck to AI apps: what goes into the configuration of each, and putting it there.

use std::env;
use std::fs;
use std::io::IsTerminal;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{anyhow, Result};
use crossterm::event::{KeyCode, KeyEvent};
use serde::Serialize;
use serde_json::{json, Value};

use crate::cli::{McpSetupArgs, McpSetupClient};
use crate::output::{self, Ending, Exit};
use crate::term::{Color, Line, Session, Style};
use crate::text::{app, mcp as text, Text};
use crate::ui::{Choice, Menu};

const MCP_SERVER_KEY: &str = "deck";
const OPENCODE_SCHEMA_URL: &str = "https://opencode.ai/config.json";

/// Lets the person choose among the apps that are installed, and configures those.
pub async fn choose_and_write(as_json: bool) -> Result<()> {
    if as_json || !Session::is_possible() || !std::io::stdout().is_terminal() {
        return Err(output::usage(&app::NEEDS_TERMINAL));
    }
    let command = resolve_command(None);
    let mut choices = Vec::new();
    for client in selected_clients(McpSetupClient::All) {
        if is_client_installed(client) {
            let path = default_target_path(client)?;
            let status = inspect_target_config(client, &path).status;
            choices.push(Candidate {
                client,
                is_chosen: true,
                about: format!("{status}  {}", path_to_string(&path)),
            });
        }
    }
    if choices.is_empty() {
        output::print(&Line::from(text::SETUP_WIZARD_NONE_DETECTED.get()));
        output::print(&Line::styled(
            text::SETUP_WIZARD_NONE_DETECTED_HINT.get(),
            Style::DIM,
        ));
        return Ok(());
    }

    let choices: Vec<_> = choices.into_iter().map(Candidate::into_choice).collect();
    let mut menu = Menu::new(
        text::SETUP_WIZARD_TITLE.get(),
        &text::SETUP_WIZARD_HINT,
        choices,
    );
    let mut session = Session::start()?;
    let toggle = |menu: &mut Menu<Candidate>, key: KeyEvent| {
        if key.code == KeyCode::Char(' ') {
            menu.change(|choice| {
                choice.value.is_chosen = !choice.value.is_chosen;
                choice.title = choice.value.title();
            });
        }
    };
    let is_confirmed = menu.choose(&mut session, toggle).await?.is_some();
    drop(session);
    if !is_confirmed {
        return Err(Ending::quiet(Exit::Interrupted));
    }
    let chosen: Vec<McpSetupClient> = menu
        .values()
        .filter(|candidate| candidate.is_chosen)
        .map(|candidate| candidate.client)
        .collect();
    if chosen.is_empty() {
        output::print(&Line::from(text::SETUP_WIZARD_NO_SELECTION.get()));
        return Ok(());
    }
    let entries = run_setup_clients(&chosen, None, &command, true)?;
    print_entries(&entries, false);
    Ok(())
}

/// An installed app in the menu.
struct Candidate {
    client: McpSetupClient,
    is_chosen: bool,
    about: String,
}

impl Candidate {
    fn title(&self) -> Line {
        let (mark, style) = if self.is_chosen {
            ("◉ ", Style::color(Color::Green))
        } else {
            ("○ ", Style::DIM)
        };
        let mut title = Line::styled(mark, style);
        title.push(client_label(self.client).get(), Style::PLAIN);
        title
    }

    fn into_choice(self) -> Choice<Self> {
        let (title, about) = (self.title(), self.about.clone());
        Choice::new(self, title, about)
    }
}

pub fn run(args: McpSetupArgs, as_json: bool) -> Result<()> {
    if args.path.is_some() && args.client == McpSetupClient::All {
        return Err(output::usage(
            &text::ERROR_SETUP_PATH_REQUIRES_SINGLE_CLIENT,
        ));
    }
    let command = resolve_command(args.command.as_deref());
    let clients = selected_clients(args.client);
    let entries = run_setup_clients(&clients, args.path.as_deref(), &command, args.write)?;
    if as_json {
        output::print_json(&serde_json::to_value(&entries)?);
    } else {
        print_entries(&entries, true);
    }
    Ok(())
}

/// What was written where, or with `snippets` what there is to write.
fn print_entries(entries: &[SetupEntry], snippets: bool) {
    let row = |label: &Text, value: &str| {
        let mut line = Line::styled(format!("  {label} "), Style::DIM);
        line.push(value, Style::PLAIN);
        output::print(&line);
    };
    for (index, entry) in entries.iter().enumerate() {
        if index > 0 {
            output::print(&Line::new());
        }
        let mut title = Line::styled(entry.client.as_str(), Style::BOLD);
        title.push(format!("  {}", entry.mode), Style::DIM);
        output::print(&title);
        row(&text::SETUP_LABEL_PATH, &entry.path);
        if let Some(backup) = &entry.backup_path {
            row(&text::SETUP_LABEL_BACKUP, backup);
        }
        if snippets {
            row(&text::SETUP_LABEL_COMMAND, &entry.command);
            output::print(&Line::new());
            output::print_text(entry.snippet.trim_end());
            output::print(&Line::new());
        }
        for note in &entry.notes {
            output::print(&Line::styled(format!("  {note}"), Style::DIM));
        }
    }
}

fn run_setup_clients(
    clients: &[McpSetupClient],
    path_override: Option<&Path>,
    command: &str,
    write: bool,
) -> Result<Vec<SetupEntry>> {
    let mut entries = Vec::with_capacity(clients.len());

    for client in clients.iter().copied() {
        let plan = build_setup_plan(client, path_override, command)?;
        let (mode, backup_path) = if write {
            match write_setup_plan(&plan)? {
                SetupWriteOutcome::Written { backup_path } => (SetupMode::Written, backup_path),
                SetupWriteOutcome::AlreadyPresent => (SetupMode::AlreadyPresent, None),
            }
        } else {
            (SetupMode::Preview, None)
        };

        entries.push(plan.into_output(mode, command, backup_path));
    }

    Ok(entries)
}

fn selected_clients(client: McpSetupClient) -> Vec<McpSetupClient> {
    match client {
        McpSetupClient::All => vec![
            McpSetupClient::ClaudeDesktop,
            McpSetupClient::Cursor,
            McpSetupClient::Codex,
            McpSetupClient::Opencode,
        ],
        client => vec![client],
    }
}

fn client_label(client: McpSetupClient) -> &'static Text {
    match client {
        McpSetupClient::ClaudeDesktop => &text::CLIENT_CLAUDE_DESKTOP,
        McpSetupClient::Cursor => &text::CLIENT_CURSOR,
        McpSetupClient::Codex => &text::CLIENT_CODEX,
        McpSetupClient::Opencode => &text::CLIENT_OPENCODE,
        McpSetupClient::All => unreachable!(),
    }
}

fn is_client_installed(client: McpSetupClient) -> bool {
    if default_target_path(client)
        .map(|path| path.exists())
        .unwrap_or(false)
    {
        return true;
    }

    match client {
        McpSetupClient::ClaudeDesktop => app_bundle_exists(
            &[
                "/Applications/Claude.app",
                "/Applications/Claude Desktop.app",
            ],
            &["Claude.app", "Claude Desktop.app"],
        ),
        McpSetupClient::Cursor => app_bundle_exists(&["/Applications/Cursor.app"], &["Cursor.app"]),
        McpSetupClient::Codex => find_command_in_path("codex").is_some(),
        McpSetupClient::Opencode => find_command_in_path("opencode").is_some(),
        McpSetupClient::All => false,
    }
}

fn app_bundle_exists(system_paths: &[&str], user_app_names: &[&str]) -> bool {
    if system_paths.iter().any(|path| Path::new(path).exists()) {
        return true;
    }

    home_dir()
        .map(|home| {
            user_app_names
                .iter()
                .map(|name| home.join("Applications").join(name))
                .any(|path| path.exists())
        })
        .unwrap_or(false)
}

fn build_setup_plan(
    client: McpSetupClient,
    path_override: Option<&Path>,
    command: &str,
) -> Result<SetupPlan> {
    let path = match path_override {
        Some(path) => path.to_path_buf(),
        None => default_target_path(client)?,
    };

    match client {
        McpSetupClient::ClaudeDesktop => {
            let server_value = json!({
                "type": "stdio",
                "command": command,
                "args": ["mcp", "serve"],
            });
            let snippet = serde_json::to_string_pretty(&json_mcp_snippet(
                "mcpServers",
                server_value.clone(),
            ))?;

            Ok(SetupPlan {
                client_label: &text::CLIENT_CLAUDE_DESKTOP,
                path,
                snippet,
                notes: vec![&text::SETUP_NOTE_RESTART_CLIENT],
                kind: SetupPlanKind::JsonMcpServers {
                    root_key: "mcpServers",
                    server_value,
                },
            })
        }
        McpSetupClient::Cursor => {
            let server_value = json!({
                "type": "stdio",
                "command": command,
                "args": ["mcp", "serve"],
            });
            let snippet = serde_json::to_string_pretty(&json_mcp_snippet(
                "mcpServers",
                server_value.clone(),
            ))?;

            Ok(SetupPlan {
                client_label: &text::CLIENT_CURSOR,
                path,
                snippet,
                notes: vec![
                    &text::SETUP_NOTE_CURSOR_GLOBAL,
                    &text::SETUP_NOTE_RESTART_CLIENT,
                ],
                kind: SetupPlanKind::JsonMcpServers {
                    root_key: "mcpServers",
                    server_value,
                },
            })
        }
        McpSetupClient::Codex => {
            let snippet = build_codex_snippet(command);
            Ok(SetupPlan {
                client_label: &text::CLIENT_CODEX,
                path,
                snippet,
                notes: vec![&text::SETUP_NOTE_RESTART_CLIENT],
                kind: SetupPlanKind::CodexToml,
            })
        }
        McpSetupClient::Opencode => {
            let server_value = opencode_server_value(command);
            let snippet = serde_json::to_string_pretty(&opencode_snippet(command))?;

            Ok(SetupPlan {
                client_label: &text::CLIENT_OPENCODE,
                path,
                snippet,
                notes: vec![&text::SETUP_NOTE_RESTART_CLIENT],
                kind: SetupPlanKind::OpencodeJson { server_value },
            })
        }
        McpSetupClient::All => unreachable!(),
    }
}

fn write_setup_plan(plan: &SetupPlan) -> Result<SetupWriteOutcome> {
    match &plan.kind {
        SetupPlanKind::JsonMcpServers {
            root_key,
            server_value,
        } => write_json_mcp_config(&plan.path, root_key, server_value),
        SetupPlanKind::CodexToml => write_codex_config(&plan.path, &plan.snippet),
        SetupPlanKind::OpencodeJson { server_value } => {
            write_opencode_config(&plan.path, server_value)
        }
    }
}

fn write_json_mcp_config(
    path: &Path,
    root_key: &str,
    server_value: &Value,
) -> Result<SetupWriteOutcome> {
    ensure_parent_dir(path)?;

    let mut root = if path.exists() {
        let text = fs::read_to_string(path)?;
        if text.trim().is_empty() {
            json!({})
        } else {
            serde_json::from_str::<Value>(&text).map_err(|err| {
                anyhow!(
                    text::ERROR_SETUP_INVALID_JSON.fill(&[&path_to_string(path), &err.to_string()])
                )
            })?
        }
    } else {
        json!({})
    };

    let root_object = root
        .as_object_mut()
        .ok_or_else(|| anyhow!(text::ERROR_SETUP_INVALID_ROOT.fill(&[&path_to_string(path)])))?;

    let section = root_object
        .entry(root_key.to_string())
        .or_insert_with(|| json!({}));
    let section_object = section.as_object_mut().ok_or_else(|| {
        anyhow!(text::ERROR_SETUP_INVALID_SECTION.fill(&[&root_key, &path_to_string(path)]))
    })?;

    if section_object.get(MCP_SERVER_KEY) == Some(server_value) {
        return Ok(SetupWriteOutcome::AlreadyPresent);
    }

    section_object.insert(MCP_SERVER_KEY.to_string(), server_value.clone());
    let rendered = format!("{}\n", serde_json::to_string_pretty(&root)?);
    let backup_path = create_backup_if_needed(path)?;
    fs::write(path, rendered)?;
    Ok(SetupWriteOutcome::Written { backup_path })
}

fn write_codex_config(path: &Path, snippet: &str) -> Result<SetupWriteOutcome> {
    ensure_parent_dir(path)?;

    let existing = if path.exists() {
        fs::read_to_string(path)?
    } else {
        String::new()
    };

    if existing.contains("[mcp_servers.deck]") {
        return Ok(SetupWriteOutcome::AlreadyPresent);
    }

    let mut rendered = existing;
    if !rendered.trim().is_empty() {
        if !rendered.ends_with('\n') {
            rendered.push('\n');
        }
        rendered.push('\n');
    }
    rendered.push_str(snippet);
    let backup_path = create_backup_if_needed(path)?;
    fs::write(path, rendered)?;
    Ok(SetupWriteOutcome::Written { backup_path })
}

fn write_opencode_config(path: &Path, server_value: &Value) -> Result<SetupWriteOutcome> {
    ensure_parent_dir(path)?;

    let mut root = if path.exists() {
        let text = fs::read_to_string(path)?;
        if text.trim().is_empty() {
            json!({})
        } else {
            serde_json::from_str::<Value>(&text).map_err(|err| {
                anyhow!(
                    text::ERROR_SETUP_INVALID_JSON.fill(&[&path_to_string(path), &err.to_string()])
                )
            })?
        }
    } else {
        json!({
            "$schema": OPENCODE_SCHEMA_URL,
        })
    };

    let root_object = root
        .as_object_mut()
        .ok_or_else(|| anyhow!(text::ERROR_SETUP_INVALID_ROOT.fill(&[&path_to_string(path)])))?;
    root_object
        .entry("$schema".to_string())
        .or_insert_with(|| Value::String(OPENCODE_SCHEMA_URL.to_string()));

    let section = root_object
        .entry("mcp".to_string())
        .or_insert_with(|| json!({}));
    let section_object = section.as_object_mut().ok_or_else(|| {
        anyhow!(text::ERROR_SETUP_INVALID_SECTION.fill(&[&"mcp", &path_to_string(path)]))
    })?;

    if section_object.get(MCP_SERVER_KEY) == Some(server_value) {
        return Ok(SetupWriteOutcome::AlreadyPresent);
    }

    section_object.insert(MCP_SERVER_KEY.to_string(), server_value.clone());
    let rendered = format!("{}\n", serde_json::to_string_pretty(&root)?);
    let backup_path = create_backup_if_needed(path)?;
    fs::write(path, rendered)?;
    Ok(SetupWriteOutcome::Written { backup_path })
}

fn ensure_parent_dir(path: &Path) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    Ok(())
}

fn create_backup_if_needed(path: &Path) -> Result<Option<PathBuf>> {
    if !path.exists() {
        return Ok(None);
    }

    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let file_name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("config");
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let mut backup_path = parent.join(format!("{}.deckclip.bak.{}", file_name, timestamp));
    let mut suffix = 1;

    while backup_path.exists() {
        backup_path = parent.join(format!(
            "{}.deckclip.bak.{}.{}",
            file_name, timestamp, suffix
        ));
        suffix += 1;
    }

    fs::copy(path, &backup_path)?;
    Ok(Some(backup_path))
}

fn default_target_path(client: McpSetupClient) -> Result<PathBuf> {
    match client {
        McpSetupClient::ClaudeDesktop => home_dir()
            .map(|home| {
                home.join("Library/Application Support/Claude")
                    .join("claude_desktop_config.json")
            })
            .ok_or_else(|| anyhow!(text::ERROR_HOME_UNAVAILABLE.get())),
        McpSetupClient::Cursor => home_dir()
            .map(|home| home.join(".cursor/mcp.json"))
            .ok_or_else(|| anyhow!(text::ERROR_HOME_UNAVAILABLE.get())),
        McpSetupClient::Codex => home_dir()
            .map(|home| home.join(".codex/config.toml"))
            .ok_or_else(|| anyhow!(text::ERROR_HOME_UNAVAILABLE.get())),
        McpSetupClient::Opencode => home_dir()
            .map(|home| home.join(".config/opencode/opencode.json"))
            .ok_or_else(|| anyhow!(text::ERROR_HOME_UNAVAILABLE.get())),
        McpSetupClient::All => unreachable!(),
    }
}

fn home_dir() -> Option<PathBuf> {
    env::var_os("HOME").map(PathBuf::from)
}

pub fn resolve_command(command_override: Option<&str>) -> String {
    if let Some(command) = command_override {
        if !command.trim().is_empty() {
            return command.to_string();
        }
    }

    if find_command_in_path("deckclip").is_some() {
        return "deckclip".to_string();
    }

    env::current_exe()
        .map(path_to_string)
        .unwrap_or_else(|_| "deckclip".to_string())
}

pub fn find_command_in_path(command: &str) -> Option<PathBuf> {
    let paths = env::var_os("PATH")?;
    env::split_paths(&paths)
        .map(|dir| dir.join(command))
        .find(|candidate| candidate.is_file())
}

fn build_codex_snippet(command: &str) -> String {
    format!(
        "[mcp_servers.{server}]\ncommand = {command}\nargs = [\"mcp\", \"serve\"]\n",
        server = MCP_SERVER_KEY,
        command = toml_string(command),
    )
}

fn json_mcp_snippet(root_key: &str, server_value: Value) -> Value {
    let mut servers = serde_json::Map::new();
    servers.insert(MCP_SERVER_KEY.to_string(), server_value);

    let mut root = serde_json::Map::new();
    root.insert(root_key.to_string(), Value::Object(servers));
    Value::Object(root)
}

fn opencode_snippet(command: &str) -> Value {
    let mut root = serde_json::Map::new();
    root.insert(
        "$schema".to_string(),
        Value::String(OPENCODE_SCHEMA_URL.to_string()),
    );

    let mut mcp = serde_json::Map::new();
    mcp.insert(MCP_SERVER_KEY.to_string(), opencode_server_value(command));

    root.insert("mcp".to_string(), Value::Object(mcp));
    Value::Object(root)
}

fn opencode_server_value(command: &str) -> Value {
    json!({
        "type": "local",
        "command": [command, "mcp", "serve"],
        "enabled": true,
    })
}

fn toml_string(value: &str) -> String {
    format!("{:?}", value)
}

pub fn path_to_string(path: impl AsRef<Path>) -> String {
    path.as_ref().display().to_string()
}

#[derive(Debug, Serialize)]
pub struct SetupTarget {
    pub client: String,
    pub path: String,
    file_exists: bool,
    configured: bool,
    pub status: String,
}

/// How each app Deck can be connected to is configured now.
pub fn targets() -> Vec<SetupTarget> {
    let clients = selected_clients(McpSetupClient::All);
    clients.into_iter().map(SetupTarget::new).collect()
}

impl SetupTarget {
    pub fn new(client: McpSetupClient) -> Self {
        let client_label = client_label(client).to_string();

        match default_target_path(client) {
            Ok(path) => {
                let inspection = inspect_target_config(client, &path);
                Self {
                    client: client_label,
                    path: path_to_string(&path),
                    file_exists: inspection.file_exists,
                    configured: inspection.configured,
                    status: inspection.status,
                }
            }
            Err(err) => Self {
                client: client_label,
                path: String::new(),
                file_exists: false,
                configured: false,
                status: err.to_string(),
            },
        }
    }
}

struct Inspection {
    file_exists: bool,
    configured: bool,
    status: String,
}

fn inspect_target_config(client: McpSetupClient, path: &Path) -> Inspection {
    if !path.exists() {
        return Inspection {
            file_exists: false,
            configured: false,
            status: text::DOCTOR_TARGET_FILE_MISSING.to_string(),
        };
    }

    match client {
        McpSetupClient::ClaudeDesktop | McpSetupClient::Cursor => {
            inspect_json_target_config(path, "mcpServers")
        }
        McpSetupClient::Codex => inspect_text_target_config(path, "[mcp_servers.deck]"),
        McpSetupClient::Opencode => inspect_json_target_config(path, "mcp"),
        McpSetupClient::All => unreachable!(),
    }
}

fn inspect_json_target_config(path: &Path, root_key: &str) -> Inspection {
    let text = match fs::read_to_string(path) {
        Ok(text) => text,
        Err(err) => {
            return Inspection {
                file_exists: true,
                configured: false,
                status: text::DOCTOR_TARGET_READ_FAILED.fill(&[&err.to_string()]),
            };
        }
    };

    if text.trim().is_empty() {
        return Inspection {
            file_exists: true,
            configured: false,
            status: text::DOCTOR_TARGET_NOT_CONFIGURED.to_string(),
        };
    }

    let root = match serde_json::from_str::<Value>(&text) {
        Ok(root) => root,
        Err(err) => {
            return Inspection {
                file_exists: true,
                configured: false,
                status: text::DOCTOR_TARGET_INVALID_JSON.fill(&[&err.to_string()]),
            };
        }
    };

    let configured = root
        .get(root_key)
        .and_then(Value::as_object)
        .map(|servers| servers.contains_key(MCP_SERVER_KEY))
        .unwrap_or(false);

    Inspection {
        file_exists: true,
        configured,
        status: if configured {
            text::DOCTOR_TARGET_CONFIGURED.to_string()
        } else {
            text::DOCTOR_TARGET_NOT_CONFIGURED.to_string()
        },
    }
}

fn inspect_text_target_config(path: &Path, needle: &str) -> Inspection {
    match fs::read_to_string(path) {
        Ok(text) => {
            let configured = text.contains(needle);
            Inspection {
                file_exists: true,
                configured,
                status: if configured {
                    text::DOCTOR_TARGET_CONFIGURED.to_string()
                } else {
                    text::DOCTOR_TARGET_NOT_CONFIGURED.to_string()
                },
            }
        }
        Err(err) => Inspection {
            file_exists: true,
            configured: false,
            status: text::DOCTOR_TARGET_READ_FAILED.fill(&[&err.to_string()]),
        },
    }
}

struct SetupPlan {
    client_label: &'static Text,
    path: PathBuf,
    snippet: String,
    notes: Vec<&'static Text>,
    kind: SetupPlanKind,
}

impl SetupPlan {
    fn into_output(
        self,
        mode: SetupMode,
        command: &str,
        backup_path: Option<PathBuf>,
    ) -> SetupEntry {
        SetupEntry {
            client: self.client_label.to_string(),
            mode: mode.label().to_string(),
            path: path_to_string(self.path),
            command: command.to_string(),
            backup_path: backup_path.map(|path| path_to_string(&path)),
            snippet: self.snippet,
            notes: self.notes.iter().map(|note| note.to_string()).collect(),
        }
    }
}

enum SetupPlanKind {
    JsonMcpServers {
        root_key: &'static str,
        server_value: Value,
    },
    CodexToml,
    OpencodeJson {
        server_value: Value,
    },
}

enum SetupWriteOutcome {
    Written { backup_path: Option<PathBuf> },
    AlreadyPresent,
}

enum SetupMode {
    Preview,
    Written,
    AlreadyPresent,
}

impl SetupMode {
    fn label(&self) -> &'static Text {
        match self {
            SetupMode::Preview => &text::SETUP_MODE_PREVIEW,
            SetupMode::Written => &text::SETUP_MODE_WRITTEN,
            SetupMode::AlreadyPresent => &text::SETUP_MODE_ALREADY_PRESENT,
        }
    }
}

#[derive(Debug, Serialize)]
struct SetupEntry {
    client: String,
    mode: String,
    path: String,
    command: String,
    backup_path: Option<String>,
    snippet: String,
    notes: Vec<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn write_json_config_merges_existing_servers() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-json-test");
        let file_path = temp_dir.join("claude_desktop_config.json");
        let _ = fs::remove_dir_all(&temp_dir);

        ensure_parent_dir(&file_path).unwrap();
        fs::write(
            &file_path,
            serde_json::to_string_pretty(&json!({
                "mcpServers": {
                    "existing": {
                        "command": "existing",
                        "args": ["serve"],
                    }
                }
            }))
            .unwrap(),
        )
        .unwrap();

        let outcome = write_json_mcp_config(
            &file_path,
            "mcpServers",
            &json!({ "command": "deckclip", "args": ["mcp", "serve"] }),
        )
        .unwrap();

        let backup_path = match outcome {
            SetupWriteOutcome::Written { backup_path } => backup_path,
            SetupWriteOutcome::AlreadyPresent => panic!("expected config write"),
        };
        match backup_path.as_ref() {
            Some(path) => assert!(path.exists()),
            None => panic!("expected backup path"),
        }

        let updated: Value =
            serde_json::from_str(&fs::read_to_string(&file_path).unwrap()).unwrap();
        assert!(updated["mcpServers"]["existing"].is_object());
        assert_eq!(updated["mcpServers"]["deck"]["command"], "deckclip");

        let _ = fs::remove_dir_all(&temp_dir);
    }

    #[test]
    fn write_codex_config_appends_once() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-codex-test");
        let file_path = temp_dir.join("config.toml");
        let _ = fs::remove_dir_all(&temp_dir);

        ensure_parent_dir(&file_path).unwrap();
        fs::write(&file_path, "model = \"gpt-5\"\n").unwrap();

        let snippet = build_codex_snippet("deckclip");
        let outcome = write_codex_config(&file_path, &snippet).unwrap();
        let backup_path = match outcome {
            SetupWriteOutcome::Written { backup_path } => backup_path,
            SetupWriteOutcome::AlreadyPresent => panic!("expected config write"),
        };
        match backup_path.as_ref() {
            Some(path) => assert!(path.exists()),
            None => panic!("expected backup path"),
        }

        let second = write_codex_config(&file_path, &snippet).unwrap();
        assert!(matches!(second, SetupWriteOutcome::AlreadyPresent));

        let content = fs::read_to_string(&file_path).unwrap();
        assert!(content.contains("[mcp_servers.deck]"));

        let _ = fs::remove_dir_all(&temp_dir);
    }

    #[test]
    fn build_setup_plan_for_cursor_uses_stdio_transport() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-cursor-plan");
        let file_path = temp_dir.join("mcp.json");
        let _ = fs::remove_dir_all(&temp_dir);

        let plan = build_setup_plan(McpSetupClient::Cursor, Some(&file_path), "deckclip").unwrap();
        assert!(plan.snippet.contains("\"type\": \"stdio\""));
        assert!(plan
            .notes
            .iter()
            .any(|note| note.en == text::SETUP_NOTE_CURSOR_GLOBAL.en));

        let _ = fs::remove_dir_all(&temp_dir);
    }

    #[test]
    fn write_opencode_config_merges_existing_servers() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-opencode-test");
        let file_path = temp_dir.join("opencode.json");
        let _ = fs::remove_dir_all(&temp_dir);

        ensure_parent_dir(&file_path).unwrap();
        fs::write(
            &file_path,
            serde_json::to_string_pretty(&json!({
                "$schema": OPENCODE_SCHEMA_URL,
                "mcp": {
                    "existing": {
                        "type": "local",
                        "command": ["existing", "serve"],
                    }
                }
            }))
            .unwrap(),
        )
        .unwrap();

        let outcome =
            write_opencode_config(&file_path, &opencode_server_value("deckclip")).unwrap();
        let backup_path = match outcome {
            SetupWriteOutcome::Written { backup_path } => backup_path,
            SetupWriteOutcome::AlreadyPresent => panic!("expected config write"),
        };
        match backup_path.as_ref() {
            Some(path) => assert!(path.exists()),
            None => panic!("expected backup path"),
        }

        let updated: Value =
            serde_json::from_str(&fs::read_to_string(&file_path).unwrap()).unwrap();
        assert!(updated["mcp"]["existing"].is_object());
        assert_eq!(updated["mcp"]["deck"]["type"], "local");
        assert_eq!(updated["mcp"]["deck"]["command"][0], "deckclip");

        let _ = fs::remove_dir_all(&temp_dir);
    }

    #[test]
    fn inspect_json_target_config_reports_configured_status() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-doctor-json-configured");
        let file_path = temp_dir.join("cursor-mcp.json");
        let _ = fs::remove_dir_all(&temp_dir);

        ensure_parent_dir(&file_path).unwrap();
        fs::write(
            &file_path,
            serde_json::to_string_pretty(&json!({
                "mcpServers": {
                    "deck": {
                        "command": "deckclip",
                        "args": ["mcp", "serve"],
                    }
                }
            }))
            .unwrap(),
        )
        .unwrap();

        let inspection = inspect_json_target_config(&file_path, "mcpServers");
        assert!(inspection.file_exists);
        assert!(inspection.configured);
        assert_eq!(
            inspection.status,
            text::DOCTOR_TARGET_CONFIGURED.to_string()
        );

        let _ = fs::remove_dir_all(&temp_dir);
    }

    #[test]
    fn inspect_json_target_config_reports_missing_entry() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-doctor-json-missing");
        let file_path = temp_dir.join("cursor-mcp.json");
        let _ = fs::remove_dir_all(&temp_dir);

        ensure_parent_dir(&file_path).unwrap();
        fs::write(&file_path, "{\n  \"mcpServers\": {}\n}\n").unwrap();

        let inspection = inspect_json_target_config(&file_path, "mcpServers");
        assert!(inspection.file_exists);
        assert!(!inspection.configured);
        assert_eq!(
            inspection.status,
            text::DOCTOR_TARGET_NOT_CONFIGURED.to_string()
        );

        let _ = fs::remove_dir_all(&temp_dir);
    }

    #[test]
    fn inspect_text_target_config_reports_configured_status() {
        let temp_dir = std::env::temp_dir().join("deckclip-mcp-doctor-text-configured");
        let file_path = temp_dir.join("config.toml");
        let _ = fs::remove_dir_all(&temp_dir);

        ensure_parent_dir(&file_path).unwrap();
        fs::write(
            &file_path,
            "[mcp_servers.deck]\ncommand = \"deckclip\"\nargs = [\"mcp\", \"serve\"]\n",
        )
        .unwrap();

        let inspection = inspect_text_target_config(&file_path, "[mcp_servers.deck]");
        assert!(inspection.file_exists);
        assert!(inspection.configured);
        assert_eq!(
            inspection.status,
            text::DOCTOR_TARGET_CONFIGURED.to_string()
        );

        let _ = fs::remove_dir_all(&temp_dir);
    }
}
