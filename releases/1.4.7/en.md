# Concordia

### New

- **A new AI chat window**  
  ⌥⇧Space brings up a bar that grows into a conversation with your first message, in Liquid Glass on macOS 26 and later. Drag it anywhere, change its size, and paste an answer right into the app you came from.

- **Deck in the terminal**  
  `deckclip` is rebuilt and shares accounts, models, permissions and chats with the app. Type @ to mention something you copied and ! to run a command.

- **Your AI plan, in Deck**  
  Connect the Claude, ChatGPT, Cursor or Gemini plan you already pay for. Anthropic, OpenAI and OpenRouter keys and models on your Mac work as before, and every model list comes from the provider itself.

- **Scripts and pipes**  
  `deckclip -p` answers once and exits: `git diff | deckclip -p "Write a commit message"`. Answers can be written in the background or come as JSON, and the exit code says what went wrong.

- **Your history in the terminal**  
  List, search, pick, copy, tag, watch and convert what you copied, in a pipe or with the arrow keys.

- **The AI does more**  
  It reads whole items, sorts them with tags and titles, fills the paste queue, uses your templates and Deck's text transforms, and deletes several items at once.

- **Attachments**  
  Paste or drop files, PDF and Word documents, pictures and long texts into a chat. Models that can see get the picture itself, the others the text in it.

- **Plan usage**  
  A ring next to Claude, ChatGPT and Gemini accounts shows how much of the plan is used. Click it for each limit and its reset time.

- **A new settings window**  
  Every page is redesigned on one set of rows, menus and controls, with Liquid Glass on macOS 26 and later.

- **Script plugins on deckclip.app**  
  Browse and install plugins at deckclip.app/plugins. Publish in Deck's plugin settings sends yours there.

### Improved

- **Fewer questions**  
  The AI asks only before what cannot be undone. Change that in Settings › AI Assistant › Permissions.

- **Long chats**  
  When a chat nears what the model can read, Deck sums up its earlier part and keeps the newest messages word for word. What you asked for and what was found stays.

- **Smoother long answers**  
  The chat window no longer stutters while a long answer is written.

- **A safer line to deckclip**  
  Deck and deckclip check each other before anything is sent, with a key that is new at every launch, and sign every message.

- **Clearer menus and popups**  
  Menus in settings, the list of search rules, the cursor assistant and the paste queue are clear Liquid Glass, and their text is easy to read over anything.

- **Clearer cards**  
  Cards stand out from the glass panel on macOS 26 and later.

- **A smoother panel**  
  Deck does less work when the panel opens, filters or searches. Switching filters no longer stalls when the history holds very long texts.

- **Better text transforms**  
  Formatting JSON keeps the order of keys and the way numbers are written. Base64 decoding takes URL-safe text, missing padding and wrapped lines. Sorting lines ignores case and accents.

- **Context Aware knows more apps**  
  Browsers, developer tools and system apps have presets for the content they are used with.

### Fixed

- **Strip Markdown on long texts**  
  The script no longer runs out of time.
