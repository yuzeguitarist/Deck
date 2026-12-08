---
title: The deckclip command line
description: Chat with AI, search and change your clipboard history, and write scripts in the terminal.
---

Use `deckclip` to access your clipboard history, chat with AI and use Deck in scripts. `deckclip` and Deck share accounts, models, permissions and chats.

## Install and enable

`deckclip` is installed with Deck. When you first open Deck, it is linked to `/usr/local/bin`, or to `~/.local/bin` if that location isn't writable.

1. In Deck, open **Settings › Deck CLI**.
2. Turn on **Enable Deck CLI**.
3. Open a new terminal window, then run `deckclip`.

Deck must be open while you use `deckclip`.

## Get started

| Command | Description |
|---|---|
| `deckclip` | Start a chat. |
| `deckclip -p "Find my flight number"` | Ask a question and print the response. |
| `git diff \| deckclip -p "Write a commit message" --copy` | Send the output of a command to the AI and copy the response. |
| `deckclip search app:Safari invoice` | Search clipboard history. |
| `deckclip pick` | Choose an item and print it. |

To see all commands, run `deckclip -h`. To get help with a command, run `deckclip help <command>`. To check the connection to Deck, run `deckclip health`.

## Chat

| Command | Description |
|---|---|
| `deckclip` | Start a new chat. You can enter the first message after the command: `deckclip "Explain this error"`. |
| `deckclip -c` | Resume the most recent chat. |
| `deckclip -r` | Choose a chat to resume from a list. To resume a specific chat, use `deckclip -r <id>`. |

A new chat shows suggestions and recent chats. Press **↓** to select one. While the AI responds, you can enter the next message. It is sent when the response is complete.

### Write messages

| Key | Description |
|---|---|
| `/` | Show commands. Press **⌃P** to show all actions. |
| `@` | Mention a clipboard item. |
| `!` | Run a command and attach its output. |
| **⇧Return**, **⌥Return** or **⌃J** | Start a new line. You can also type `\`, then press **Return**. |
| **↑** and **↓** | Browse previous messages. Press **⌃R** to search them. |
| **⌃V** | Paste an image. You can also drag files and folders to the window. |
| **⌃G** | Write in the editor set by `VISUAL` or `EDITOR`. |
| **⌃S** | Set the message aside or restore it. |
| **⇧Tab** | Switch permissions. |
| **Esc** | Stop the response. |
| **?** | Show keyboard shortcuts. |
| **⌃D**, or **⌃C** twice | Quit. |

### Browse a chat

| Key | Description |
|---|---|
| **Page Up** and **Page Down** | Scroll. Press **⌥↑** or **⌥↓** to go to the previous or next question. |
| **Tab** | Browse with the arrow keys. Press **Return** to expand a tool or edit a message, **C** to copy and **Esc** to go back. |
| **⌃F** | Find in the chat. |
| **⌃O** | Show or hide all details. |
| **Esc** twice | Edit and resend a message. |

You can also scroll with the mouse, click a tool to show its details, and drag to copy text. To use the terminal's own selection, hold **⌥** or **⇧** while dragging.

When the AI asks for approval, press **1** to allow the action, **2** to always allow it in the chat, **3** to deny it and give feedback, or **Esc** to deny it.

### Commands

| Command | Description |
|---|---|
| `/new` | Start a new chat. |
| `/resume` | Resume a previous chat. |
| `/model [name]` | Change the model and effort. |
| `/permissions` | Change permissions. See [What asks for approval](ai-assistant.md#what-asks-for-approval). |
| `/compact [focus]` | Summarize the chat to free up context. |
| `/copy` | Copy the last response. |
| `/retry` | Regenerate the last response. |
| `/edit` | Edit and resend a message. |
| `/find` | Find in the chat. |
| `/details` | Show or hide all details. |
| `/attach [path]` | Attach a file or folder. |
| `/paste` | Attach clipboard content. |
| `/editor` | Write in an editor. |
| `/export [file]` | Export the chat as Markdown. |
| `/rename [title]` | Rename the chat. |
| `/usage` | Show subscription usage. |
| `/login` | Manage AI accounts. |
| `/sound` | Turn the completion sound on or off. |
| `/help` | Show keyboard shortcuts. |
| `/quit` | Quit. |

## Ask a single question

Use `-p` to print the response and exit. Piped input is added to the question.

```sh
cat error.log | deckclip -p "Explain this error"
deckclip -c -p "Suggest a fix"
```

These options work with `-p`. Except for the last four rows, they also work with chats.

| Option | Description |
|---|---|
| `-m <model>` | Model to use: ID or part of its name. The default model doesn't change. |
| `-e <effort>` | Effort level, such as `low`, `high` or `auto`. |
| `--permissions <mode>` | Permissions: `ask`, `auto` or `full`. `-y` is the same as `full`. |
| `--tools <names>` | Tools the AI can use, separated by commas. For no tools, enter `--tools ""`. |
| `--system <text>` | Additional instructions for the AI. |
| `--clip <item>` | Attach a clipboard item. `@1` is the newest. |
| `-f <path>` | Attach a text, PDF, Word or image file, or a [folder](ai-assistant.md#folders). |
| `--copy`, `--save` | Copy the response, or save it to clipboard history. |
| `-o json` | Print the response, chat and denied actions as JSON. |
| `-o stream-json` | Print one JSON event per line. The last event is `result`. |
| `-q` | Print only the response. By default, progress is shown on standard error. |

If an action needs approval, `deckclip` asks in the terminal. Where it can't ask, such as in a cron job, the action isn't performed.

### Respond in the background

```sh
deckclip -b --notify "Summarize what I copied this week"
deckclip chats wait
```

Use `-b` to generate the response in the background. Use `--notify` to get a notification when it is complete.

| Command | Description |
|---|---|
| `deckclip chats` | List chats. To search them, use `deckclip chats list <terms>`. |
| `deckclip chats wait [chat]` | Wait for the response and print it. |
| `deckclip chats show [chat]` | Print a chat. |
| `deckclip chats stop [chat]` | Stop the response in progress. |
| `deckclip chats rename <chat> <title>` | Rename a chat. |
| `deckclip chats delete <chat>…` | Delete chats. Use `-y` to skip the confirmation. |

Specify a chat by its ID or first characters. If you omit it, the most recent chat is used.

## Clipboard history

| Command | Description |
|---|---|
| `deckclip list` | List recent items. |
| `deckclip search <terms>` | Search clipboard history. |
| `deckclip get [item]` | Print the full content. Use `-o <file>` to save it to a file. |
| `deckclip pick [terms]` | Choose an item and print it. Use `-c` to copy it instead. |
| `deckclip copy [item]` | Copy an item to the clipboard. Use `--plain` to remove formatting. |
| `deckclip read` | Print the newest item. |
| `deckclip write [text]` | Save text to clipboard history. If you omit the text, it is read from standard input. |
| `deckclip watch` | Print new items as they're copied. |
| `deckclip tag <item>…` | Set a tag with `-t <tag>` or a title with `--title <title>`. Use `-t ""` to remove the tag. |
| `deckclip tags` | List tags. |
| `deckclip delete <item>…` | Delete items. Use `-y` to skip the confirmation. |
| `deckclip paste <1-9>` | Paste an item from the panel into the active app. |
| `deckclip panel toggle` | Show or hide the panel. |

Specify an item by its ID, or use `@1` for the newest item and `@2` for the one before it. `list` and `search` show the IDs.

```sh
deckclip write --tag work --title "Meeting" < notes.txt
deckclip tag @1 @2 -t work
deckclip get 1042 -o screenshot.png
deckclip paste 2 --plain --target com.apple.TextEdit
```

- Use `write -c` to also copy the text, and `write --raw` to skip smart rules. You can't save text while recording is paused.
- Use `paste --target` to specify the app to paste into by its bundle ID.

### Search and filter

`search` supports the panel's [search rules](../reference/search-syntax.md), such as `app:Safari` and `type:url`. If you begin with an exclusion, add a slash: `/-app:Terminal`.

```sh
deckclip search "app:Safari+Chrome date:last week invoice"
deckclip search -m semantic "flight to Tokyo"
```

Use `-m` to choose a search mode: `mixed` (default), `exact`, `fuzzy`, `regex` or `semantic`. If there are no results, the exit code is 1.

These options work with `list` and `search`:

| Option | Description |
|---|---|
| `--type <type>` | Filter by type: `text`, `url`, `code`, `image`, `file`, `color` or `lan` (received from another Mac). |
| `--app <name>` | Filter by source app. |
| `--date <date>` | Filter by date: `today`, `yesterday`, `7d`, `2w` or a date such as `2026-12-01`. |
| `--lang <language>` | Filter by programming language. |
| `-n <number>` | Maximum number of results. The default is 20. |
| `--before <id>` | List items older than this one. Works only with `list`. |

### Use in scripts

In a pipe, `list` and `search` print one line per item, with the ID, type, app, time and text separated by tabs.

```sh
deckclip list --type url -n 50 | cut -f5
deckclip list --format '{app}: {line}'
deckclip list --type file -0 | xargs -0 ls -l
deckclip watch --format '{time} {line}' >> copied.log
```

Use `--format` to set the output format: `{id}`, `{type}`, `{app}`, `{time}`, `{date}`, `{title}`, `{text}` and `{line}` (text on a single line). Use `-0` to print the full content separated by NUL characters.

### Convert text

```sh
deckclip transform
pbpaste | deckclip transform json_format
deckclip transform base64_decode "aGVsbG8="
```

If you omit the name, `transform` lists the built-in transforms and your [script plugins](smart-rules.md). Transforms run on your Mac, without AI.

## Accounts and models

| Command | Description |
|---|---|
| `deckclip login` | Manage AI accounts. Use `--status` to show their status. |
| `deckclip login <account>` | Connect `claude`, `chatgpt`, `cursor`, `gemini`, `anthropic`, `openai`, `openrouter`, `compatible` or `local`. |
| `deckclip logout <account>` | Remove an account. |
| `deckclip model [name]` | Change the default model and effort. Use `-l` to list available models. |
| `deckclip usage` | Show subscription usage. |

In a script, provide the API key through standard input:

```sh
deckclip login openai --key-stdin < key.txt
deckclip login local --client ollama --base-url http://127.0.0.1:11434
deckclip model sonnet -e high
```

## JSON, exit codes and variables

All commands support `--json`. Results are written to standard output and errors to standard error:

```json
{"ok":true,"data":{"text":"hello"}}
{"ok":false,"error":"Can’t find this clipboard item.","code":"NOT_FOUND"}
```

| Exit code | Description |
|---|---|
| 0 | Success. |
| 1 | Failure or no results. |
| 2 | Invalid command or option. |
| 3 | Can't connect to Deck. |
| 4 | No AI account is connected. |
| 5 | Not approved or not authenticated. |
| 130 | Interrupted. |

| Variable | Description |
|---|---|
| `DECKCLIP_LANG` | Display language, such as `en` or `zh`. The default is Deck's language. |
| `DECKCLIP_MODEL` | Model to use, same as `-m`. |
| `DECKCLIP_DISABLE_COMPLETION_SOUND` | Set to `1` to turn off the completion sound. |
| `NO_COLOR` | Turn off colors. |

To enable shell completion, use `deckclip completion` with `bash`, `zsh`, `fish`, `elvish` or `powershell`. For zsh, save the script to a folder in your `fpath`:

```sh
deckclip completion zsh > ~/.zfunc/_deckclip
```

To connect Deck to other AI apps, see [MCP](mcp.md).

## Security

`deckclip` communicates with Deck over a local socket that only your user account can access. Deck and `deckclip` verify each other and sign every message. The signing key is generated each time Deck opens and is never transmitted.

When security mode is on, reading clipboard history from the command line requires authentication. See [Privacy and security](../guides/privacy.md). API keys are stored in the keychain, and `deckclip` can't read them.
