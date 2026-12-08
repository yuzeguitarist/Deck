# Cōnsonāns

### New

- **A new AI chat window** (#197)  
  Press ⌥⇧Space to open it. The redesigned window can be moved and resized freely, and responses can be pasted directly into the app you’re using. It uses Liquid Glass on macOS 26 and later.

- **A new terminal interface**  
  Run `deckclip` to chat with the AI in the terminal. Accounts, models and chats are shared with Deck. Type @ to mention a clipboard item and ! to run a command.

- **Clipboard history in the terminal**  
  Use `deckclip` to search, choose, copy and convert items, set tags, and print new items as they are copied.

- **AI in scripts**  
  `deckclip -p` prints the response and exits, for example `git diff | deckclip -p "Write a commit message"`.

- **Use the AI subscription you have**  
  In addition to ChatGPT, you can now connect Claude, Cursor and Gemini subscriptions, and use OpenRouter. A ring next to Claude, ChatGPT and Gemini accounts shows how much of the subscription is used.

- **Attachments and folders**  
  Add files, PDF and Word documents, images and folders to a chat. The AI can search and read the files in a folder, but not change them.

- **More the AI can do**  
  Organize tags and titles, set up the paste queue, and use templates and text transforms, even for many items at once.

- **A new settings window**  
  A clearer layout, and you can search for settings. It uses Liquid Glass on macOS 26 and later.

- **Plugin store**  
  Browse, install and publish script plugins at deckclip.app/plugins.

### Improved

- **Fewer questions**  
  By default, the AI asks only before actions that can’t be undone. You can change this in Settings › AI Assistant. If a chat contains private content, it also asks before opening an unknown address.

- **Other AI services**  
  OpenAI-compatible services now have an account of their own. You can use one beside the OpenAI API, without changing your OpenAI key and address.

- **A clearer interface** (#200)  
  Menus, popups and cards are easier to read over any background. Text on cards in the horizontal panel is larger.

- **Better performance**  
  Opening the panel, filtering and searching are smoother. Searching in Chinese is faster, and Deck uses less memory after the panel is closed.

- **Previews of long content**  
  Code with millions of characters appears immediately. Markdown previews support up to 1 million characters.

- **More reliable clipboard history**  
  If the search index is damaged, your history is no longer restored from an older backup.

- **Text transforms**  
  Formatting JSON keeps the order of keys and the way numbers are written. Base64 decoding supports more formats. Sorting lines ignores case and accents.

### Fixed

- **Mouse wheel** (#199 #213)  
  Fixes an issue in the horizontal panel where scrolling went in the opposite direction or moved only a short distance.

- **Large screenshots** (#206)  
  Fixes an issue where images from Snapzy and similar apps might not be saved to the history.

- **Excel cells** (#202)  
  Fixes an issue where cells from the history were pasted as an image. Cells copied after the update keep their original format.

- **Clean links** (#210)  
  Fixes an issue where useful parameters such as from were removed from links.

- **Cursor Assistant**  
  Fixes issues where the list didn’t appear next to the insertion point, including with multiple displays and in web and Electron apps. The list also has a new look.

- **Paste queue**  
  Fixes issues where the floating window didn’t show your custom Sequential Paste shortcut and couldn’t be moved.

- **Orbit**  
  Fixes an issue where Deck kept network port 53129 open when Orbit wasn’t running. The port is now open only while Orbit runs, and only to this Mac.

- **Survey card** (#211)  
  Fixes an issue where the card came back after it was removed.

- **Markdown previews**  
  Fixes an issue where Deck might stop responding while previewing some Markdown content.

- **Dragging text**  
  Fixes an issue where plain text dragged to the Finder might be saved as a JSON file.

- **LAN sharing**  
  Fixes an issue where connecting to an IP address might never finish.

- **Strip Markdown**  
  Fixes an issue where long text could time out.
