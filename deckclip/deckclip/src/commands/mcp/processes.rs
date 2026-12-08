//! The MCP servers that run, and whether they can reach Deck.

use std::collections::HashMap;
use std::env;
use std::path::Path;
use std::process::Command;

use anyhow::{anyhow, Result};
use deckclip_core::{Config, DeckClient};
use deckclip_protocol::cmd;
use serde::Serialize;
use serde_json::json;

use super::setup::{self, find_command_in_path, path_to_string, resolve_command, SetupTarget};
use crate::cli::McpCleanupArgs;
use crate::output::{self, explain};
use crate::term::{Color, Line, Style};
use crate::text::{mcp as text, Text};

pub async fn run_doctor(deck: &DeckClient, as_json: bool) -> Result<()> {
    let config = Config::from_environment();
    let health = match deck.request(cmd::HEALTH, json!({})).await {
        Ok(_) => DoctorHealth {
            ok: true,
            message: text::HEALTH_OK.to_string(),
        },
        Err(error) => DoctorHealth {
            ok: false,
            message: explain(&error.into()),
        },
    };
    let path = |path: &Path| DoctorPathStatus {
        path: path_to_string(path),
        exists: path.exists(),
    };
    let report = DoctorReport {
        recommended_command: resolve_command(None),
        command_in_path: find_command_in_path("deckclip").map(path_to_string),
        current_executable: env::current_exe().ok().map(path_to_string),
        socket: path(&config.socket_path),
        token: path(&config.token_path),
        health,
        targets: setup::targets(),
        processes: list_mcp_serve_processes(),
    };
    if as_json {
        output::print_json(&serde_json::to_value(&report)?);
    } else {
        print_doctor_report(&report);
    }
    Ok(())
}

fn heading(text: &Text) {
    output::print(&Line::styled(text.get(), Style::BOLD));
}

fn row(label: &Text, value: &str) {
    let mut line = Line::styled(format!("  {label} "), Style::DIM);
    line.push(value, Style::PLAIN);
    output::print(&line);
}

fn mark(is_good: bool) -> Line {
    if is_good {
        Line::styled("  ✓ ", Style::color(Color::Green))
    } else {
        Line::styled("  ! ", Style::color(Color::Yellow))
    }
}

fn print_doctor_report(report: &DoctorReport) {
    let missing = || text::COMMON_NOT_FOUND.to_string();
    heading(&text::DOCTOR_SECTION_SERVICE);
    let mut health = mark(report.health.ok);
    health.push(report.health.message.as_str(), Style::PLAIN);
    output::print(&health);
    for (label, file) in [
        (&text::DOCTOR_LABEL_SOCKET_PATH, &report.socket),
        (&text::DOCTOR_LABEL_TOKEN_PATH, &report.token),
    ] {
        let state = if file.exists {
            &text::STATUS_PRESENT
        } else {
            &text::STATUS_MISSING
        };
        row(label, &format!("{} ({state})", file.path));
    }

    output::print(&Line::new());
    heading(&text::DOCTOR_SECTION_BRIDGE);
    let in_path = report.command_in_path.clone().unwrap_or_else(missing);
    let current = report.current_executable.clone().unwrap_or_else(missing);
    row(
        &text::DOCTOR_LABEL_RECOMMENDED_COMMAND,
        &report.recommended_command,
    );
    row(&text::DOCTOR_LABEL_COMMAND_IN_PATH, &in_path);
    row(&text::DOCTOR_LABEL_CURRENT_EXECUTABLE, &current);

    output::print(&Line::new());
    heading(&text::DOCTOR_SECTION_TARGETS);
    for target in &report.targets {
        let mut line = Line::from(format!("  {}", target.client));
        line.push(format!("  {}  {}", target.status, target.path), Style::DIM);
        output::print(&line);
    }

    output::print(&Line::new());
    heading(&text::DOCTOR_SECTION_PROCESSES);
    if report.processes.is_empty() {
        let none = format!("  {}", text::DOCTOR_PROCESS_NONE);
        output::print(&Line::styled(none, Style::DIM));
    }
    for process in &report.processes {
        output::print(&process.line());
    }
}

pub fn run_cleanup(args: McpCleanupArgs, as_json: bool) -> Result<()> {
    if !args.idle_hours.is_finite() || args.idle_hours < 0.0 {
        return Err(output::usage(&text::ERROR_CLEANUP_INVALID_IDLE_HOURS));
    }

    let threshold_seconds = (args.idle_hours * 3600.0).ceil() as u64;
    let current_pid = std::process::id();
    let mut entries = Vec::new();

    for process in list_mcp_serve_processes() {
        let action = if process.pid == current_pid {
            CleanupAction::SkippedCurrent
        } else if process.elapsed_seconds.unwrap_or(0) < threshold_seconds {
            CleanupAction::SkippedTooYoung
        } else if args.dry_run {
            CleanupAction::WouldTerminate
        } else {
            match terminate_process(process.pid) {
                Ok(()) => CleanupAction::Terminated,
                Err(err) => CleanupAction::Failed(err.to_string()),
            }
        };

        entries.push(CleanupProcessEntry { process, action });
    }

    let report = CleanupReport {
        threshold_hours: args.idle_hours,
        threshold_seconds,
        dry_run: args.dry_run,
        scanned_count: entries.len(),
        candidate_count: entries
            .iter()
            .filter(|entry| {
                matches!(
                    entry.action,
                    CleanupAction::WouldTerminate
                        | CleanupAction::Terminated
                        | CleanupAction::Failed(_)
                )
            })
            .count(),
        terminated_count: entries
            .iter()
            .filter(|entry| matches!(entry.action, CleanupAction::Terminated))
            .count(),
        processes: entries,
    };

    if as_json {
        output::print_json(&serde_json::to_value(&report)?);
        return Ok(());
    }
    if report.processes.is_empty() {
        output::print(&Line::from(text::CLEANUP_NONE.get()));
    }
    for entry in &report.processes {
        let mut line = entry.process.line();
        line.push(format!("  {}", entry.action.label()), Style::PLAIN);
        output::print(&line);
    }
    Ok(())
}

fn list_mcp_serve_processes() -> Vec<McpServeProcess> {
    let Ok(output) = Command::new("/bin/ps")
        .args(["-axo", "pid=,ppid=,etime=,comm=,args="])
        .output()
    else {
        return Vec::new();
    };

    if !output.status.success() {
        return Vec::new();
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    let mut all_processes = Vec::new();
    let mut process_names = HashMap::new();

    for line in stdout.lines() {
        let Some(row) = parse_ps_process_row(line) else {
            continue;
        };

        process_names.insert(row.pid, process_display_name(&row));
        all_processes.push(row);
    }

    let mut processes: Vec<McpServeProcess> = all_processes
        .iter()
        .filter(|row| is_deckclip_mcp_serve_command(&row.args))
        .map(|row| McpServeProcess {
            pid: row.pid,
            ppid: row.ppid,
            parent_name: process_names.get(&row.ppid).cloned().unwrap_or_default(),
            elapsed: row.elapsed.clone(),
            elapsed_seconds: parse_ps_elapsed_seconds(&row.elapsed),
            command: row.args.clone(),
        })
        .collect();

    processes.sort_by(|a, b| {
        b.elapsed_seconds
            .unwrap_or(0)
            .cmp(&a.elapsed_seconds.unwrap_or(0))
            .then_with(|| a.pid.cmp(&b.pid))
    });

    processes
}

fn parse_ps_process_row(line: &str) -> Option<PsProcessRow> {
    let mut fields = line.split_whitespace();
    let pid = fields.next()?.parse::<u32>().ok()?;
    let ppid = fields.next()?.parse::<u32>().ok()?;
    let elapsed = fields.next()?.to_string();
    let command_name = fields.next()?.to_string();
    let args = fields.collect::<Vec<_>>().join(" ");

    if args.is_empty() {
        return None;
    }

    Some(PsProcessRow {
        pid,
        ppid,
        elapsed,
        command_name,
        args,
    })
}

fn is_deckclip_mcp_serve_command(args: &str) -> bool {
    let mut parts = args.split_whitespace();
    let Some(executable) = parts.next() else {
        return false;
    };

    executable.ends_with("deckclip") && parts.next() == Some("mcp") && parts.next() == Some("serve")
}

fn process_display_name(row: &PsProcessRow) -> String {
    display_name_from_args(&row.args).unwrap_or_else(|| row.command_name.clone())
}

fn display_name_from_args(args: &str) -> Option<String> {
    let executable = args.split_whitespace().next()?;

    if let Some(app_suffix_index) = executable.find(".app/") {
        let bundle_path = &executable[..app_suffix_index + ".app".len()];
        if let Some(name) = Path::new(bundle_path)
            .file_name()
            .and_then(|name| name.to_str())
        {
            return Some(name.to_string());
        }
    }

    Path::new(executable)
        .file_name()
        .and_then(|name| name.to_str())
        .map(ToOwned::to_owned)
}

fn parse_ps_elapsed_seconds(elapsed: &str) -> Option<u64> {
    let (days, time) = match elapsed.split_once('-') {
        Some((days, time)) => (days.parse::<u64>().ok()?, time),
        None => (0, elapsed),
    };

    let parts: Vec<u64> = time
        .split(':')
        .map(str::parse::<u64>)
        .collect::<Result<Vec<_>, _>>()
        .ok()?;

    let seconds = match parts.as_slice() {
        [minutes, seconds] => minutes * 60 + seconds,
        [hours, minutes, seconds] => hours * 3600 + minutes * 60 + seconds,
        _ => return None,
    };

    Some(days * 24 * 3600 + seconds)
}

fn terminate_process(pid: u32) -> Result<()> {
    // SAFETY: sending a signal has no conditions.
    let result = unsafe { libc::kill(pid as libc::pid_t, libc::SIGTERM) };
    if result == 0 {
        Ok(())
    } else {
        Err(anyhow!(std::io::Error::last_os_error()))
    }
}

#[derive(Debug, Serialize)]
struct DoctorReport {
    recommended_command: String,
    command_in_path: Option<String>,
    current_executable: Option<String>,
    socket: DoctorPathStatus,
    token: DoctorPathStatus,
    health: DoctorHealth,
    targets: Vec<SetupTarget>,
    processes: Vec<McpServeProcess>,
}

#[derive(Debug, Clone, Serialize)]
struct McpServeProcess {
    pid: u32,
    ppid: u32,
    parent_name: String,
    elapsed: String,
    elapsed_seconds: Option<u64>,
    command: String,
}

impl McpServeProcess {
    fn line(&self) -> Line {
        let mut line = Line::from(format!("  {}", self.pid));
        let started = format!("  {} {}", text::DOCTOR_LABEL_ELAPSED, self.elapsed);
        line.push(format!("  {}{started}", self.parent_name), Style::DIM);
        line
    }
}

#[derive(Debug)]
struct PsProcessRow {
    pid: u32,
    ppid: u32,
    elapsed: String,
    command_name: String,
    args: String,
}

#[derive(Debug, Serialize)]
struct CleanupReport {
    threshold_hours: f64,
    threshold_seconds: u64,
    dry_run: bool,
    scanned_count: usize,
    candidate_count: usize,
    terminated_count: usize,
    processes: Vec<CleanupProcessEntry>,
}

#[derive(Debug, Serialize)]
struct CleanupProcessEntry {
    process: McpServeProcess,
    action: CleanupAction,
}

#[derive(Debug, Serialize)]
#[serde(tag = "kind", content = "message")]
enum CleanupAction {
    SkippedCurrent,
    SkippedTooYoung,
    WouldTerminate,
    Terminated,
    Failed(String),
}

impl CleanupAction {
    fn label(&self) -> String {
        match self {
            CleanupAction::SkippedCurrent => text::CLEANUP_PROCESS_SKIPPED_CURRENT.to_string(),
            CleanupAction::SkippedTooYoung => text::CLEANUP_PROCESS_SKIPPED_TOO_YOUNG.to_string(),
            CleanupAction::WouldTerminate => text::CLEANUP_PROCESS_WOULD_TERMINATE.to_string(),
            CleanupAction::Terminated => text::CLEANUP_PROCESS_TERMINATED.to_string(),
            CleanupAction::Failed(message) => {
                format!("{}: {message}", text::CLEANUP_PROCESS_FAILED)
            }
        }
    }
}

#[derive(Debug, Serialize)]
struct DoctorPathStatus {
    path: String,
    exists: bool,
}

#[derive(Debug, Serialize)]
struct DoctorHealth {
    ok: bool,
    message: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_ps_elapsed_seconds_supports_macos_formats() {
        assert_eq!(parse_ps_elapsed_seconds("03:14"), Some(194));
        assert_eq!(parse_ps_elapsed_seconds("02:03:04"), Some(7384));
        assert_eq!(parse_ps_elapsed_seconds("01-02:03:04"), Some(93784));
        assert_eq!(parse_ps_elapsed_seconds("not-time"), None);
    }

    #[test]
    fn parse_ps_process_row_and_match_mcp_serve() {
        let row = parse_ps_process_row(
            " 1529 43000 18:47:07 deckclip /Users/me/.local/bin/deckclip mcp serve",
        )
        .expect("expected ps row");

        assert_eq!(row.pid, 1529);
        assert_eq!(row.ppid, 43000);
        assert_eq!(row.elapsed, "18:47:07");
        assert_eq!(row.command_name, "deckclip");
        assert!(is_deckclip_mcp_serve_command(&row.args));
        assert!(!is_deckclip_mcp_serve_command(
            "/Users/me/.local/bin/deckclip mcp doctor"
        ));
    }

    #[test]
    fn display_name_from_args_prefers_app_bundle_name() {
        assert_eq!(
            display_name_from_args("/Applications/Codex.app/Contents/Resources/codex app-server"),
            Some("Codex.app".to_string())
        );
        assert_eq!(
            display_name_from_args("/Users/me/.local/bin/deckclip mcp serve"),
            Some("deckclip".to_string())
        );
    }
}
