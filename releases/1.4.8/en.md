# Cōnfluēns

### New

- **iCloud sync and nearby sync**  
  In Settings › Sync, sync clipboard history and tags across your devices through end-to-end encrypted iCloud, or directly over the local network and Bluetooth without the internet. Add a device by scanning its QR code or pasting its pairing link. Encryption keys can be shared automatically via iCloud Keychain or paired directly; originals up to 2 GB sync in chunks, adapt to network conditions and Low Data Mode, and show remaining upload counts and size in Settings. Temporary and sensitive items stay on this Mac, as do local non-image files copied in Finder (such as PDFs and documents) and files received via LAN Sharing; images (including image files copied in Finder) and files received from other synced devices sync across devices. Sync replaces the Shortcuts-based iOS Sync.

- **Use Deck AI from iPhone**  
  Let a paired iPhone ask questions through this Mac’s AI accounts and models, and change permission mode or reasoning effort when allowed. Requests and replies are end-to-end encrypted, and deleting content asks for confirmation on iPhone first.

- **Paste Stack**  
  Turn on Paste Stack to automatically queue items as you copy them and paste them back in order, with a live floating HUD driven by 120Hz Core Animation transitions. Input Monitoring is now requested only when paste-queue shortcuts actually need it.

- **Multi-select, inline editing, and pinned panel** (#130 #190 #203)  
  Select multiple items with ⌘-click, ⇧-click, ⇧+Arrow keys, or ⌘A to batch-paste (Return), copy (⌘C), delete after confirmation (⌫), or queue in selection order (⌥Q). Press ⌥P or click the pin button to keep the panel open across Spaces while pasting into your last active app, and press Esc to return focus. Edit text items in place with ⌘E or the context menu (keeping position, tag, title, and scheduled deletion), open items in other apps with ⌘O or Open With, filter history by source app from the context menu, and select and copy text directly in image previews.

- **Paste recognized image text and background OCR backfill** (#204 #209)  
  Press ⇧Return to paste the text recognized in an image, recognizing it on the spot if needed. Existing and imported images without OCR text are now recognized automatically in the background, or on demand from Settings › General.

- **Combined search filters** (#248)  
  Combine keywords, source apps (including app aliases), and file formats in a single search, keeping exact phrases first and paging smoothly through filtered results across large histories.

### Improved

- **Lower memory footprint and isolated OCR worker**  
  Rebuilt the horizontal history strip in AppKit so only visible cards hold views, cached large-image thumbnails encrypted on disk, enabled `MallocSpaceEfficient` to return freed memory promptly, and added idle self-renewal when background memory grows. Image OCR now runs in an on-demand separate worker process that exits about 30 seconds after finishing—returning Vision model memory to macOS instead of keeping it resident in Deck’s main process, and keeping OCR crashes isolated from Deck.

- **Panel rendering, text clarity, and adaptive Liquid Glass**  
  Reworked card image surface ownership and deferred text flushing to eliminate stale thumbnails and initial blank-card flashes, restored crisp light-mode card typography, and increased dark-mode contrast in Settings. On macOS 26 in System appearance mode, the panel adapts its Liquid Glass appearance to the luminance behind the window without needing Screen Recording permission. Horizontal scrolling, menu bar animation, Paste Stack HUD transitions, and idle wakeups use far less CPU and energy.

- **Compact vertical rows, template editing, and shortcuts layout** (#171 #183 #188)  
  Added compact rows in the vertical panel, drag-out of images as files, editing and reordering phrases in Template Libraries, and a two-column panel shortcuts reference in Settings › Shortcuts using macOS’s standard modifier order.

- **Security hardening and LAN sharing protocol v3**  
  Updates now verify Ed25519 release signatures and Developer ID code signatures before installing, third-party plugin install links outside the official store show their source and ask for confirmation, ChatGPT sign-in callbacks accept localhost connections only, plugin runners use isolated identities, and the welcome guide links the license and privacy policy. LAN sharing moves to protocol v3 (incompatible with 1.4.7 and earlier): Multipeer sessions use transport encryption, and when Security Mode is enabled on either Mac, transfers additionally require mutual identity verification, verified session keys, and v3 payload encryption.

- **Updates behind a VPN**  
  Falls back to GitHub Releases when the update proxy server can’t be reached, such as from behind some VPNs.

### Fixed

- **Horizontal scroll wheel and energy use after closing the panel**  
  Fixes vertical trackpad and Magic Mouse scroll gestures being swallowed in the horizontal history strip, and fixes Deck continuing to use CPU after closing the panel while scrolling.

- **Missed clipboard captures, wake reconciliation, and Universal Clipboard** (#173)  
  Recovers missed clipboard updates and reconciles clipboard changes across display and system sleep, while avoiding automatic fetches of slow or unwanted Universal Clipboard (Handoff) data and still recording items once you paste them.

- **Duplicate extensions on dragged images** (#270)  
  Fixes an issue where dragging an image out of Deck appended a duplicate file extension.

- **Stopping AI responses and AI memory**  
  Fixes responses continuing to generate—and deleted chats reappearing—when stopped right after sending, fixes saved AI memories and work notes being lost when the Keychain can’t be accessed, and improves `deckclip` screen updates while waiting for messages to save.

- **Templates, backup restore, and Orbit in Security Mode**  
  Migrates templates to crash-recoverable atomic bundles while preserving existing metadata, preserves the pre-restore database and attachments during backup restore, ensures privacy filters match the right copy without dropping later items, and requires authentication for Orbit access in Security Mode while blocking timed-out mutations and reporting failed clipboard writes with revision numbers.

- **Paste Queue event taps and sync reliability**  
  Fixes Paste Queue event-tap recovery and consecutive chorded shortcut pastes, records delete entries when editing synced text so old copies don’t remain on other devices, hardens CloudKit change-token recovery, pruning, and SHA-256 original integrity verification, and removes a Bluetooth stream priority inversion.

- **Compact sidebar paging, paste delivery, and dark Settings icon**  
  Adapts initial compact sidebar page sizes to tall displays so scrolling loads smoothly from the first open, makes Return, right-click Paste, and ⇧Return OCR paste return focus and deliver reliably, and renders the dark appearance of the app icon in Settings › About.
