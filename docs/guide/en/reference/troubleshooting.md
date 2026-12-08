---
title: Troubleshooting
description: Fixes for common problems with pasting, shortcuts, recording, search, and connections.
---

## Pasting only copies the item

If Deck copies an item but does not paste it, Accessibility permission (**Device Control and Data Access** on macOS 27) is missing or out of date.

1. Open **Settings › General** and look under **Permissions**.
2. If there is an **Open Settings** button, click it and drag **Deck** into the list.
3. If Deck is already on in the list, select it, click **−**, then click **+** and add Deck again. This is often needed after an update.

Also check that **Double-Click to Paste** is on in **Settings › General**.

## A shortcut does nothing

- Another app may use the same keys. Choose a different shortcut in **Settings › Shortcuts**.
- Double-tap **⌥** or **⌘**, paste by typing, and Cursor Assistant need Accessibility permission.
- **⌘1** to **⌘9** and **Return** work when the list has focus. If you were typing in the search field, press **Return** first.
- Cursor Assistant and the double-tap shortcuts are off by default. Turn them on in Settings.
- While you record a new shortcut, the old shortcuts pause.

## A Keychain prompt appears after upgrading

After you upgrade from 1.4.5 or earlier, macOS may ask for access to the Keychain. Enter your login password and choose **Always Allow**. If you deny it, encrypted history stays unreadable until you allow access. Nothing is lost.

## Nothing is recorded

- Recording may be paused. Right-click the menu bar icon and choose **Resume Recording**.
- The app you copy from may be in the ignored apps list.
- Deck skips content it treats as sensitive, such as bank card numbers and passwords, when the privacy options for that are on.

See [Privacy and security](../guides/privacy.md) for the ignored apps list and the privacy options.

## Search finds nothing

- Check the **Search mode** in **Settings › General**. **Exact** matches your text literally, so a typo finds nothing. **Keyword** tolerates typos.
- **Hybrid** looks at recent items only. Older items match by keyword but not by meaning.
- A search between slashes is a regular expression, and it is case-sensitive. `/Error/` does not match `error`.
- A category chip or a search rule may be narrowing the results. Select **All** and remove the rule.

See [Search](../guides/search.md) and [Search syntax](search-syntax.md).

## Other devices do not appear in LAN sharing

Both Macs need LAN sharing turned on and must be on the same network. See [LAN sharing](../guides/lan-sharing.md), including how to connect by IP address.

## deckclip cannot connect

Deck must be running, and **Enable Deck CLI** must be on in **Settings › Deck CLI**. Run `deckclip health` to test the connection. See [The deckclip command line](../automation/cli.md).

## Report a problem

Open an issue at [github.com/yuzeguitarist/Deck/issues](https://github.com/yuzeguitarist/Deck/issues), or send feedback at [deckclip.app/feedback](https://deckclip.app/feedback). You can also choose **Feedback** in the menu bar menu. Include your macOS version, your Deck version, and the steps that cause the problem.
