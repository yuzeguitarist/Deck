# Tutela

### New

- **Sync with devices nearby**  
  Settings › Sync keeps the history and the tags of your Macs the same over the local network or Bluetooth, without the internet. Add a device by scanning its QR code. Everything is end-to-end encrypted. Sync replaces iOS Sync, which worked through the Shortcuts app.

### Improved

- **Much less memory**  
  Deck uses far less memory in the background and while you scroll through many images. Recognizing text in images no longer adds to it.

- **Smoother scrolling**  
  Scrolling the horizontal panel takes a fraction of the processing power it did before.

- **Longer battery life**  
  While nothing happens, Deck wakes the processor far less often. The menu bar icon and the panel animate at a fraction of the cost.

- **Updates behind a VPN**  
  Deck finds updates even when its update server can't be reached, for example from behind some VPNs.

- **Safer updates and plugins**  
  Deck verifies updates before installing them and runs script plugins in a macOS sandbox.

### Changed

- **LAN Sharing requires Deck 1.4.8 on both Macs**  
  Update both Macs before sharing. Pair nearby devices again so the new protocol can verify their identities and protect transfers.

### Fixed

- **Energy use after closing the panel**  
  Fixes an issue where Deck kept using the processor after the panel was closed while scrolling.

- **Stopping a response**  
  Fixes an issue where a response might continue if you stopped it right after sending a message, and a chat deleted at that moment might come back.

- **AI memory**  
  Fixes an issue where saved memories and work notes might be lost when Deck couldn’t access the keychain.

- **Templates and backup recovery**  
  Deck upgrades existing templates for Security Mode and preserves the previous database and attachments when restoring a backup.

- **Clipboard privacy and recording**  
  Privacy filters apply to the correct copy, and a later copy no longer discards an item that Deck has already captured.

- **Orbit actions in Security Mode**  
  Orbit requires authentication to access protected history. A request that has expired cannot start a deletion or clipboard write. If an older Orbit version hides a card after a timeout, refresh Orbit or check the item in Deck.
