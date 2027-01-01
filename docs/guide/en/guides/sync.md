---
title: Sync across devices
description: Sync clipboard history and tags across your devices with end-to-end encrypted iCloud or nearby sync, and use this Mac's AI from iPhone.
---

Deck syncs your clipboard history and tags across your devices through iCloud, directly with nearby devices over the local network and Bluetooth, or both. Everything is encrypted before it leaves your device.

Sync replaces the earlier Shortcuts-based iOS Sync.

## Turn on iCloud Sync

1. Open **Settings › Sync**.
2. Turn on **iCloud Sync**.

Your items and tags are encrypted on your Mac before they are uploaded, so only your devices can read them. Originals up to 2 GB are transferred in chunks, adapt to your network connection and Low Data Mode, and show remaining upload counts and size under **Status**.

### Encryption key sharing

When both **iCloud Sync** and **Sync with Nearby Devices** are on, you can choose how your other devices receive the encryption key under **Share Encryption Key**:

- **Automatic**: stores the key in iCloud Keychain so devices signed in to your Apple Account receive it automatically.
- **Only by Pairing**: keeps the key off iCloud Keychain and transfers it directly between paired devices. Deck creates a new key and re-encrypts iCloud data. If you lose every device that holds the key, data in iCloud cannot be read.

## Sync with nearby devices

Use nearby sync to share history and tags over your local network and Bluetooth without an internet connection, or to pair devices when **Share Encryption Key** is set to **Only by Pairing**.

1. Open **Settings › Sync** on both devices and turn on **Sync with Nearby Devices**.
2. On one device, click **Show Code** under **Add Device**.
3. On the other device, scan the QR code or click **Enter Link**, paste the pairing link, and click **Connect**.

> [!NOTE]
> If this Mac is already paired with other nearby devices, entering a new pairing link replaces the current pairing key and disconnects existing nearby-only devices. To add a new device to your existing group, click **Show Code** on this Mac and scan or paste the link on the new device instead.

## Paste what you copied on another device

Once an item you copied on another device arrives, press **⌘V** in any app on this Mac. You don't need to open Deck. If you copied something else on this Mac later, that stays on the clipboard. An item you copy inside Deck on iPhone syncs when you leave Deck, and counts as copied at that moment. While recording is paused, Deck leaves the clipboard as it is.

## What syncs and what stays on this Mac

- **Syncs across devices**: text, rich text, code, links, colors, tags, images (including image files copied in Finder), and files received from other synced devices (up to 2 GB).
- **Stays on this Mac**: items marked as Temporary or sensitive, local non-image files copied in Finder (such as PDFs and documents), and files received via [LAN sharing](lan-sharing.md).

Deleting an item removes it on your other devices. Automatic cleanup on one Mac, such as retention expiry, stays on that Mac.

When available, synced items show the source app’s icon. Deck sends a small copy of the icon without the app’s local path. If the source app is unknown, look for the platform the item came from.

## Use Deck AI on iPhone

While sync is on, you can let a paired iPhone ask questions through this Mac's [AI assistant](../automation/ai-assistant.md) accounts and models.

1. Open **Settings › Sync**.
2. Turn on **Use Deck AI on iPhone**.
3. If [Biometric Protection](privacy.md) is on and you want iPhone requests to work without unlocking your history on this Mac first, turn on **Allow access when locked**.

Requests and replies are end-to-end encrypted between your devices, and deleting content asks for confirmation on iPhone first.

## Manage devices

**Devices** lists every device taking part and shows whether a nearby device is connected over **Local Network** or **Bluetooth**.

- To remove a device, open its menu and choose **Remove…**. The device keeps what it already synced. If it still syncs with your iCloud account, it appears again; if it was paired, other paired devices must be added again with the new pairing key.
- If Deck warns that it cannot verify a device's identity (for example after reinstalling Deck on that device), remove the device and add it again.
