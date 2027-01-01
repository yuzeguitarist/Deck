# Ubīque

### Deck comes to iPhone and iPad

- **Your clipboard history, wherever you go**  
  Save, search, and use the text, links, images, and files you copy on iPhone and iPad, all in sync with your Mac. Clips are encrypted before they leave your device. Requires iOS 26 or iPadOS 26.  
  [Download Deck Clipboard on the App Store](https://apps.apple.com/app/deck-clipboard/id6846740208)

- **Copy on iPhone, paste on Mac**  
  When something you copied on iPhone reaches your Mac, press ⌘V in any app to paste it. The clipboard keeps what you copied last on any of your devices.

- **Deck keyboard**  
  Insert text from your history with a tap in any app on iPhone and iPad. The keyboard types English and Chinese and works completely offline.

- **Deck AI on iPhone**  
  Ask questions using the AI models set up on your Mac, and continue conversations you started on your Mac.

- **Connect your iPhone**  
  On your Mac, open Settings › Sync, click Show Code, then scan the code with your iPhone.

### New

- **Important items come first** (#57 #164 #168)  
  Items marked Important now stay at the front of your history and show a pin. The panel still opens with your newest copy selected, and ⌘1 through ⌘9 skip Important items.

- **Undo Deletion**  
  Press ⌘Z to bring back items you deleted. Press it again to go further back, until you close the panel.

- **Drag to a tag**  
  Drag a card onto a tag or Important to organize it. The card now follows the pointer.

- **Paste Stack previews** (#358)  
  Rest the pointer on an item in Paste Stack to see all of its text, code, or image, then scroll and zoom. The keyboard stays with the app you’re using.

- **Touch displays**  
  Use your fingers in the panel, Paste Stack, chat, and Settings on a touch display. Touch and hold a card or tag to open its menu.

- **Clipboard access for Smart Rules** (#337)  
  Scripts can write processed text to the clipboard, so ⌘V pastes the result. Allow clipboard writes in Settings › Script Plugins first.

### Improved

- **Selecting text in images** (#343 #344 #346)  
  Drag from anywhere in an image preview to select text, character by character in Chinese, Japanese, and Korean. Recognition always uses high accuracy and detects the language automatically. To correct images that were read wrong before, open Settings › General and click Recognize next to Images in History.

- **File and color previews**  
  Source code and text files appear with syntax highlighting, including file types macOS doesn’t recognize. Color previews list common formats, lighter and darker tones, and contrast. Click a value to copy it. Videos no longer play automatically.

- **Fewer permissions for shortcuts**  
  Double-tapping Option or Command to open the panel no longer needs any permission. On macOS 26 and earlier, all shortcuts need only Accessibility. Access takes effect right away, without reopening Deck.

- **Opening Deck again**  
  Opening Deck again from Finder or Spotlight now shows the panel.

- **A smoother panel**  
  The panel slides in with one continuous motion, and images appear in place without flickering. The vertical panel shows the icon of the source app, and text at its top and bottom is easier to read as you scroll.

- **Search filters**  
  A filter and its value now act as one unit in the search field. Skip it with the arrow keys, press Delete twice to remove it, or double-click to edit it.

- **Importing large backups**  
  Imports use far less memory. If an import is interrupted, your existing history stays as it was.

- **Analytics data**  
  If Share Analytics Data is on, reports now contain only daily summaries and no logs. Preview them in Settings › Privacy.

### Fixed

- **Repeated keychain requests** (#329)  
  After an update, macOS could ask for access to the encryption key again and again, and Deck couldn’t be used or quit if you declined.

- **Opening Deck after installing**  
  After an install or update with a tool such as Homebrew, macOS could block Deck from opening if it couldn’t reach Apple’s servers.

- **Copying in quick succession**  
  Some items weren’t saved when several were copied in a row from a menu, a script, or another app.

- **Syncing with iPhone**  
  An iPhone could appear connected while new items didn’t sync for a long time.

- **Encrypted history from earlier versions**  
  Some items could show as unreadable text in Security Mode after updating from Deck 1.1.9 or earlier. If items are still unreadable with Security Mode off, turn it on and then off again.

- **Scroll direction** (#338)  
  The horizontal panel could scroll against your system setting, including when using tools such as Mos.

- **Copying text from images** (#347 #349)  
  The new item didn’t always appear right away and could show the wrong source app.

- **Menus in previews** (#353)  
  Shortcut menus in previews could open behind the panel.

- **Paste Stack window** (#356)  
  Square gray edges could show at the rounded corners.

- **Changing the storage location**  
  Deck history already in the chosen folder could be replaced. Deck now asks whether to open it.

- **Smart Rules**  
  The example rules came back after you deleted all rules.

- **Cursor Assistant**  
  Text could be deleted by mistake when you switched to another text field.

- **Orbit**  
  Orbit and Deck could both open when they used the same key. Requires Orbit 1.9.

- **Other system languages**  
  Deck appeared in Simplified Chinese when the system used a language Deck doesn’t support yet, such as Spanish or Italian. It now appears in English.
