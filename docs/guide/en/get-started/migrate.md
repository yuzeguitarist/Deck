---
title: Migrate from another app
description: Import your clipboard history from Paste, Maccy, PasteNow, Flycut, PasteBar or CliperX, and back up Deck's own history.
---

Deck can import the history of six other clipboard apps. It reads their local data and leaves the originals untouched.

## Supported apps

- Paste
- Maccy
- PasteNow
- Flycut
- PasteBar
- CliperX

## Import your history

The same list appears in two places: on the welcome screen the first time you open Deck, and in **Settings › Storage**.

1. Open **Settings › Storage**.
2. Find the **Migrate clipboard history** section. Deck scans for installed apps and shows the number of items each one has.
3. Click **Migrate Now** next to an app, or **Migrate All** to import every source.

Each row shows its state: **Ready to migrate**, **In progress**, **Completed**, **Failed**, or **Not found**. If an app is not detected, check that it is installed and has history, then click **Rescan**.

You do not need to quit the other app first. Deck only reads its data.

If Biometric Protection is on, Deck asks you to authenticate before importing from Maccy or CliperX. See [Privacy and security](../guides/privacy.md).

## What is imported

- Text, rich text, files, and images, as far as each app stores them. Flycut stores only text, so only text comes from Flycut.
- The original copy time. Imported items keep their timestamps, so they appear further down the panel. Search or scroll to find them.
- The source app of each item, when Deck can identify it.

## What is not imported

Pins, tags, favorites, and groups from the other app are not carried over. Every imported item arrives untagged. In Flycut, favorites are imported as ordinary items.

## Back up Deck's own history

Use export and import to move your history to another Mac or keep a copy.

1. Open **Settings › Storage**.
2. In **Data Management**, click **Export** next to **Export Clipboard History**.
3. Choose where to save the `.json` file.

To restore, click **Import** next to **Import Clipboard History** and choose the file.

> [!WARNING]
> The exported file is plain-text JSON. It is not encrypted, even if Biometric Protection is on. Anyone who opens the file can read your history. Store it somewhere safe and delete it when you no longer need it.

The export contains your items and their tag IDs. It does not contain tag names or colors.

If Biometric Protection is on, Deck asks you to authenticate before exporting or importing.

> [!NOTE]
> **Database Recovery Backup** in the same tab is a different feature. It is a safety copy Deck uses to recover from a damaged database, not a file you can move to another Mac.
