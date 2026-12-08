# Cōnsonāns

### New

- **A new AI chat window**  
  Press ⌥⇧Space to open it. Move and resize the window, and paste responses directly into other apps. It uses Liquid Glass on macOS 26 and later.

- **Use the AI subscription you have**  
  Connect a Claude, ChatGPT, Cursor or Gemini subscription. API keys for Anthropic, OpenAI and OpenRouter and local models are still supported.

- **Deck in the terminal**  
  The new `deckclip` shares accounts, models, permissions and chats with Deck. Type @ to mention a clipboard item and ! to run a command.

- **AI in scripts**  
  `deckclip -p` prints the response and exits, for example `git diff | deckclip -p "Write a commit message"`. It supports background responses, JSON output and exit codes.

- **Clipboard history in the terminal**  
  List, search, choose, copy and convert items, set tags, and print new items as they are copied.

- **Attachments and folders**  
  Add files, PDF and Word documents, images, long text and folders to a chat. The AI can search and read the files in a folder, but not change them.

- **More the AI can do**  
  Read full items, organize tags and titles, set up the paste queue, and use templates and text transforms. For many items, the AI can run a script that does it all at once.

- **Subscription usage**  
  A ring next to Claude, ChatGPT and Gemini accounts shows how much of the subscription is used. Select it to see each limit and its reset time.

- **A new settings window**  
  Every page is redesigned, with Liquid Glass on macOS 26 and later.

- **Plugin store**  
  Browse, install and publish script plugins at deckclip.app/plugins.

### Improved

- **Permissions**  
  By default, the AI asks only before actions that can’t be undone. You can change this in Settings › AI Assistant.

- **Private information**  
  If a chat contains private content, Deck asks before the AI opens an unknown address.

- **Long chats**  
  When a chat approaches the model’s context limit, Deck summarizes earlier messages and keeps the most recent ones.

- **A more secure command line**  
  Deck and `deckclip` verify each other and sign every message.

- **A clearer interface**  
  Menus, popups and cards are easier to read over any background.

- **Better performance**  
  Opening the panel, filtering, searching and long responses are smoother.

- **Text transforms**  
  Formatting JSON keeps the order of keys and the way numbers are written. Base64 decoding accepts URL-safe text, missing padding and line breaks. Sorting lines ignores case and accents.

- **Context Aware**  
  Adds built-in preferences for browsers, developer tools and system apps.

### Fixed

- **Strip Markdown**  
  Fixes an issue where long text could time out.
