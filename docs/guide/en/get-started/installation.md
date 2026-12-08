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
brew tap yuzeguitarist/deck
brew install --cask deckclip
```

If you downloaded the app, move **Deck** to the **Applications** folder, then open it.

The first time Deck starts, a welcome window helps you set it up: open at login, the shortcut, how long to keep items, the permission to paste, and importing the history of other clipboard apps. Deck has no Dock icon. It lives in the menu bar.

## Grant Accessibility permission

Deck needs Accessibility permission to paste into other apps. Without it, Deck can still copy an item to the clipboard, but you paste it yourself with **⌘V**.

> [!NOTE]
> macOS 27 calls this permission **Device Control and Data Access**. Earlier versions call it **Accessibility**.

1. Click **Open System Settings** in the welcome window, or **Open Settings** under **Permissions** in **Settings › General**. The list opens in System Settings, with a small Deck window beside it.
2. Drag **Deck** from the small window into the list. If Deck is already in the list, turn it on.

You can also open **System Settings › Privacy & Security › Accessibility** (**Device Control and Data Access** on macOS 27) yourself, click **+**, and add Deck from **Applications**.

If Deck is already in the list with the switch on, but pasting does not work, remove it and add it again:

1. Select **Deck** in the list.
2. Click **−** to remove it.
3. Click **+** and add Deck again, then turn it on.

macOS treats Deck as a new app after its signature changes, so this can be needed after an update.

You can check the current state in **Settings › General** under **Permissions**.

Paste by typing, Cursor Assistant, and the double-tap shortcuts also use this permission.

> [!NOTE]
> If macOS asks you to allow Input Monitoring, allow it. Deck uses it to detect its keyboard shortcuts.

## Upgrade from 1.4.5 or earlier

From version 1.4.6, Deck uses a new signature, and macOS treats it as a new app.

1. Grant the permission again, as described above.
2. If a Keychain prompt appears on first launch, enter your login password and choose **Always Allow**. If you deny it, encrypted history stays unreadable until you allow access.

If you upgrade from 1.4.5 or earlier, the shortcut that opens Deck stays **⌘P**. New installs use **⌘⇧V**. You can change it in **Settings › Shortcuts**.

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

If you installed with Homebrew, run `brew uninstall --cask deckclip` instead of step 2.
