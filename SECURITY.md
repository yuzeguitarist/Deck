# Deck Security Policy

Version 2.0. Effective 10 December 2026.

This policy explains how to report a security vulnerability in Deck, the Deck Services and the Website,
what rules apply to security research, and how Deck protects data. It is published by Yuze Pan (the
"**Licensor**").

## 1. Definitions

"**Deck**" means the Deck application for macOS and the DeckClip command-line tool and MCP server.

"**Deck Services**" means the online services that the Licensor operates for Deck and maintains in this
repository: the update service and the diagnostics service.

"**Official Build**" means a compiled version of Deck that the Licensor publishes through an Official
Channel, without any change.

"**Official Channel**" means a distribution channel that the Licensor operates or has designated as
official on <https://deckclip.app>, including the Website, the releases page of
<https://github.com/yuzeguitarist/Deck>, and Homebrew packages that install an Official Build from one
of those locations.

"**Website**" means the public pages at <https://deckclip.app> and the forms and the plugin catalog
offered there.

## 2. Supported versions

2.1 Security fixes are made in the latest Official Build and released in a new Official Build. Fixes
are not promised for earlier builds or for builds that anyone else compiled.

2.2 Reports about an earlier build are welcome when the problem may also affect the latest one.

## 3. Scope

3.1 This policy covers vulnerabilities in:

(a) Deck, including the software of the Licensor that an Official Build contains;

(b) the Deck Services;

(c) the Website and the services behind it that the Licensor operates; and

(d) the way Deck stores, encrypts, authenticates, syncs, shares, updates and runs plugins.

3.2 The following are outside this policy:

(a) services and platforms that the Licensor does not operate, including GitHub, Cloudflare, Vercel,
Apple iCloud, AI model providers and web search providers. If a weakness in one of them affects Deck,
you may report that effect here;

(b) plugins, scripts, MCP clients and other extensions that the Licensor did not write;

(c) vulnerabilities in components made by others that have no demonstrated effect on Deck, which
should go to their maintainers;

(d) denial of service, flooding and spam;

(e) social engineering, phishing and physical attacks; and

(f) output of automated scanners without a demonstrated effect on security.

## 4. Reporting a vulnerability

4.1 Report privately, through either of these channels:

(a) [GitHub's "Report a vulnerability" form](https://github.com/yuzeguitarist/Deck/security/advisories/new),
also found in the repository under **Security › Advisories › Report a vulnerability**; or

(b) e-mail to <security@deckclip.app>.

4.2 Do not report a vulnerability in a public issue, pull request or discussion, or through the
Website's feedback form, which creates a public issue.

4.3 Please include:

(a) the component, the version of Deck, the version of macOS and the type of processor;

(b) what the problem is, how to reproduce it, and what an attacker could do with it;

(c) a proof of concept or a suggested fix, if you have one; and

(d) whether and how you would like to be credited.

4.4 Remove passwords, keys, tokens, private files and personal information from logs, screenshots and
attachments before you send them.

## 5. What to expect

5.1 The Licensor aims to acknowledge a report within 48 hours, then assesses it, develops and tests a
fix according to its severity, and releases the fix in a new Official Build or deploys it to the
service or the Website concerned. These are aims, not commitments.

5.2 Do not disclose a vulnerability publicly before a fix is released or deployed. The Licensor will
agree a date for disclosure with you.

5.3 After that, the Licensor may describe the vulnerability publicly and, if you agree, credit you.

5.4 Nothing in this policy prevents you or the Licensor from making a report that the law requires or
protects.

## 6. Rules for research

When you look for vulnerabilities under this policy:

(a) test Deck on devices that you own or are allowed to use, with your own data;

(b) do not test the Deck Services or the Website in any way that goes beyond looking at how they
respond to your own ordinary requests with your own data, unless the Licensor has agreed in writing;

(c) do not access, change, copy or delete anyone else's data;

(d) do not disrupt, slow down or overload the Deck Services, the Website or anyone else's service;

(e) do not test services that the Licensor does not operate without their operators' permission;

(f) if you come across someone else's data, credentials or access, stop, tell <security@deckclip.app>
at once, and delete what you obtained unless the law requires you to keep it; and

(g) keep the details confidential as Section 5.2 requires.

## 7. Safe harbor

7.1 If you research and report in good faith and within Section 6, the Licensor treats your research as
permitted under the [Deck License](LICENSE.md), the
[Deck End User License Agreement](legal/EULA.md) and the [Website Terms of Use](legal/TERMS.md), to the
extent that those documents are the Licensor's to enforce, and will not bring a claim against you for
that research.

7.2 **This safe harbor covers only the Licensor's own rights and systems. The Licensor cannot give
permission on behalf of anyone else, including GitHub, Cloudflare, Vercel, Apple and AI model
providers, and cannot bind any authority or change any law. You are responsible for complying with the
law and with the terms of other people's services. This Section 7 does not limit a report or
cooperation that the law requires of the Licensor.**

## 8. No bounty

The Licensor offers no reward or other payment for reports.

## 9. How Deck protects data

9.1 **History.** Deck stores your clipboard history on your Mac, by default in
`~/Library/Application Support/Deck`, or in the storage folder that you choose. It does not encrypt the history unless you turn on Biometric
Protection, which is off by default. With Biometric Protection on:

(a) Deck encrypts the content of history items, saved template payloads, the files in the `Blobs` folder and, in versions of Deck
that offer sync, the document bodies of the local sync copy with AES-GCM and a 256-bit key kept in the
macOS Keychain. When you switch Biometric Protection on or off, Deck removes prior automatic backups and
organization snapshots created in the previous mode; and

(b) Deck asks macOS to authenticate you with Touch ID, or with your password where biometrics are not
available, before it opens the panel and before other protected operations. After a successful check it
does not ask again for five minutes, unless you set it to ask every time.

Deck encrypts the memories and notes of its AI features separately, with another key in the Keychain.

9.2 **What Deck does not encrypt.** Even with Biometric Protection on, Deck does not encrypt:

(a) some details of each history item: its type, its time, its size, an identifier derived from its
content, its tag, the location of its file and the location of the app that it came from;

(b) files received from other devices, which are kept as they came, as files copied in Finder are: those
of sync, in versions of Deck that offer it, in the `Received` folder of the storage folder, and those of
LAN sharing in its `LANReceived` folder, which Deck clears after about 30 days;

(c) AI conversations, logs (which Deck clears after about seven days), installed plugins, downloaded
updates, settings and exports that you make. ChatGPT sign-in tokens are stored in the macOS Keychain
(falling back to an owner-only file only if Keychain storage is unavailable). Script plugins run inside
an App-Sandboxed helper process (`DeckPluginRunner`) without direct filesystem or network access; any
HTTP requests a user-approved plugin makes are proxied by Deck with private-network blocking.

FileVault protects all of these at rest on a volume where it is turned on.

9.3 **Sharing.**

(a) Starting in Deck 1.4.8, LAN sharing uses an end-to-end authenticated and encrypted protocol (v3)
that is incompatible with 1.4.7 and earlier. When you connect over LAN by entering an address, both
devices mutually authenticate with a pre-shared key and encrypt all transferred items, metadata and
file archives with per-session directional AES-GCM keys.

(b) For devices discovered on the local network, macOS encrypts the underlying transport and Deck
additionally pins each peer's Ed25519 identity key, verifies pairing with ephemeral X25519 key
agreement and a short-lived one-time code, and encrypts transferred items, search text, group metadata
and file archives in an application-layer AES-GCM envelope.

(c) AI features, link previews, sync (in versions of Deck that offer it), plugins that you allowed to
use the network, and MCP clients can send data from your Mac, as the [Privacy Policy](legal/PRIVACY.md)
describes.

9.4 No independent security audit of Deck has been published.

## 10. Advice for users

10.1 Get Deck only from an Official Channel: <https://deckclip.app>, the
[releases page](https://github.com/yuzeguitarist/Deck/releases) or Homebrew
(`brew install --cask yuzeguitarist-deck`).

10.2 To check a downloaded disk image, compare its SHA-256 checksum with the `SHA256SUMS` file of the
same release. Official releases also publish an Ed25519 signature (`Deck.dmg.sig`) verified by Deck's
built-in updater alongside Apple Developer ID Team ID and Bundle ID pinning. With its default settings,
macOS also checks the Developer ID signature and the notarization when you first open a downloaded app.

10.3 Keep Deck up to date.

10.4 Turn on FileVault. Turn on Biometric Protection if your history may contain sensitive data. Add
password managers and other sensitive apps to Ignored Apps. Do not use Deck as a password manager.

10.5 Give Deck, AI tools, MCP clients and plugins only the permissions that they need, and install only
plugins that you trust.

## 11. General

11.1 This policy creates no warranty and no obligation to fix a defect or to maintain Deck. It does not
change the Deck License, the Deck End User License Agreement or the Website Terms of Use. A patch that
you send for inclusion in the repository is a contribution under the
[Contributor License Agreement](legal/CLA.md).

11.2 The [Privacy Policy](legal/PRIVACY.md) applies to personal information in a report.

11.3 The Licensor may change this policy by publishing a new version in the repository.

11.4 This policy is written in English. If a translation differs from the English text, the English
text applies to the extent permitted by applicable law.

11.5 Security reports: <security@deckclip.app>. Legal questions: <legal@deckclip.app>.
