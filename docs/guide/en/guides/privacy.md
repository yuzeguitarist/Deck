---
title: Privacy and security
description: Encrypt your history, lock the panel, filter sensitive copies, pause recording, and control what leaves your Mac.
---

Deck keeps your history on your Mac. This page covers the settings that protect it, in **Settings › Privacy & Security**.

## Biometric protection

**Biometric Protection** is one switch that does two things:

- It encrypts your whole history on disk.
- It asks you to authenticate before the panel opens.

It is off by default. Until you turn it on, history is stored unencrypted.

### Turn it on

1. Open **Settings › Privacy & Security**.
2. Under **Biometric Protection**, turn on **Enable Touch ID protection**. The name shows Face ID or Optic ID on Macs that use them.
3. Authenticate when asked.
4. Wait for **Encrypting…** to finish. The panel cannot open meanwhile.

The switch is unavailable if your Mac has no biometrics set up.

Deck keeps the encryption key in the system Keychain on your Mac. The panel asks for biometrics and falls back to your Mac password if biometrics are unavailable.

### How often it asks

After you authenticate, the panel reopens without asking for 5 minutes. To be asked every time, turn on **Require authentication every time**.

### What else it protects

With Biometric Protection on, Deck also asks you to authenticate before:

- the command line or an MCP client reads your history (see [The deckclip command line](../automation/cli.md))
- you export or import history
- you clear all data
- you open statistics

It also hides your storage location in **Settings › Storage**, and it changes how [LAN sharing](lan-sharing.md) verifies devices.

### Turn it off

1. Turn off **Enable Touch ID protection**.
2. Authenticate.
3. Wait for **Decrypting…** to finish.

Your history is decrypted and kept. **Delete Encryption Key**, under **Security Status**, does the same: it decrypts your data, then removes the key.

## Privacy options

These switches are under **Privacy Options**. Items that match are not saved at all.

| Setting | What it does | Default |
|---|---|---|
| **Show during screen sharing** | When off, the panel stays out of screen sharing, recordings, and presentations. | On |
| **Show Link Previews** | Builds previews for copied links. | On |
| **Ignore confidential content** | Skips items that password managers and macOS mark as secret. | On |
| **Ignore Sensitive Windows** | Skips copies made while a window title looks sensitive. | On |
| **Ignore Bank Card Numbers** | Skips bank card numbers. | On |
| **Ignore ID Numbers** | Skips ID, passport, and SSN numbers. | On |

### Confidential content

When **Ignore confidential content** is on, Deck skips anything an app marks as a password or concealed value. Password managers do this when you copy a password. Deck also respects the system flag that asks to keep an item out of clipboard history.

### Window titles

**Ignore Sensitive Windows** reads the title of the window you copied from. It skips the copy if the title contains words such as `password`, `login`, `token`, `2FA`, `keychain`, `密码`, or `验证码`. It needs Deck to have Accessibility permission.

Broad words can match harmless windows. If a copy you want is skipped, turn this setting off.

### Bank cards and ID numbers

**Ignore Bank Card Numbers** skips a copy when the whole text is a single card number, with or without spaces or hyphens, that passes the standard card check. A card number inside a longer sentence is not caught.

**Ignore ID Numbers** skips text that contains:

- a Chinese mainland ID number
- a Taiwan or Hong Kong ID number
- a German tax ID
- a US Social Security number, when it is the whole text or sits next to words like "SSN" or "social security"
- a passport number, when it is the whole text or sits next to words like "passport" or "护照"

Other countries' documents are not detected.

## Ignored apps

Deck does not save anything copied from the apps in **Ignored Apps**. It starts with **Passwords** and **Keychain Access**.

1. Click **+** next to **Ignored Apps**.
2. Choose an app from the file picker.

To remove an app, hover over its row and click the **x**.

## Pause recording

Pausing stops Deck from saving new copies.

1. Click the Deck icon in the menu bar.
2. Choose **Pause Recording**.
3. Choose **Pause for 5 minutes**, **Pause for 15 minutes**, **Pause for 30 minutes**, **Pause for 1 hour**, or **Pause until manually resumed**.

The menu then shows **Paused (until …)** or **Recording Paused**. Choose **Resume Recording** to continue. The pause button at the bottom of the panel starts and ends an open-ended pause too.

A pause survives quitting and restarting Deck. Anything you copy while paused is not saved afterward.

## Screen sharing

Turn off **Show during screen sharing** to keep the panel out of screen sharing, screen recordings, and presentations. Deck does not detect when you are sharing. The setting applies all the time.

## Steganography

Steganography hides text inside an image or inside ordinary-looking text. Both are encrypted.

1. Right-click a text item.
2. Choose **Steganography**.
3. Choose **Hide in Image...** and pick a picture, or **Hide as Text**.

Deck adds the result to your history and copies it. The image version is saved as a PNG, which must not be compressed or converted afterward, or the hidden text is lost.

To read hidden text, right-click the item and choose **Decode Stego**. If nothing is found, Deck says so.

Deck also decodes automatically: copied text that carries hidden content is stored as plain text. Images are decoded automatically only after you set a shared passphrase.

### Shared passphrase

Without a passphrase, only the Mac that hid the text can read it. To share it with someone else:

1. Open **Settings › Privacy & Security**.
2. Under **Stego Key**, type a passphrase in **Shared Passphrase** and click **Save**.
3. Give the same passphrase to the other person, who saves it the same way.

Click **Clear** to remove it.

## Link previews

**Show Link Previews** is on by default. When you copy a link, Deck fetches the page to read its title, description, and image. It also requests the site's icon from public icon services. This visits the link, which can use up a one-time link or reveal that you copied it. Turn the setting off to stop this.

## Analytics

**Share Analytics Data** is off by default. Deck keeps your choice when you update. If sharing was on, Deck automatically sends the new daily summaries after the update. Select **View Privacy Policy…** at the end of the note to learn how the data is used. When sharing is on, **Preview** shows the current and pending reports on your Mac without sending them.

- Deck counts attempts, outcomes and time ranges for actions such as opening the panel, saving a copy, searching and pasting. It also measures OCR, plugins, AI replies, sync and update checks.
- It counts warnings and errors by source file, line and optional error code. It records interrupted runs, CPU time, memory use and pressure, disk activity and wakeups. A force quit can count as an interruption.
- Each report includes the day, Deck version and build, macOS version, processor architecture, a random report ID and a random ID that changes each time you turn sharing back on.
- Reports distinguish missing, limited and full Accessibility access, the Input Monitoring check and whether history encryption is on. Deck separately counts attempts to start listening for shortcuts because the system's permission check can be stale. No keystrokes are recorded.
- Deck counts outcomes of normal history key access, opening the database, encryption changes, export reads and restores. This includes whether Deck corrected encryption flags. Cancellation, blocked interaction, authentication failure, an unreadable item and an invalid Keychain are separate results. Diagnostics never asks for a key or prompts for permission.

The reports exclude keys, Keychain item contents, accounts, clipboard content, search terms, conversations, app and plugin names, file paths, log messages, device name, language and time zone.

Deck sends completed reports at 15:00 local time or when it next starts. It retries unsent reports for up to seven days after the reporting period ends. Turning sharing off stops collection and removes pending reports. Reports already received expire after about seven days.

## Where your data is stored

Your history is in `~/Library/Application Support/Deck`. To move it, for example to an external drive, see [History and organization](history.md#storage-location).
