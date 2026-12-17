---
title: Share between Macs
description: Send items and groups to other Macs on your network, with or without a verification code.
---

LAN sharing sends clipboard items and groups directly between Macs on the same local network. Nothing goes through a server.

> [!NOTE]
> Deck 1.4.8 uses LAN sharing protocol v3 and requires Deck 1.4.8 or later on both Macs. It is not compatible with Deck 1.4.7 and earlier. For automatic multi-device history sync, see [Sync across devices](sync.md).

## Turn it on

1. Open **Settings › LAN**.
2. Turn on **Enable LAN Sharing**.
3. Turn it on in Deck on the other Mac too.

LAN sharing is off by default. Your Mac appears to others under **Device Name**, which is your Mac's name unless you change it. A new name takes effect the next time you turn LAN sharing off and on.

**This Mac** shows your Mac's IP address, with a **Copy IP Address** button.

## Connect to another Mac

1. Open **Settings › LAN** on both Macs.
2. In **Discovered Devices**, find the other Mac. Click **Search Again** in **Connected Devices** if it is missing.
3. Click **Connect**.
4. On the other Mac, click **Accept** in the **Connection Request** window.

The request is rejected automatically after 30 seconds. If it is rejected, the button shows **Rejected, retry in** a short time before you can try again.

After you accept, Deck remembers the device under **Remembered devices**. Remembered devices connect automatically from then on, without a request. Click **Forget This Device** to remove one.

## Security verification

If either Mac has Biometric Protection turned on, Deck asks for a 6-digit code before the first transfer. See [Privacy and security](privacy.md).

1. Start sending an item to the other Mac.
2. On the receiving Mac, a **Security Verification** window shows a 6-digit code. The code refreshes every 20 seconds.
3. On the sending Mac, type the code in the window that asks for the code shown on the other Mac, then click **Verify**.

The verification times out after 60 seconds. Once verified, the transfer is encrypted. You enter a new code each time the Macs reconnect.

When neither Mac has Biometric Protection on, no code is needed.

## Send an item

1. Right-click an item.
2. Choose **Send to**, then the device.

Text, rich text, code, links, colors, images, files, and folders can be sent. The item keeps its tag and its timestamp.

The **Send to** menu appears only while LAN sharing is on. If no device is connected, it shows **No devices available** and **Go to Settings to add device**.

## Send a group

1. Right-click the group's chip.
2. Choose **Shared Group**, then the device.

Over automatic connections, the group arrives with its name, color, and items. Over a direct IP connection, the items are sent one by one.

## Receive items

Items from a connected Mac go straight into your history. Received files are saved in a `LANReceived` folder next to your history data, and Deck deletes them after 30 days. Deleting an item also deletes its received files.

## Connect by IP address

Use this when automatic discovery does not find the other Mac, for example on a VPN or a restricted network. Deck shows a **VPN Connected** notice in that case.

1. Turn on **Enable LAN Sharing** on both Macs.
2. On one Mac, open **Settings › LAN**.
3. Under **Add Device Manually**, enter the other Mac's IPv4 address in **IP Address**, such as `192.168.1.100`.
4. Optionally enter a **Device Name**.
5. Click **Add Device**.

The device appears under **Direct IP Connection Devices**. Use **Reconnect** if it drops, or **Delete** to remove it.

Deck listens on TCP port `51234`. If that port is busy, it uses `51235`, `51236`, or `51237`. If a firewall sits between the Macs, allow these four ports.

When you receive an item over a direct connection and Biometric Protection is off, a **Content received** window asks you to **Receive** or **Reject** it.

### Pairing keys

If Biometric Protection is on, a direct connection needs a pairing key instead.

1. In the **Device Pairing** window, copy **Your pairing key** and send it to the other person.
2. Paste their key into **Peer's Pairing Key**.
3. Click **Pair**.

Both Macs must enter each other's key. You can change a key later from the device's **Pairing Key** action.
