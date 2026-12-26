---
title: Troubleshooting
description: Fixes for common problems with pasting, shortcuts, recording, search, and connections.
---

## Pasting only copies the item

Check the permission row under **Settings › General › Permissions**.

- If you see **Open Settings**, click it and follow the [installation guide](../get-started/installation.md) to add Deck or review its access.
- If the row says **On**, check that **Double-Click to Paste** is enabled in **Settings › General**.

To paste manually, double-click the item in Deck or press **Return** with the item selected in the list. If Deck asks for permission, click **Set Up Later**. Then press **⌘V** in the destination app.

## A shortcut does nothing

- Another app may use the same keys. Choose a different shortcut in **Settings › Shortcuts**.
- Paste by typing and Cursor Assistant need Accessibility permission.
- Queue paste, Paste Stack, paste by typing, and Cursor Assistant can also need **Input Monitoring**. If Deck is on under **System Settings › Privacy & Security › Input Monitoring** and a shortcut still does nothing, select Deck, click **−** to remove it, then click **+** to add it again, and reopen Deck. An old entry can stop working after an update.
- **⌘1** to **⌘9** and **Return** work when the list has focus. If you were typing in the search field, press **Return** first.
- Cursor Assistant and the double-tap shortcuts are off by default. Turn them on in Settings.
- While you record a new shortcut, the old shortcuts pause.
- If Deck is running but you cannot bring it up, open it again from Applications or Spotlight. If the Settings window is open or minimized, that window comes up instead; close it first.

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
