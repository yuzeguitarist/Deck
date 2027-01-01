---
title: Paste
description: Paste items as they are or as plain text, and use quick paste, queue mode, Paste Stack, paste by typing, and Cursor Assistant.
---

## Paste an item

Select an item and press **Return**, or double-click it. Deck closes the panel and pastes into the app you were using.

Direct paste requires permission to send keystrokes. On macOS 27.3 or later, access to selected apps may still prevent this. To paste manually, choose **Set Up Later** if prompted, switch to the destination app and press **⌘V**. See [Installation](../get-started/installation.md).

If you expected direct paste, check both **Double-Click to Paste** and **Permissions** in **Settings › General**.

## Paste several items

Select several items (see [History and organization](history.md#select-several-items)) and press **Return**. Texts are pasted as one, each on its own line, and images and files as files. If you select both, Deck pastes the texts and the files one after the other, in the order you chose.

If Deck beeps when you try to paste a mixed selection with limited access on macOS 27.3 or later, try pasting each item separately. Some app-specific formats cannot be combined on the clipboard.

To paste them one at a time instead, press **⌥Q** with the items selected. They go into the [queue](#queue-mode) in the same order.

## Keep the panel open

Press **⌥P** or click the pin at the top of the panel. The panel then stays open while you work in other apps, and every paste goes to the app you used last. This is useful for dragging several images into an app, one after the other.

Press **Esc** to give the keyboard back to the other app, and the panel shortcut to come back. Press **⌘W** or **⌥P** to let the panel close again.

## Paste as plain text

Press **⇧Return** to paste without formatting. You can also right-click a text item and choose **Paste as Plain Text**.

For an image, **⇧Return** pastes the text recognized in it. You can also right-click the image and choose **Paste OCR Text**.

Two options in **Settings › General**, under **Smart Features**, adjust text as you paste. Both are on by default:

- **Remove Formatting When Pasting** removes formatting in apps such as Word and Excel. In rich-text editors, it keeps styles but removes background color.
- **Remove Extra Line Breaks** removes hard line breaks from text copied out of PDFs and web pages.

## Open an item in another app

Press **⌘O** to open the selected item where your Mac opens it: a link in your browser, a file or image in its app, and a text in your text editor. To choose the app, right-click the item and choose **Open With**.

Images you drag out of Deck arrive as files, so apps that only take files, such as video editors, accept them.

## Convert and paste

Right-click a text item and choose **Convert and Paste** to change the text as you paste it, for example to format JSON or encode Base64. Script plugins you installed appear in the same menu. For the list of transforms, see [Smart Rules](../automation/smart-rules.md).

## Quick paste

Hold **⌘** in the panel to see numbers 1 to 9 on the first nine cards of your history. [Important items](history.md#keep-items-important-and-temporary) in front of it have no number. Press **⌘1** to **⌘9** to paste one at once.

To use **⌥** or **⌃** instead, open **Settings › Shortcuts** and change **Quick Paste Modifier**.

## Queue mode

Queue mode pastes several items one after another.

1. Open the panel and press **⌥Q**. A bar at the bottom shows **Queue Mode**.
2. Press **⌘1** to **⌘9** to add items in the order you want. Press the same keys again to remove an item.
3. Press **Esc** to close the panel and switch to the app where you want the items.
4. Press **⌃⌘V** to paste the first item, and again for each next item. A small window shows how many remain.

Queue mode ends after the last item. To leave early, press **⌥Q** in the panel or click **Quit** in the bar. **Clear** empties the queue.

In **Settings › Shortcuts**, under **Queue Mode**, you can:

- change **Paste in Order**, or clear it to turn it off
- set **Number From** to **First card in history** or **Focused card**, so the numbers start behind the important items or from the selected card

If you upgraded from 1.4.5 or earlier, the sequential paste shortcut is **⇧⌘V**.

## Paste Stack

Paste Stack collects items as you copy them and pastes them out in order.

1. Start Paste Stack from the menu bar (**Start Paste Stack**), by clicking **Collect Copies** in the queue bar, or with a global shortcut you set in **Settings › Shortcuts** under **Queue Mode** (for example, **⌃⌘C** or **⇧⌘C**).
2. If text or a file is selected when you press the Paste Stack shortcut, Deck copies it into the stack right away. Otherwise the floating stack opens ready to collect.
3. Keep copying with **⌘C** or cutting with **⌘X** in any app. Each copy appends to the floating stack (up to 50 items).
4. Switch to your destination app and press **⌘V** to paste the top item, or **⌥⇧⌘V** to paste it as plain text. Click any row in the floating stack to paste that item out of order, drag a row to reorder it, or use **Oldest / Newest**, **Aa** (plain text), **Undo**, and **Paste All** (when every item is text) right in the stack.

To see the whole content of an item, rest the pointer on its row. Its [preview](previews.md) opens beside the stack. Move the pointer into the preview to scroll, zoom, or click its buttons, or to another row to see the next item. The app you are working in keeps the keyboard, so **⌘V** still pastes, and the arrow and page keys work in that app rather than in the preview. To copy selected text, right-click it. While Paste Stack is collecting, what you copy from a preview joins the stack too.

When you paste the last item, Paste Stack closes automatically and restores normal **⌘V**. To close early, press your Paste Stack shortcut again, click **×**, or choose **Close Paste Stack** from the menu bar; right-click the floating stack to **Clear Stack** while keeping it open.

Sensitive content from password managers and ignored apps is skipped automatically. Items excluded from history stay in memory only while the stack is open, are never written to your clipboard history, and are cleared immediately when the stack closes or the screen locks.

To keep **⌘V** unchanged while Paste Stack is open and paste with **Paste in Order** instead, turn off **Paste with ⌘V while Paste Stack is open** in **Settings › Shortcuts**. Paste Stack needs Accessibility permission.

## Paste by typing

Some places block pasting, such as certain remote screens and login fields. Paste by typing types the clipboard text one character at a time instead.

1. Copy the text.
2. Click in the place you want to type.
3. Press **⌥⌘V**.

Deck types the current clipboard text, not the item selected in the panel. It handles up to 5,000 characters, and line breaks are typed as **⇧Return**.

To stop, press **Esc**, press **⌥⌘V** again, or click, scroll, or type anything. Typing also stops when the screen locks or the Mac sleeps.

It needs Accessibility permission. To change the shortcut or turn it off, open **Settings › Shortcuts** and find **Paste by Typing**.

## Cursor Assistant

Cursor Assistant shows a small menu of clipboard items next to your text cursor in any app.

1. Open **Settings › Cursor Assistant** and turn on **Enable Cursor Assistant**.
2. In any app, optionally type a trigger word such as `json`, `url`, or `img`.
3. Press **⇧** three times quickly.
4. Pick an item with **↑** and **↓**, or press **1** to **9**, then press **Return**.

Deck removes the trigger word and pastes the item. Without a trigger word, the menu shows your five most recent items. Press **Esc** to close it.

Built-in trigger words filter by kind: `json` and `code` for code, `url` and `link` for links, `img` and `image` for images, `file` for files, `color` for colors, and `text` for text. Add your own under **Custom Trigger Words**.

To use another key for the triple press, change **Trigger Key**, or set a **Custom Trigger Key** such as **⌘K**. Cursor Assistant needs Accessibility permission.

## Template library

A template library is a named collection of phrases and other items you reuse. Cursor Assistant shows a library when you type its trigger word.

1. Open **Settings › Template Library** and click **New Library**.
2. Name the library and pick a color.
3. Add content with **Add Phrase**, or right-click an item in the panel and choose **Add to Template Library**. To change or move a phrase, click the **···** button next to it.
4. Open **Settings › Cursor Assistant** and link a trigger word to the library.

Type the trigger word in any app, press **⇧** three times, and choose from the library.
