---
title: Installation
description: Download Deck, move it to Applications and give it the permissions it needs.
---

## Requirements

- macOS 14 or later.
- A Mac with Apple silicon or an Intel processor.

## Install Deck

Download Deck from [deckclip.app/download](https://deckclip.app/download), or install it with Homebrew:

```sh
brew install --cask yuzeguitarist-deck
```

If you downloaded the app, move **Deck** to the **Applications** folder, then open it.

The first time Deck starts, a welcome window helps you set it up: open at login, the shortcut, how long to keep items, the permission to paste, and importing the history of other clipboard apps. Deck has no Dock icon. It lives in the menu bar.

## Set up direct paste

Deck sends a keyboard shortcut to paste into other apps. You can skip this permission and press **⌘V** yourself after choosing an item.

Click **Open System Settings** in the welcome window or **Open Settings** under **Settings › General › Permissions**. Deck opens the corresponding list in **System Settings › Privacy & Security**.

- On **macOS 27.3 or later**, click **+** below **System & App Protection Override** and select **Deck** from **Recently Requested** or **Applications**. If Deck is listed, click **ⓘ** beside it to review access. Access to selected apps may not allow simulated keystrokes. You can still paste manually.
- On **macOS 27.0–27.2**, drag **Deck** from the small window into **Device Control and Data Access** or click **+** to add it. If Deck is listed, turn it on.
- On **macOS 26 or earlier**, follow the same steps in **Accessibility**.

After a signature change, macOS may treat Deck as a new app. If the old entry no longer works, select it, click **−** to remove it, then click **+** to add Deck again.

You can check the current state in **Settings › General** under **Permissions**.

Paste by typing, Cursor Assistant, and the double-tap shortcuts also use this permission.

> [!NOTE]
> If macOS asks you to allow Input Monitoring, allow it. Deck uses it to detect its keyboard shortcuts.

## Upgrade from 1.4.5 or earlier

From version 1.4.6, Deck uses a new signature, and macOS treats it as a new app.

1. Grant the permission again, as described above.
2. If a Keychain prompt appears on first launch, enter your login password and choose **Always Allow**. If you deny it, encrypted history stays unreadable until you allow access.

If you upgrade from 1.4.5 or earlier, the shortcut that opens Deck stays **⌘P**. New installs use **⇧⌘V**. You can change it in **Settings › Shortcuts**.

## The menu bar icon

Click the Deck icon in the menu bar to show or hide the panel. Right-click it for a menu:

- **Show Deck**
- **Pause Recording**, with a submenu: **Resume Recording**, **Pause for 5 minutes**, **Pause for 15 minutes**, **Pause for 30 minutes**, **Pause for 1 hour**, and **Pause until manually resumed**
- **Settings...**
- **Feedback**
- **Check for Updates**
- **Quit Deck**

To hide the icon, turn off **Show in Menu Bar** in **Settings › General**. You can still open Deck with its keyboard shortcut.

## Launch at login

Turn on **Open at Login** in **Settings › General** to start Deck when you log in.

## Updates

Deck checks for updates automatically and notifies you when one is available. To check yourself, choose **Check for Updates** in **Settings › About** or in the menu bar menu.

## Uninstall

1. Quit Deck from the menu bar menu.
2. Delete **Deck** from the **Applications** folder.
3. Optional: delete `~/Library/Application Support/Deck` to remove your history.

If you installed with Homebrew, run `brew uninstall --cask yuzeguitarist-deck` instead of step 2.
