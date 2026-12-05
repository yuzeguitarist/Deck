---
title: AI assistant
description: Chat with an AI that can search your clipboard history, and choose which account and model it uses.
---

Deck's AI assistant is a chat window that can look through your history, use tools and, with your approval, change things in Deck.

## Add an account

Add accounts in **Settings › AI Assistant › Accounts** with **Add Account**. You can add several, one of each kind. The first account you add is used for chats.

You can also run `deckclip login` in a terminal to set up ChatGPT, an OpenAI or Anthropic API key, or a local server.

### Subscriptions

These accounts use a plan you already pay for.

| Account | How it signs in |
|---|---|
| **Claude** | Through Claude Code. |
| **ChatGPT** | In your browser. Deck does not store your password. |
| **Cursor** | Through the Cursor CLI. |
| **Gemini** | Through the Antigravity CLI, with your Google AI plan. |

Claude, Cursor and Gemini each need their command-line tool installed and signed in on your Mac:

| Tool | Sign-in command |
|---|---|
| Claude Code | `claude auth login --claudeai` |
| Cursor CLI | `cursor-agent login` |
| Antigravity CLI | `agy` |

The install commands, in the same order:

```sh
curl -fsSL https://claude.ai/install.sh | bash
curl -fsSL https://cursor.com/install | bash
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

- If the tool is missing, the account shows "Claude Code is not installed" (or the name of the other tool). Select **Install** to run the install command in Terminal.
- If the tool is not signed in, Terminal opens with its sign-in command. The account shows "Finish signing in in Terminal" and is ready once the sign-in is done. Deck waits up to ten minutes. Select **Cancel** to stop waiting.
- To sign in again later, choose **Sign In in Terminal** from the account's menu.

Deck runs these tools in an empty folder of its own, without API keys from your environment. Each chat keeps a session with the tool between messages. The tool can use only Deck's tools: its own file, command and web tools are turned off.

### API keys

| Account | What you enter |
|---|---|
| **Anthropic API** | An API token. Change the **API Base URL** to use an Anthropic-compatible service. |
| **OpenAI API** | An API token. Change the **API Base URL** to use an OpenAI-compatible service such as DeepSeek, Groq or Together. |
| **OpenRouter** | An API token. |

API keys are stored in the macOS Keychain, not in Deck's settings.

### On this Mac

Choose **Ollama**, **LM Studio** or **Other OpenAI-compatible service**, then check the **API Base URL**. An **API token** is optional and only needed if your server requires one. If the server does not answer, the account shows "Can't connect to" and the address, with a **Retry** button.

### Manage an account

A signed-in account shows its email and plan, a key's last characters, or a server's address. The account's menu has:

- **Reload**: checks the sign-in again and reads the model list from the provider.
- **Edit**: changes an API key or a local server.
- **Sign In in Terminal**: for Claude, Cursor and Gemini.
- **Sign Out** for ChatGPT, **Remove** for the others. Removing an API key or local account deletes its key from the Keychain. Removing Claude, Cursor or Gemini leaves the command-line tool signed in.

> [!IMPORTANT]
> Your messages and any clipboard content you attach or let the AI search are sent to the account's provider. Follow its terms of use. With a local server, requests go to the address you entered.

## Choose the default model

Once an account is added, **Default Model** has two choices:

| Setting | Used for |
|---|---|
| **Chat** | Chats in the AI chat window and on the command line. |
| **Smart Rules** | AI actions in rules. **Same as Chat** uses the chat model. |

The menu lists the models of every account, read from each provider. A model with effort levels shows a second menu beside it: **Auto** or a level. Models of an account that is not signed in or not installed cannot be chosen.

## Plan usage

Claude, ChatGPT and Gemini show a ring at the end of their row: how much of the plan is used, taken from the fullest limit. It turns red when a limit is used up. Select it to see the plan and account, the share used of each limit (**5 hours**, **Weekly**, **Monthly**), when the fullest one resets, and when the usage was read.

## Open the chat

Press **⌥⇧Space**. To change it, open **Settings › AI Assistant** and record a new shortcut under **Shortcuts › AI Chat Window**. In a terminal, `deckclip chat` opens a chat there. A new chat starts blank, and the history sidebar lists earlier conversations. Chat history is stored on your Mac only.

## What the AI can use

- An attached item. Text, links, code and colors are sent as text. An image is sent as the text recognized in it.
- Your clipboard history, searched on demand. The AI can search by keyword, regular expression or meaning, and filter by app, type or tag.
- Memory. With **Cross-window memory** on, the AI can save short facts about you, up to 30 characters each and one per turn. Memories stay until you tidy them with **One-Click Cleanup** in **Settings › AI Assistant**.
- Long session context. With **Encrypt long context** on, the AI can save longer project notes, encrypted on your Mac, and read them back later.
- The web. The AI can search the web and fetch a page.
- Installed script plugins, which it can list, read and run.

You can turn memory and long context off in the AI settings. Nothing is then saved or sent from them.

## What asks for approval

Reading is free. Changes need your approval in the chat before they happen.

| Action | Approval |
|---|---|
| Search history, list or read plugins and rules, search the web, fetch a page | Not needed |
| Save or delete memories and session context | Not needed |
| Run a script plugin | Not needed, except a plugin that uses the network and has not been authorized |
| Write text to your history | Asked |
| Delete a history item | Asked |
| Add, change or delete a script plugin | Asked |
| Add, change or delete a smart rule | Asked |

A plugin or rule is checked before the approval card appears, and the card shows what will be saved.

To let other AI tools use your history, see [MCP](mcp.md). To run AI on items automatically, see [Smart rules and script plugins](smart-rules.md).
