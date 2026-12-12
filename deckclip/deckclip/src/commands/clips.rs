//! The clipboard history: listing, searching, printing and changing it.

use std::fmt::Write as _;
use std::fs;
use std::io::IsTerminal;

use anyhow::{Context, Result};
use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use deckclip_core::{DeckClient, Message};
use deckclip_protocol::{cmd, event};
use serde_json::{json, Value};

use crate::cli::{
    ClipName, CopyArgs, DeleteArgs, Filters, GetArgs, ListArgs, PasteArgs, PickArgs, Printing,
    SearchArgs, SearchMode, TagArgs, WatchArgs, WriteArgs,
};
use crate::deck::{self, ask, clip_args, clip_ids, Clip};
use crate::output::{self, ago, date_and_time, Ending, Exit};
use crate::term::{width, Line, Session, Style};
use crate::text::{app, clips};
use crate::ui::choose_clip;

// ─── Reading ───

pub async fn list(deck: &DeckClient, args: ListArgs, as_json: bool) -> Result<()> {
    let rules = args.filters.as_rules();
    let data = if rules.is_empty() {
        let limit = args.printing.limit;
        let wanted = json!({ "limit": limit, "before": args.before });
        deck.request(cmd::CLIPBOARD_LIST, wanted).await?
    } else {
        let limit = args.printing.limit;
        find(deck, &rules, SearchMode::Mixed, limit, args.before).await?
    };
    print(deck, data, &args.printing, as_json).await
}

pub async fn search(deck: &DeckClient, args: SearchArgs, as_json: bool) -> Result<()> {
    let query = [args.query.join(" "), args.filters.as_rules()].join(" ");
    let data = find(deck, query.trim(), args.mode, args.printing.limit, None).await?;
    let is_empty = data["count"] == 0;
    print(deck, data, &args.printing, as_json).await?;
    if is_empty {
        // As grep does, so that a script can ask whether there is anything.
        if !as_json && std::io::stderr().is_terminal() {
            output::note(&Line::styled(clips::NOTHING_FOUND.get(), Style::DIM));
        }
        return Err(Ending::quiet(Exit::Failed));
    }
    Ok(())
}

async fn find(
    deck: &DeckClient,
    query: &str,
    mode: SearchMode,
    limit: u32,
    before: Option<i64>,
) -> Result<Value> {
    let mode = format!("{mode:?}").to_lowercase();
    let args = json!({ "query": query, "mode": mode, "limit": limit, "before": before });
    Ok(deck.request(cmd::CLIPBOARD_SEARCH, args).await?)
}

impl Filters {
    /// The filters as the rules people type in the panel.
    fn as_rules(&self) -> String {
        let rule = |name: &str, values: &[String]| {
            let values: Vec<String> = values.iter().map(|value| quoted(value)).collect();
            (!values.is_empty()).then(|| format!("/{name}:{}", values.join("+")))
        };
        let date = self.date.as_deref().map(period).into_iter();
        let rules = [
            rule("type", &self.types),
            rule("app", &self.apps),
            rule("date", &date.collect::<Vec<_>>()),
            rule("lang", &self.languages),
        ];
        rules.into_iter().flatten().collect::<Vec<_>>().join(" ")
    }
}

fn quoted(value: &str) -> String {
    if value.contains(char::is_whitespace) && !value.contains('"') {
        format!("\"{value}\"")
    } else {
        value.to_string()
    }
}

/// `7d` and `2w`, as other commands take them, in the words of the search rules.
fn period(value: &str) -> String {
    let unit = value.chars().last();
    let count = value.trim_end_matches(|c: char| c.is_ascii_alphabetic());
    match (count.parse::<u32>(), unit) {
        (Ok(count), Some('d')) => format!("last {count} days"),
        (Ok(count), Some('w')) => format!("last {count} weeks"),
        _ => value.to_string(),
    }
}

async fn print(deck: &DeckClient, mut data: Value, how: &Printing, as_json: bool) -> Result<()> {
    if as_json {
        output::print_data(&data);
        return Ok(());
    }
    let items = data
        .get_mut("items")
        .map(Value::take)
        .unwrap_or(Value::Null);
    let clips: Vec<Clip> = deck::read(items)?;
    if how.null || how.format.is_some() {
        for clip in clips {
            print_formatted(deck, clip, how.format.as_deref(), how.null).await?;
        }
    } else if std::io::stdout().is_terminal() {
        for line in table(&clips, columns()) {
            output::print(&line);
        }
    } else {
        for clip in &clips {
            output::put(&row_for_scripts(clip));
        }
    }
    Ok(())
}

/// One line per clip with tabs between the fields, for cut, awk and fzf.
fn row_for_scripts(clip: &Clip) -> String {
    let mut row = String::with_capacity(64 + clip.app_name.len() + clip.text.len().min(256));
    let _ = write!(row, "{}\t{}\t", clip.item_id, clip.kind);
    if clip.app_name.as_bytes().contains(&b'\t') {
        for part in clip.app_name.split('\t') {
            if !row.ends_with('\t') {
                row.push(' ');
            }
            row.push_str(part);
        }
    } else {
        row.push_str(&clip.app_name);
    }
    row.push('\t');
    row.push_str(&date_and_time(clip.timestamp));
    row.push('\t');
    clip.write_one_line(&mut row);
    row.push('\n');
    row
}

fn table(clips: &[Clip], columns: usize) -> Vec<Line> {
    let ids: Vec<String> = clips.iter().map(|clip| clip.item_id.to_string()).collect();
    let ages: Vec<String> = clips.iter().map(|clip| ago(clip.timestamp)).collect();
    let widest = |texts: &[String]| texts.iter().map(|text| width(text)).max().unwrap_or(0);
    let (id_width, age_width) = (widest(&ids), widest(&ages));
    let app_width = clips.iter().map(|clip| width(&clip.app_name)).max();
    let app_width = app_width.unwrap_or(0).min(14);
    let mut lines = Vec::with_capacity(clips.len());
    for ((clip, id), age) in clips.iter().zip(&ids).zip(&ages) {
        let mut line = Line::new();
        let mut cell = |text: &str, room: usize, style: Style| {
            let text = Line::styled(text, style).truncated(room);
            let gap = room - text.width() + 2;
            line.append(text);
            line.push(" ".repeat(gap), Style::PLAIN);
        };
        cell(id, id_width, Style::DIM);
        cell(age, age_width, Style::DIM);
        cell(&clip.app_name, app_width, Style::DIM);
        line.push(clip.one_line(), Style::PLAIN);
        lines.push(line.truncated(columns));
    }
    lines
}

fn columns() -> usize {
    crossterm::terminal::size().map_or(80, |(columns, _)| columns.max(20).into())
}

async fn print_formatted(
    deck: &DeckClient,
    mut clip: Clip,
    template: Option<&str>,
    null: bool,
) -> Result<()> {
    let needs_text = template.is_none_or(|template| template.contains("{text}"));
    if needs_text && clip.text_truncated {
        clip = ask(deck, cmd::CLIPBOARD_GET, json!({ "id": clip.item_id })).await?;
    }
    let is_terminal = std::io::stdout().is_terminal();
    match template {
        // At a terminal, control characters in a clip could change what is shown.
        Some(template) if is_terminal => output::print_text(&fill_in(template, &clip)),
        Some(template) => output::put(&(fill_in(template, &clip) + "\n")),
        None if null && !is_terminal => output::put(&(clip.text + "\0")),
        None => output::print_text(&clip.text),
    }
    Ok(())
}

fn fill_in(template: &str, clip: &Clip) -> String {
    // In one pass, so that a clip containing "{id}" stays as it is and unused fields are never allocated.
    let mut result = String::with_capacity(template.len() + 32);
    let mut rest = template;
    while let Some(offset) = rest.find(['{', '\\']) {
        result.push_str(&rest[..offset]);
        rest = &rest[offset..];
        let bytes = rest.as_bytes();
        if bytes[0] == b'\\' {
            if bytes.len() >= 2 && bytes[1] == b'n' {
                result.push('\n');
                rest = &rest[2..];
            } else if bytes.len() >= 2 && bytes[1] == b't' {
                result.push('\t');
                rest = &rest[2..];
            } else {
                result.push('\\');
                rest = &rest[1..];
            }
            continue;
        }
        if let Some(after) = rest.strip_prefix("{id}") {
            let _ = write!(result, "{}", clip.item_id);
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{type}") {
            result.push_str(&clip.kind);
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{app}") {
            result.push_str(&clip.app_name);
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{time}") {
            let _ = write!(result, "{}", clip.timestamp);
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{date}") {
            result.push_str(&date_and_time(clip.timestamp));
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{title}") {
            if let Some(title) = &clip.custom_title {
                result.push_str(title);
            }
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{line}") {
            clip.write_one_line(&mut result);
            rest = after;
        } else if let Some(after) = rest.strip_prefix("{text}") {
            result.push_str(&clip.text);
            rest = after;
        } else {
            result.push('{');
            rest = &rest[1..];
        }
    }
    result.push_str(rest);
    result
}

pub async fn get(deck: &DeckClient, args: GetArgs, as_json: bool) -> Result<()> {
    let mut wanted = clip_args(args.clip);
    wanted["data"] = json!(args.output.is_some() || !std::io::stdout().is_terminal());
    let data = deck.request(cmd::CLIPBOARD_GET, wanted).await?;
    if as_json {
        output::print_data(&data);
        return Ok(());
    }
    let picture = data["data"].as_str().map(|data| BASE64.decode(data));
    let content = match picture {
        Some(data) => data.context("the picture is damaged")?,
        None => data["text"].as_str().unwrap_or_default().into(),
    };
    match args.output {
        Some(path) => {
            fs::write(&path, content).with_context(|| path.display().to_string())?;
        }
        None if data["data"].is_string() => output::put_bytes(&content),
        None => output::print_text(data["text"].as_str().unwrap_or_default()),
    }
    Ok(())
}

pub async fn read(deck: &DeckClient, as_json: bool) -> Result<()> {
    let data = deck.request(cmd::READ, json!({})).await?;
    if as_json {
        output::print_data(&data);
    } else if let Some(text) = data["text"].as_str() {
        output::print_text(text);
    }
    Ok(())
}

/// Prints every clip as it is copied, until deckclip is stopped.
pub async fn watch(deck: &DeckClient, args: WatchArgs, as_json: bool) -> Result<()> {
    let mut clips = deck.open(cmd::CLIPBOARD_WATCH, json!({})).await?;
    loop {
        let data = match clips.next().await? {
            Message::Event { name, data } if name == event::CLIP => data,
            Message::Event { .. } => continue,
            Message::Result(_) => return Ok(()),
        };
        if as_json {
            output::print_json(&data);
            continue;
        }
        let clip: Clip = deck::read(data)?;
        if args.null || args.format.is_some() {
            print_formatted(deck, clip, args.format.as_deref(), args.null).await?;
        } else if std::io::stdout().is_terminal() {
            for line in table(&[clip], columns()) {
                output::print(&line);
            }
        } else {
            output::put(&row_for_scripts(&clip));
        }
    }
}

pub async fn pick(deck: &DeckClient, args: PickArgs, as_json: bool) -> Result<()> {
    if !Session::is_possible() {
        return Err(output::usage(&app::NEEDS_TERMINAL));
    }
    let mut session = Session::start()?;
    let chosen = choose_clip(&mut session, deck, &args.query.join(" ")).await?;
    drop(session);
    let Some(clip) = chosen else {
        return Err(Ending::quiet(Exit::Interrupted));
    };
    if args.copy {
        let copied = json!({ "id": clip.item_id });
        deck.request(cmd::CLIPBOARD_COPY, copied).await?;
        return Ok(());
    }
    let name = ClipName::Id(clip.item_id);
    let args = GetArgs {
        clip: name,
        output: None,
    };
    get(deck, args, as_json).await
}

// ─── Changing ───

pub async fn copy(deck: &DeckClient, args: CopyArgs, as_json: bool) -> Result<()> {
    let mut wanted = clip_args(args.clip);
    wanted["plain"] = json!(args.plain);
    let clip = deck.request(cmd::CLIPBOARD_COPY, wanted).await?;
    output::done(clips::COPIED.get(), &clip, as_json);
    Ok(())
}

pub async fn write(deck: &DeckClient, args: WriteArgs, as_json: bool) -> Result<()> {
    let text = output::text_or_input(args.text)?;
    let wanted = json!({
        "text": text,
        "tag": args.tag,
        "tagId": args.tag_id,
        "title": args.title,
        "copy": args.copy,
        "raw": args.raw,
    });
    let data = deck.request(cmd::WRITE, wanted).await?;
    output::done(clips::SAVED.get(), &data, as_json);
    Ok(())
}

pub async fn tag(deck: &DeckClient, args: TagArgs, as_json: bool) -> Result<()> {
    let ids = clip_ids(deck, &args.clips).await?;
    let wanted = json!({ "ids": ids, "tag": args.tag, "title": args.title });
    let data = deck.request(cmd::CLIPBOARD_UPDATE, wanted).await?;
    let count = data["updated"].as_array().map_or(0, Vec::len);
    output::done(&clips::CHANGED.fill(&[&count]), &data, as_json);
    Ok(())
}

pub async fn tags(deck: &DeckClient, as_json: bool) -> Result<()> {
    let data = deck.request(cmd::TAGS_LIST, json!({})).await?;
    if as_json {
        output::print_data(&data);
        return Ok(());
    }
    for tag in data["tags"].as_array().into_iter().flatten() {
        output::print(&Line::from(tag["name"].as_str().unwrap_or_default()));
    }
    Ok(())
}

pub async fn delete(deck: &DeckClient, args: DeleteArgs, as_json: bool) -> Result<()> {
    let ids = clip_ids(deck, &args.clips).await?;
    if !args.yes && !output::confirm(&clips::DELETE_QUESTION.fill(&[&ids.len()])) {
        return Err(Ending::because(Exit::Denied, clips::NOT_DELETED.get()));
    }
    let data = deck
        .request(cmd::CLIPBOARD_DELETE, json!({ "ids": ids }))
        .await?;
    let count = data["deleted"].as_array().map_or(0, Vec::len);
    output::done(&clips::DELETED.fill(&[&count]), &data, as_json);
    Ok(())
}

pub async fn paste(deck: &DeckClient, args: PasteArgs, as_json: bool) -> Result<()> {
    let wanted = json!({ "index": args.index, "plain": args.plain, "target": args.target });
    let data = deck.request(cmd::PASTE, wanted).await?;
    output::done(clips::PASTED.get(), &data, as_json);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clip() -> Clip {
        Clip {
            item_id: 7,
            kind: "text".into(),
            text: "one\n  two {id}".into(),
            text_truncated: false,
            app_name: "Notes".into(),
            timestamp: 0,
            custom_title: None,
        }
    }

    #[test]
    fn filters_become_the_panels_rules() {
        let filters = Filters {
            types: vec!["url".into(), "code".into()],
            apps: vec!["Google Chrome".into()],
            date: Some("7d".into()),
            languages: vec![],
        };
        assert_eq!(
            filters.as_rules(),
            "/type:url+code /app:\"Google Chrome\" /date:\"last 7 days\""
        );
        assert_eq!(period("2w"), "last 2 weeks");
        assert_eq!(period("2026-12-01"), "2026-12-01");
        assert_eq!(period("today"), "today");
    }

    #[test]
    fn templates_are_filled_in_once() {
        assert_eq!(
            fill_in("{id}\\t{app}: {text}", &clip()),
            "7\tNotes: one\n  two {id}"
        );
        assert_eq!(
            fill_in("{line} {nothing}", &clip()),
            "one two {id} {nothing}"
        );
    }

    #[test]
    fn rows_for_scripts_have_one_line_and_five_fields() {
        let row = row_for_scripts(&clip());
        assert_eq!(row.matches('\n').count(), 1);
        assert_eq!(row.trim_end().split('\t').count(), 5);
    }

    #[test]
    fn the_table_fits_the_terminal() {
        let mut long = clip();
        long.text = "很长的文字 ".repeat(40);
        long.app_name = "An app with a very long name".into();
        for columns in [30, 80] {
            for line in table(&[clip(), long.clone()], columns) {
                assert!(line.width() <= columns);
            }
        }
    }
}
