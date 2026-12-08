//! The AI chats Deck keeps: those from the app and those from the terminal.

use std::io::IsTerminal;

use anyhow::Result;
use deckclip_core::DeckClient;
use deckclip_protocol::cmd;
use serde_json::{json, Value};

use super::ask::{print_answer, short};
use crate::cli::ChatsAction;
use crate::deck::{read, Chat, ChatSummary, Message};
use crate::markdown;
use crate::output::{self, ago, date_and_time, Ending, Exit};
use crate::term::{width, Line, Style, Theme};
use crate::text::chat;
use crate::ui::{tool_line, user_message};

pub async fn run(deck: &DeckClient, action: Option<ChatsAction>, as_json: bool) -> Result<()> {
    let action = action.unwrap_or(ChatsAction::List {
        query: None,
        limit: 20,
    });
    let get = |chat: &str, wait: bool| json!({ "chat": chat, "wait": wait });
    match action {
        ChatsAction::List { query, limit } => list(deck, query, limit, as_json).await,
        ChatsAction::Show { chat } => {
            let data = deck.request(cmd::CHAT_GET, get(&chat, false)).await?;
            show(data, as_json)
        }
        ChatsAction::Wait { chat } => {
            let data = deck
                .request_patiently(cmd::CHAT_GET, get(&chat, true))
                .await?;
            if as_json {
                let answer = json!({ "chat": data["id"], "text": data["text"] });
                output::print_data(&answer);
            } else {
                print_answer(data["text"].as_str().unwrap_or_default());
            }
            Ok(())
        }
        ChatsAction::Stop { chat } => {
            let data = deck
                .request(cmd::CHAT_STOP, json!({ "chat": chat }))
                .await?;
            let text = if data["stopped"] == true {
                &chat::STOPPED
            } else {
                &chat::WAS_NOT_ANSWERING
            };
            output::done(text.get(), &data, as_json);
            Ok(())
        }
        ChatsAction::Rename { chat, title } => {
            let args = json!({ "chat": chat, "title": title });
            let data = deck.request(cmd::CHAT_RENAME, args).await?;
            output::done(chat::RENAMED.get(), &data, as_json);
            Ok(())
        }
        ChatsAction::Delete { chats, yes } => delete(deck, &chats, yes, as_json).await,
    }
}

async fn list(deck: &DeckClient, query: Option<String>, limit: u32, as_json: bool) -> Result<()> {
    let mut chats: Vec<Value> = Vec::new();
    let mut cursor = Value::Null;
    while chats.len() < limit as usize {
        let left = (limit as usize - chats.len()).min(100);
        let args = json!({ "query": query, "limit": left, "cursor": cursor });
        let mut page = deck.request(cmd::CHAT_LIST, args).await?;
        if let Value::Array(found) = page["chats"].take() {
            chats.extend(found);
        }
        cursor = page["next"].take();
        if cursor.is_null() {
            break;
        }
    }
    if as_json {
        output::print_data(&json!({ "chats": chats }));
        return Ok(());
    }
    let chats: Vec<ChatSummary> = read(Value::Array(chats))?;
    if !std::io::stdout().is_terminal() {
        for chat in &chats {
            let time = date_and_time(chat.updated);
            let row = [&chat.id.to_lowercase(), &time, &chat.model, &chat.title];
            output::put(&(row.map(|it| it.replace(['\t', '\n'], " ")).join("\t") + "\n"));
        }
        return Ok(());
    }
    let columns = columns();
    let ages: Vec<String> = chats.iter().map(|chat| ago(chat.updated)).collect();
    let room = ages.iter().map(|age| width(age)).max().unwrap_or(0);
    for (chat, age) in chats.iter().zip(&ages) {
        let mut line = Line::styled(format!("{}  ", short(&chat.id)), Style::DIM);
        line.push(
            format!("{age}{}  ", " ".repeat(room - width(age))),
            Style::DIM,
        );
        line.push(chat.title.as_str(), Style::PLAIN);
        if chat.answering {
            line.push(format!("  {}", chat::ANSWERING), Style::DIM);
        }
        output::print(&line.truncated(columns));
    }
    Ok(())
}

fn columns() -> usize {
    crossterm::terminal::size().map_or(80, |(columns, _)| columns.max(20).into())
}

fn show(data: Value, as_json: bool) -> Result<()> {
    if as_json {
        output::print_data(&data);
        return Ok(());
    }
    let chat: Chat = read(data)?;
    if !std::io::stdout().is_terminal() {
        output::print_text(&as_markdown(&chat));
        return Ok(());
    }
    output::print(&Line::styled(chat.title.as_str(), Style::BOLD));
    for line in transcript(&chat.messages, columns(), Theme::default()) {
        output::print(&line);
    }
    Ok(())
}

async fn delete(deck: &DeckClient, chats: &[String], yes: bool, as_json: bool) -> Result<()> {
    if !yes && !output::confirm(&chat::DELETE_QUESTION.fill(&[&chats.len()])) {
        return Err(Ending::because(Exit::Denied, chat::NOT_DELETED.get()));
    }
    for name in chats {
        deck.request(cmd::CHAT_DELETE, json!({ "chat": name }))
            .await?;
    }
    let text = chat::DELETED.fill(&[&chats.len()]);
    output::done(&text, &json!({ "deleted": chats.len() }), as_json);
    Ok(())
}

/// A chat as it looked while it was held.
pub fn transcript(messages: &[Message], width: usize, theme: Theme) -> Vec<Line> {
    let mut lines = Vec::new();
    let mut after_tool = false;
    for message in messages {
        let is_tool = matches!(message, Message::Tool(_));
        let block = match message {
            Message::User {
                text, attachments, ..
            } => user_message(text, attachments, width, theme),
            Message::Assistant { text, interrupted } => {
                let mut block = markdown::render(text, width.min(100), theme);
                if *interrupted {
                    block.push(Line::styled(format!("■ {}", chat::STOPPED), Style::DIM));
                }
                block
            }
            Message::Tool(call) => vec![tool_line(call, width)],
            Message::Summary { count } => {
                vec![Line::styled(chat::SUMMARIZED.fill(&[count]), Style::DIM)]
            }
        };
        if block.is_empty() {
            continue;
        }
        if !(is_tool && after_tool) {
            lines.push(Line::new());
        }
        after_tool = is_tool;
        lines.extend(block);
    }
    lines
}

/// A chat as a Markdown file.
pub fn as_markdown(chat: &Chat) -> String {
    let mut text = format!("# {}\n", chat.title);
    for message in &chat.messages {
        match message {
            Message::User {
                text: asked,
                attachments,
                ..
            } => {
                text.push_str(&format!("\n## {}\n\n{}\n", chat::YOU, asked.trim()));
                for attachment in attachments {
                    text.push_str(&format!("\n- {}\n", attachment.display_text));
                }
            }
            Message::Assistant { text: answer, .. } => {
                text.push_str(&format!("\n## Deck\n\n{}\n", answer.trim()));
            }
            Message::Tool(_) | Message::Summary { .. } => {}
        }
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn messages() -> Vec<Message> {
        let tool = |call: &str| json!({ "role": "tool", "call": call, "tool": "x", "title": "Search", "state": "done" });
        read(json!([
            { "role": "user", "text": "find it" },
            tool("1"),
            tool("2"),
            { "role": "assistant", "text": "**Here**" }
        ]))
        .unwrap()
    }

    #[test]
    fn a_transcript_looks_like_the_chat_did() {
        let lines = transcript(&messages(), 40, Theme::default());
        let texts: Vec<String> = lines.iter().map(Line::text).collect();
        let expected = ["", "› find it", "", "✓ Search", "✓ Search", "", "Here"];
        assert_eq!(texts, expected);
    }
}
