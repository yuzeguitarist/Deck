//! Tool calls as they stand in the conversation. Those that only look things up share a line; what one
//! found or changed hangs below it.

use crate::deck::{PreviewLine, ToolCall};
use crate::term::{Color, Line, Style};
use crate::text::chat;
use crate::ui::preview_lines;

/// How much of what a call found or changed is shown before the person asks for more.
const SHOWN: usize = 3;
/// What hangs below a call begins with the elbow, or the room it takes.
const ELBOW: &str = "  └ ";
const BELOW: &str = "    ";
const FAINT: Style = Style::color(Color::Tone(35));

pub fn is_running(calls: &[ToolCall]) -> bool {
    calls.iter().any(|call| call.state == "running")
}

/// Whether a call goes into the line of those before it.
pub fn joins(call: &ToolCall, before: &[ToolCall]) -> bool {
    call.reads && before.iter().all(|it| it.reads)
}

/// Whether there is more to see than is shown.
pub fn can_open(calls: &[ToolCall]) -> bool {
    match calls {
        [call] => results(call).len() > SHOWN || is_script(call) && !call.result.is_empty(),
        _ => calls.iter().any(|call| !call.result.is_empty()),
    }
}

/// What copying them gives.
pub fn text(calls: &[ToolCall]) -> String {
    let texts = calls.iter().map(|call| {
        let lines: Vec<&str> = call.result.iter().map(|line| line.text.as_str()).collect();
        if lines.is_empty() {
            call.detail.clone().unwrap_or_default()
        } else {
            lines.join("\n")
        }
    });
    texts.collect::<Vec<_>>().join("\n\n")
}

pub fn lines(calls: &[ToolCall], is_open: bool, width: usize) -> Vec<Line> {
    if let [call] = calls {
        let mut lines = vec![head(call, true, width)];
        if is_open {
            lines.extend(hanging(preview_lines(&call.result, width - BELOW.len())));
        } else {
            lines.extend(glance(call, width));
        }
        return lines;
    }
    let mut line = mark(calls);
    line.append(titles(calls));
    if can_open(calls) {
        line.push(if is_open { "  ⌄" } else { "  ›" }, FAINT);
    }
    let mut lines = vec![line.truncated(width)];
    if is_open {
        for call in calls {
            lines.push(head(call, false, width - 2).after(2));
            let result = preview_lines(&call.result, width - BELOW.len() - 2);
            lines.extend(hanging(result).into_iter().map(|line| line.after(2)));
        }
    } else if let Some(call) = calls.iter().rev().find(|call| call.state == "running") {
        // What is being looked for now.
        let detail = Line::styled(call.detail.clone().unwrap_or_default(), Style::DIM);
        if !detail.is_empty() {
            lines.extend(hanging(vec![detail.truncated(width - BELOW.len())]));
        }
    } else if let Some(call) = calls.iter().rev().find(|call| call.state == "failed") {
        lines.extend(glance(call, width));
    }
    lines
}

/// The spinner is added at draw time, because it is animated.
fn mark(calls: &[ToolCall]) -> Line {
    let is = |state: &str| calls.iter().any(|call| call.state == state);
    let (mark, style) = if is("failed") && calls.iter().all(|call| call.state == "failed") {
        ("✗ ", Style::color(Color::Red))
    } else if is("denied") {
        ("⊘ ", Style::color(Color::Yellow))
    } else if is("stopped") {
        ("⊘ ", Style::DIM)
    } else {
        ("✓ ", Style::color(Color::Green))
    };
    Line::styled(mark, style)
}

/// What a call does, with what, and how it went.
fn head(call: &ToolCall, is_alone: bool, width: usize) -> Line {
    let mut line = mark(std::slice::from_ref(call));
    let style = if is_alone { Style::BOLD } else { Style::PLAIN };
    line.push(call.title.as_str(), style);
    let mut end = Line::new();
    if let Some(outcome) = call.outcome.as_ref().filter(|_| call.state != "failed") {
        end.push(format!("  {outcome}"), Style::color(Color::Tone(75)));
    }
    if let Some(detail) = &call.detail {
        line.push(format!("  {detail}"), Style::DIM);
    }
    let room = width.saturating_sub(end.width()).max(width / 2);
    let mut line = line.truncated(room);
    line.append(end);
    line.truncated(width)
}

/// Which tools, and how often each.
fn titles(calls: &[ToolCall]) -> Line {
    let mut counts: Vec<(&str, usize)> = Vec::new();
    for call in calls {
        match counts.iter_mut().find(|(title, _)| *title == call.title) {
            Some((_, count)) => *count += 1,
            None => counts.push((&call.title, 1)),
        }
    }
    let mut line = Line::new();
    for (index, (title, count)) in counts.into_iter().enumerate() {
        if index > 0 {
            line.push(" · ", FAINT);
        }
        line.push(title, Style::BOLD);
        if count > 1 {
            line.push(format!(" ×{count}"), Style::color(Color::TEAL));
        }
    }
    line
}

/// The first of what a call found or changed, or what went wrong.
fn glance(call: &ToolCall, width: usize) -> Vec<Line> {
    let room = width - BELOW.len();
    if call.state == "failed" {
        let error = call.outcome.clone().unwrap_or_default();
        let lines = Line::styled(error, Style::color(Color::Red)).wrapped(room, &Line::new());
        return hanging(lines.into_iter().take(SHOWN).collect());
    }
    if !matches!(call.state.as_str(), "done" | "stopped") {
        return Vec::new();
    }
    let all = results(call);
    let shown = preview_lines_in_one(&all[..all.len().min(SHOWN)], room);
    let mut lines = hanging(shown);
    if all.len() > SHOWN {
        let mut more = Line::styled(format!("{BELOW}+{}", all.len() - SHOWN), Style::DIM);
        more.push(format!("  {}", chat::TO_OPEN), FAINT);
        lines.push(more);
    }
    lines
}

/// What matters of the result at a glance. Of a script that is what came of it, not how.
fn results(call: &ToolCall) -> &[PreviewLine] {
    if !is_script(call) {
        return &call.result;
    }
    let last = call.result.iter().rposition(|line| line.kind == "label");
    last.map_or(&[], |index| &call.result[index + 1..])
}

fn is_script(call: &ToolCall) -> bool {
    call.tool == "run_script"
}

fn preview_lines_in_one(lines: &[PreviewLine], width: usize) -> Vec<Line> {
    let row = |line: &PreviewLine| {
        let mut rows = preview_lines(std::slice::from_ref(line), usize::MAX / 2);
        let row = if rows.is_empty() {
            Line::new()
        } else {
            rows.swap_remove(0)
        };
        row.styled_by(|style| {
            if style.color.is_none() {
                style.with(Style::DIM)
            } else {
                style
            }
        })
        .truncated(width)
    };
    lines.iter().map(row).collect()
}

/// Lines that belong to the one above them.
pub fn hanging(lines: Vec<Line>) -> Vec<Line> {
    let below = |(index, line): (usize, Line)| {
        let (follows, margin) = (line.follows, line.margin);
        let mut row = Line::styled(if index == 0 { ELBOW } else { BELOW }, FAINT);
        row.append(line);
        row.following(follows).behind_margin(margin + BELOW.len())
    };
    lines.into_iter().enumerate().map(below).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(title: &str, state: &str, found: usize) -> ToolCall {
        ToolCall {
            call: title.into(),
            tool: "search_clipboard".into(),
            title: title.into(),
            detail: Some("invoice".into()),
            state: state.into(),
            outcome: (state != "running").then(|| format!("{found} clips")),
            result: (0..found)
                .map(|index| PreviewLine {
                    kind: "text".into(),
                    text: format!("Clip {index}"),
                })
                .collect(),
            reads: true,
        }
    }

    fn texts(lines: &[Line]) -> Vec<String> {
        lines.iter().map(Line::text).collect()
    }

    #[test]
    fn one_call_shows_the_first_it_found() {
        let calls = [call("Search", "done", 5)];
        let shown = texts(&lines(&calls, false, 60));
        assert_eq!(shown[0], "✓ Search  invoice  5 clips");
        assert_eq!(shown[1..4], ["  └ Clip 0", "    Clip 1", "    Clip 2"]);
        assert!(shown[4].starts_with("    +2"));
        assert!(can_open(&calls));
        assert_eq!(lines(&calls, true, 60).len(), 6);
        assert!(!can_open(&[call("Search", "done", 2)]));
        assert_eq!(text(&[call("Search", "done", 1)]), "Clip 0");
    }

    #[test]
    fn several_that_look_things_up_share_a_line() {
        let mut calls = vec![
            call("Search", "done", 2),
            call("Read", "done", 1),
            call("Search", "running", 0),
        ];
        assert!(joins(&calls[2], &calls[..2]));
        let shown = texts(&lines(&calls, false, 60));
        assert_eq!(shown, ["✓ Search ×2 · Read  ›", "  └ invoice"]);
        calls[2].state = "done".into();
        assert_eq!(lines(&calls, false, 60).len(), 1);
        assert_eq!(lines(&calls, true, 60).len(), 1 + 3 + 3);
        let change = ToolCall {
            reads: false,
            ..call("Delete", "done", 0)
        };
        assert!(!joins(&change, &calls) && !joins(&calls[0], &[change]));
    }

    #[test]
    fn what_went_wrong_hangs_below() {
        let mut failed = call("Search", "failed", 0);
        failed.outcome = Some("No network".into());
        assert_eq!(
            texts(&lines(&[failed], false, 40)),
            ["✗ Search  invoice", "  └ No network"]
        );
    }

    #[test]
    fn a_script_shows_what_came_of_it() {
        let line = |kind: &str, text: &str| PreviewLine {
            kind: kind.into(),
            text: text.into(),
        };
        let script = ToolCall {
            tool: "run_script".into(),
            result: vec![
                line("text", "return 1"),
                line("label", "Steps"),
                line("text", "Search"),
                line("label", "Result"),
                line("text", "240 invoices"),
            ],
            reads: false,
            ..call("Run script", "done", 0)
        };
        let shown = texts(&lines(std::slice::from_ref(&script), false, 60));
        assert_eq!(shown.last().unwrap(), "  └ 240 invoices");
        assert!(can_open(&[script]));
    }
}
