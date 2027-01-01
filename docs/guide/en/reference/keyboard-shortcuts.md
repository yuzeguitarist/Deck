---
title: Keyboard shortcuts
description: Every default keyboard shortcut in Deck, and where to change it.
---

Shortcuts marked with an asterisk (*) need Accessibility permission. The name of this setting depends on your macOS version. See [Installation](../get-started/installation.md).

## Global shortcuts

These work in any app. Queue-paste, Paste Stack, and typing-paste shortcuts can also require **Input Monitoring** to detect their keys while another app is active. On macOS versions that require it, macOS or Deck asks the first time they are used; if you deny it, turn Deck on in **System Settings › Privacy & Security › Input Monitoring**.

| Shortcut | Action | Change it in |
|---|---|---|
| **⇧⌘V** | Show or hide the panel. On installs upgraded from 1.4.5 or earlier it is **⌘P**. | **Settings › Shortcuts**, **Show/Hide Deck** |
| Double-tap **⌥** or **⌘** | Show or hide the panel. Off by default. | **Settings › Shortcuts**, **Press Option Twice** and **Press Command Twice** |
| Unset by default * | Start or close Paste Stack. | **Settings › Shortcuts**, **Paste Stack** |
| **⌃⌘V** | Paste the next item in queue mode. **⇧⌘V** on upgraded installs. | **Settings › Shortcuts**, **Paste in Order** |
| **⌥⌘V** * | Paste by typing. | **Settings › Shortcuts**, **Paste by Typing** |
| **⇧** three times * | Open Cursor Assistant. Off by default. | **Settings › Cursor Assistant** |
| **⌥⇧Space** | Open the AI chat. | **Settings › AI Assistant** |

## In the panel

| Keys | Action |
|---|---|
| **←** **→** | Move between items (horizontal layout). |
| **↑** **↓** | Move between items (vertical layout). In horizontal layout, **↑** goes to the search field and **↓** goes back to the list. |
| **⌃N** **⌃P** | Next and previous item. |
| **⌃F** **⌃B** | Right and left (horizontal layout). |
| **⌃A** **⌃E** | Jump to the newest and the oldest item. |
| **Return** * | Paste the selected items. |
| **⇧Return** * | Paste as plain text, or the text recognized in an image. |
| **⌘-click** **⇧-click** | Add an item to the selection, or select a range. |
| **⇧←** **⇧→** **⇧↑** **⇧↓** | Extend the selection. |
| **⌘A** | Select all items in the list. |
| **⌘E** | Edit the text of the selected item. |
| **⌘O** | Open the selected item in its default app. |
| **⌥P** | Keep the panel open while you use other apps, or let it close again. |
| **⌘1** to **⌘9** * | Paste item 1 to 9 of your history, not counting the important items in front. The modifier can be **⌥** or **⌃**. |
| **Space** | Open or close the preview. |
| **⌫** | Delete the selected items. Deck asks before deleting several. |
| **⌘Z** | Undo the last deletion while the history list has focus. Repeat before closing the panel to undo earlier deletions. |
| **⌘C** | Copy the selected items and close the panel, or the text selected in an image preview. |
| **Tab** **⇧Tab** | Switch to the next or previous category chip. |
| **⌘F** | Move to the search field and select its text. |
| **⌃U** | Clear the search field. |
| **⌘,** | Open or close Settings. |
| **⌘Q** | Ask to quit Deck. |
| **Esc** | Clear the search, then return to the list, then end the selection, then close the panel. With the panel kept open, return to the other app. |
| **⌘W** | Close the panel. |

Typing a letter or number while the list has focus starts a search. Number shortcuts and **Return** need the list to have focus, so press **Return** once in the search field first.

## Queue mode

| Keys | Action |
|---|---|
| **⌥Q** | Turn queue mode on or off. Selected items go into the queue in the order you chose them. |
| **⌘1** to **⌘9** | Add or remove an item. |
| **⌃⌘V** * | Paste the next item. |
| **⌘V** / **⌥⇧⌘V** * | Paste the next item (or plain text) while Paste Stack is open. |

## Vim mode

Turn on **Enable Vim-style navigation** in **Settings › Shortcuts**.

| Keys | Action |
|---|---|
| **h** **l** | Left and right (horizontal layout). |
| **j** **k** | Down and up in vertical layout. In horizontal layout, **j** moves right and **k** moves left. |
| **/** | Move to the search field. |
| **x** or **d d** | Delete the selected item. |
| **y** | **Copy to top**: copy the item and move it to the top. |

With **Start in Insert mode** on, the panel opens ready to type. **Esc** returns to normal mode and keeps your text.

## Cursor Assistant popup

| Keys | Action |
|---|---|
| **↑** **↓** or **⌃P** **⌃N** | Move the selection. |
| **j** **k** | Move the selection, with Vim mode on. |
| **1** to **9** | Pick an item. |
| **Return** | Paste the selected item. |
| **Esc** | Close the popup. |

## AI chat window

| Keys | Action |
|---|---|
| **Return** | Send the message. **⇧Return** starts a new line. |
| **↑** | Edit the last message from an empty message field. |
| **⌘.** | Stop the response. |
| **⌘R** | Regenerate the response. |
| **⇧⌘C** | Copy the last response. |
| **⌘Return** | Allow the action. **⌥⌘Return** always allows it in the chat. |
| **⌘N** | Start a new chat. |
| **⌃⌘S** | Show or hide Chat History. |
| **⌘F** | Search Chat History. Use **↑** and **↓** to select a chat, **Return** to open it and **⌘⌫** to delete it. |
| **Page Up** **Page Down** | Scroll the chat. |
| **Esc** | Deny an action, cancel an edit or close the window. |
| **⌘W** | Close the window. |

## Search rules list

| Keys | Action |
|---|---|
| **↑** **↓** | Move through the rules. |
| **1** to **0** | Pick a rule by number. |
| **Return** | Use the selected rule. |
| **/** | Close the list and type a slash. |
| **Esc** | Close the list. |
