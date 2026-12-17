---
title: AI assistant
description: Chat with an AI that can search your clipboard history, and choose its account and model.
---

Chat with AI in a window of its own. The AI can search your clipboard history, use tools and, with your permission, make changes in Deck.

## Add an account

> [!WARNING]
> When you use AI, your messages, attachments and the clipboard items the AI reads are sent to the provider's servers. They may contain personal information. Before you add an account, [check the provider's data policy](#check-the-providers-data-policy).

Open **Settings › AI Assistant**, then select **Add Account** under **Accounts**. You can add one account of each kind. Deck uses the first account you add for chats.

You can also run `deckclip login` in a terminal. Deck and the [command line](cli.md) share accounts, models and chats.

### Check the provider's data policy

Deck can't control what a provider does with the content it receives. Before you add an account, read the provider's privacy and data retention policies carefully, and check the following:

- **Data retention**: What the provider keeps, for how long, and who can access it.
- **Data use**: Whether the provider uses your content for anything other than the response, or shares it with third parties.
- **Model training**: Whether the provider trains models on your content. If there is a setting for this, make sure that it is off. Otherwise, your clipboard items and personal information may be used for training.

If a provider doesn't clearly explain how it handles your data, don't add it. Third-party services that forward requests also receive your content, so check them as well.

A provider's subscription and its API may have different policies, so check the one you use. Policies can also change, so review them from time to time.

If you don't want content to leave your Mac, use a model that runs [on this Mac](#on-this-mac).

### Subscriptions

Use an AI subscription you already have.

| Account | How to sign in |
|---|---|
| **Claude** | With Claude Code. |
| **ChatGPT** | In your browser. Deck doesn't store your password. |
| **Cursor** | With Cursor CLI. |
| **Gemini** | With Antigravity CLI and a Google AI subscription. |

Claude, Cursor and Gemini require a command-line tool that is installed and signed in:

| Tool | Sign-in command |
|---|---|
| Claude Code | `claude auth login --claudeai` |
| Cursor CLI | `cursor-agent login` |
| Antigravity CLI | `agy` |

To install them, in the same order:

```sh
curl -fsSL https://claude.ai/install.sh | bash
curl -fsSL https://cursor.com/install | bash
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

- If an account shows "Claude Code is not installed" or the name of another tool, select **Install**. Deck runs the install command in Terminal.
- If an account shows "Finish signing in from Terminal", sign in from the Terminal window that opens. Deck waits up to ten minutes. To stop waiting, select **Cancel**.
- To sign in again, choose **Sign In in Terminal** from the account's menu.

Deck runs these tools in an empty folder, without the API keys in your environment. They can use only what Deck provides, not their own file, command and web features.

### API keys

| Account | What to enter |
|---|---|
| **Anthropic API** | An API key. To use an Anthropic-compatible service, change the **API Address**. |
| **OpenAI API** | An API key. To connect through a proxy, change the **API Address**. |
| **OpenRouter** | An API key. |
| **OpenAI-Compatible API** | The **API Address** and an API key of the service. For services such as DeepSeek, Groq or Together, beside the OpenAI API. |

API keys are stored in the keychain.

### On this Mac

Choose **Ollama**, **LM Studio** or **Other OpenAI-compatible service**, then check the **API Address**. Requests go to the address you enter. Enter an API key only if the server requires one. If the account shows "Can't Connect", make sure that the server is running, then select **Retry**.

### Manage an account

Open the account's menu, then choose:

- **Reload**: Check the sign-in and update the list of models.
- **Edit**: Change the API key or local server.
- **Sign In in Terminal**: Sign in to Claude, Cursor or Gemini again.
- **Sign Out** or **Remove**: Remove the account from Deck. API keys are deleted from the keychain. The command-line tools for Claude, Cursor and Gemini stay signed in.

## Choose the default model

After you add an account, you can change these settings under **Default Model**:

| Setting | Used for |
|---|---|
| **Chat** | Chats in the chat window and on the command line. |
| **Smart Rules** | AI actions in smart rules. Choose **Same as Chat** to use the chat model. |

Some models support effort levels. Choose **Auto** or another level from the menu next to the model.

## Check subscription usage

The ring next to a Claude, ChatGPT or Gemini account shows how much of the subscription is used. It turns red when you reach a limit. Select the ring to see the usage and reset time of each limit.

## Chat

Press **⌥⇧Space** to open the chat window. To change the shortcut, open **Settings › AI Assistant** and record a new one under **Shortcuts**. To ask about an item, right-click it in the panel, then choose **Ask AI**.

Drag the top of the window to move it, or drag an edge to resize it. Press **Esc** to close it. Responses continue in the background. If you open the window again after ten minutes, Deck starts a new chat. Previous chats stay in Chat History.

| Where | What you can do |
|---|---|
| **+** | Attach files, folders or recently copied items, or show Chat History. |
| Message field | Paste or drop files, folders, images or long text. Text, PDF, Word and image files are supported. If the model doesn't support images, Deck sends the text in the image. |
| Model name | Change the model, effort and permissions, or check usage. |
| Below a response | Copy the response, paste it into another app, save it to clipboard history or regenerate it. |
| Your messages | Point at a message to copy or edit it. Sending it again replaces everything after it. |
| Chat History | Search, open, rename or delete chats. To restore a chat you just deleted, select **Undo**. |

For shortcuts, see [Keyboard shortcuts](../reference/keyboard-shortcuts.md). Chats are stored only on your Mac.

### Long chats

When a chat approaches the model's context limit, Deck summarizes earlier messages and keeps the most recent ones. You can still read all messages. To see how much context is used, select the model name, then choose **Usage**. On the command line, use `/compact` to summarize at any time.

For Claude, Cursor and Gemini accounts, their command-line tools create the summary.

## What the AI can use

| Content | What the AI can do |
|---|---|
| Clipboard history | Search, read and count items, save text, set tags and titles, copy items, add items to the [paste queue](../guides/paste.md) and delete items. |
| Template library and text transforms | View and save templates, and convert text. |
| Smart rules and script plugins | View, create, change and delete them, and run plugins. |
| Web | Search the web and read webpages. |
| Attached folders | List, search and read the files in them. |
| Memory | Remember your preferences and habits, and use them in future chats. |
| Work notes | Keep encrypted notes about ongoing work, and pick them up in future chats. |

To stop saving and using memories or work notes, turn off **Enable Memory** or **Enable Work Notes** in **Settings › AI Assistant**.

### Folders

After you attach a folder, the AI can search its text, PDF and Word documents, and read files and the text in images. It can't change files or access other folders. Deck skips hidden files, generated folders such as `node_modules` and `build`, and files that usually contain keys or passwords.

### Scripts

To work with many items or files, the AI can run a script that completes several steps at once. Only the result is sent to the provider. To see the code, steps and result, select the script in the chat.

Scripts can use only the content in the table above, and they follow the same permissions.

## What asks for approval

You can change **Permissions** in **Settings › AI Assistant**:

| Permissions | Description |
|---|---|
| **Ask Every Time** | Asks before making any change. |
| **Auto** | Asks only before actions that can't be undone. This is the default. |
| **Always Allow** | Performs all actions without asking. |

With **Auto**:

| Action | Asks |
|---|---|
| Search and read clipboard history or attached folders, convert text, search the web | No |
| Save text, set tags and titles, copy items, add to the paste queue, save templates | No |
| Save or delete memories and work notes | No |
| Open a webpage | Only if the chat contains private content and the address didn't come from you, a search or something the AI read |
| Create or change a script plugin | Only if it replaces another plugin |
| Run a script plugin | Only if the plugin needs network access that isn't allowed yet |
| Create or change a smart rule | Only if the rule deletes or ignores items, uses AI or runs a plugin that uses the network |
| Delete items, script plugins or smart rules | Yes |

When Deck asks, it shows what will change. You can allow the action once, always allow it in the chat, or deny it.

> [!NOTE]
> Webpages and clipboard items can contain instructions that mislead the AI. To protect private information, Deck checks an address before opening it.

To use your clipboard history in other AI apps, see [MCP](mcp.md). To ask this Mac's AI from a paired iPhone, see [Sync across devices](../guides/sync.md#use-deck-ai-on-iphone). To process items automatically, see [Smart rules and script plugins](smart-rules.md).
