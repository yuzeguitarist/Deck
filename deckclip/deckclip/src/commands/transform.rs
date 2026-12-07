//! Converting text with Deck's transforms and script plugins.

use anyhow::Result;
use deckclip_core::DeckClient;
use deckclip_protocol::cmd;
use serde_json::{json, Value};

use crate::cli::TransformArgs;
use crate::output::{self, Ending, Exit};
use crate::term::{width, Line, Style};
use crate::text::clips;

pub async fn run(deck: &DeckClient, args: TransformArgs, as_json: bool) -> Result<()> {
    let transforms = deck.request(cmd::TRANSFORMS_LIST, json!({})).await?;
    let transforms = named(&transforms["transforms"], "id", "name");
    let plugins = deck
        .request(cmd::SCRIPT_PLUGINS_LIST, json!({ "limit": 100 }))
        .await?;
    let plugins = named(&plugins["plugins"], "plugin_id", "plugin_name");
    let Some(name) = args.name else {
        return list(&transforms, &plugins, as_json);
    };

    let is = |(id, title): &&(String, String)| {
        id.eq_ignore_ascii_case(&name) || title.to_lowercase() == name.to_lowercase()
    };
    if let Some((id, _)) = transforms.iter().find(is) {
        let args = json!({ "operation": id, "input": output::text_or_input(args.text)? });
        let data = deck.request(cmd::TRANSFORM_RUN, args).await?;
        print(&data, as_json);
        return Ok(());
    }
    if let Some((id, _)) = plugins.iter().find(is) {
        let input = output::text_or_input(args.text)?;
        return with_plugin(deck, id, &input, as_json).await;
    }
    Err(Ending::because(
        Exit::Usage,
        clips::NO_SUCH_TRANSFORM.fill(&[&name]),
    ))
}

pub async fn with_plugin(deck: &DeckClient, id: &str, input: &str, as_json: bool) -> Result<()> {
    let args = json!({ "plugin_id": id, "input": input });
    let data = deck
        .request_patiently(cmd::SCRIPT_TRANSFORM_RUN, args)
        .await?;
    if data["ok"] == false {
        let problem = data["error"].as_str().unwrap_or_default();
        return Err(Ending::because(Exit::Failed, problem));
    }
    print(&data, as_json);
    Ok(())
}

fn print(data: &Value, as_json: bool) {
    if as_json {
        output::print_data(data);
    } else {
        output::print_text(data["output"].as_str().unwrap_or_default());
    }
}

fn named(list: &Value, id: &str, name: &str) -> Vec<(String, String)> {
    let text = |item: &Value, key: &str| item[key].as_str().unwrap_or_default().to_string();
    let items = list.as_array().into_iter().flatten();
    items
        .map(|item| (text(item, id), text(item, name)))
        .collect()
}

fn list(
    transforms: &[(String, String)],
    plugins: &[(String, String)],
    as_json: bool,
) -> Result<()> {
    if as_json {
        let objects = |list: &[(String, String)]| -> Vec<Value> {
            let objects = list.iter();
            objects
                .map(|(id, name)| json!({ "id": id, "name": name }))
                .collect()
        };
        let all = json!({ "transforms": objects(transforms), "plugins": objects(plugins) });
        output::print_data(&all);
        return Ok(());
    }
    let ids = transforms.iter().chain(plugins).map(|(id, _)| width(id));
    let room = ids.max().unwrap_or(0);
    for (heading, entries) in [(&clips::TRANSFORMS, transforms), (&clips::PLUGINS, plugins)] {
        if entries.is_empty() {
            continue;
        }
        output::print(&Line::styled(heading.get(), Style::BOLD));
        for (id, name) in entries {
            let mut line = Line::from(format!("  {id}"));
            line.push(" ".repeat(room - width(id) + 2) + name, Style::DIM);
            output::print(&line);
        }
    }
    Ok(())
}
