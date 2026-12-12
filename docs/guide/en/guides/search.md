---
title: Search
description: Find items by keyword, meaning, or regular expression, and narrow results with categories and rules.
---

## Search your history

Open the panel and start typing. Deck searches:

- custom titles
- the names of the apps items came from
- item types, formats, tags, and dates (such as `image`, `file`, `link`, `code`, `color`, `png`, `today`)
- the text of items
- text recognized in images (OCR)
- file names

Type several words separated by spaces in any order to narrow results without leaving the search bar. For example, `image finder a png` finds PNG images copied from Finder whose name matches `a` and `png`. Put a phrase in double quotes, like `"file not found"`, to match those words literally together.

Press **Return** to move from the search field to the results, and **Return** again to paste. Press **⌘F** to put the cursor in the search field from the list.

## Search modes

Choose a mode in **Settings › General**, under **Search**, with **Search mode**.

| Mode | What it does |
|---|---|
| **Exact** | Matches your text literally, ignoring case. |
| **Keyword** | The default. Matches your text first, then finds close matches that tolerate typos. |
| **Hybrid** | Finds keyword matches and also items with a similar meaning. |

Hybrid search runs on your Mac and works offline. It looks at your recent items rather than your whole history.

## Regular expressions

To search with a regular expression, put it between slashes. For example, type `/\d{4}-\d{2}-\d{2}/` to find dates like 2026-02-24.

Regular expression searches are case-sensitive. If the pattern is not valid, the search shows no results.

## Categories

The chips beside the list filter by kind. Select **Text**, **Images**, **File**, **Important**, or one of your tags, and search within it. Press **Tab** and **⇧Tab** to switch chips from the keyboard.

## Search rules

Rules narrow results by app, date, type, code language, or length.

1. Type `/` at the start of the search field, or after a space. A list of rules opens.
2. Choose a rule with the arrow keys and **Return**, or press its number.
3. Type a value, for example `Safari` after **app:**.
4. Press the space bar to finish the rule.
5. Type your keyword after the space.

For example, `app:Safari date:last week invoice` finds items containing "invoice" that you copied in Safari last week. You can also type rules like `app:Safari` or `type:image` directly without pressing `/`. While the list is open, press `/` again to type a literal slash. Press **Esc** to close the list.

See [Search syntax](../reference/search-syntax.md) for every rule, its values, and examples.
