---
title: Paste
description: Paste items as they are or as plain text, and use quick paste, queue mode, paste by typing, and Cursor Assistant.
---

## Paste an item

Select an item and press **Return**, or double-click it. Deck closes the panel and pastes into the app you were using.

Pasting into other apps needs Accessibility permission. Without it, Deck copies the item to the clipboard and you paste with **⌘V**. See [Installation](../get-started/installation.md).

If double-clicking or **Return** only copies, check that **Double-click to paste directly** is on in **Settings › General**.

## Paste as plain text

Press **⇧Return** to paste without formatting. You can also right-click a text item and choose **Paste as Plain Text**.

Two options in **Settings › General**, under **Smart Features**, adjust text as you paste. Both are on by default:

- **Smart Plain-Text Paste** removes formatting in apps such as Word and Excel. In rich-text editors, it keeps styles but removes background color.
- **Smart Line Break Removal** removes hard line breaks from text copied out of PDFs and web pages.

## Convert and paste

Right-click a text item and choose **Convert and Paste** to change the text as you paste it, for example to format JSON or encode Base64. Script plugins you installed appear in the same menu. For the list of transforms, see [Smart Rules](../automation/smart-rules.md).

## Quick paste

Hold **⌘** in the panel to see numbers 1 to 9 on the first nine cards. Press **⌘1** to **⌘9** to paste one at once.

To use **⌥** or **⌃** instead, open **Settings › Shortcuts** and change **Main Panel Number Quick-Paste Modifier Key**.

## Queue mode

Queue mode pastes several items one after another.

1. Open the panel and press **⌥Q**. A bar at the bottom shows **Queue Mode**.
2. Press **⌘1** to **⌘9** to add items in the order you want. Press the same keys again to remove an item.
3. Press **Esc** to close the panel and switch to the app where you want the items.
4. Press **⌃⌘V** to paste the first item, and again for each next item. A small window shows how many remain.

Queue mode ends after the last item. To leave early, press **⌥Q** in the panel or click **Quit** in the bar. **Clear** empties the queue.

In **Settings › Shortcuts**, under **Queue Mode**, you can:

- change **Sequential Paste Shortcut**, or clear it to turn it off
- set **Number mapping anchor** to **Leftmost card** or **Focused card**, so the numbers start from the first card or from the selected one

If you upgraded from 1.4.5 or earlier, the sequential paste shortcut is **⌘⇧V**.

## Paste by typing

Some places block pasting, such as certain remote screens and login fields. Paste by typing types the clipboard text one character at a time instead.

1. Copy the text.
2. Click in the place you want to type.
3. Press **⌘⌥V**.

Deck types the current clipboard text, not the item selected in the panel. It handles up to 5,000 characters, and line breaks are typed as **⇧Return**.

To stop, press **Esc**, press **⌘⌥V** again, or click, scroll, or type anything. Typing also stops when the screen locks or the Mac sleeps.

It needs Accessibility permission. To change the shortcut or turn it off, open **Settings › Shortcuts** and find **Paste by typing**.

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
3. Add content with **Add Phrase**, or right-click an item in the panel and choose **Add to Template Library**.
4. Open **Settings › Cursor Assistant** and link a trigger word to the library.

Type the trigger word in any app, press **⇧** three times, and choose from the library.
