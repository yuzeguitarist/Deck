# Continuus

### Improved

- **Nearby sync and iCloud** — New copies start syncing sooner. When a connection drops, Deck can resume from verified chunks of the original. On constrained networks, iCloud recovery runs in smaller batches and picks up where it left off.
- **Source apps in history** — Synced items can now show the original app’s icon without sharing its local path. When the source app is unknown, Deck shows which platform the copy came from.
- **Direct paste on macOS 27.3** — Deck explains when access to selected apps prevents direct paste. You can keep your current permissions and press ⌘V in the destination app.
- **Clipboard panel** — The first page is ready sooner when the panel opens, and the background now moves with the cards as the panel slides into view.

### Fixed

- **Shortcuts and scrolling** — Fixed missed double taps of Option or Command while another app was active, lost toggles during panel animations, and sudden reversals when scrolling diagonally through history (#289).
- **Sync and pairing** — Fixed cases where pending changes could be skipped after an interruption. Showing a pairing code with nearby sync off no longer reconnects existing devices, and removing an offline device clears its saved pairing.
- **Deck AI on iPhone** — The Mac respects local permissions, keeps the selected provider and model when the model list refreshes, and waits for attachments before sending the question.
- **AI chat on Mac** — Code blocks grow as replies arrive. Command output appears when expanded and keeps its line breaks when you reopen a conversation.
- **Diagnostic reports** — Removed private file paths and links from exported diagnostics and tightened what release builds write to logs.
