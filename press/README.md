# Press kit

Published at [deckclip.app/press](https://deckclip.app/press).

| Folder | Contents |
|---|---|
| `icon/` | App icon, light and dark, 1024 × 1024 PNG |
| `logo/` | Icon and name as PNG, name alone as SVG, for light and for dark backgrounds |
| `screenshots/` | Pictures of the app, JPEG at 2x |
| `previews/` | Smaller copies of the screenshots for the website |
| `sources/` | Painting and lettering that the pictures are made from |
| `scenes.json` | Size, backdrop, clips and state of each screenshot |

Everything except `sources/` and `scenes.json` is generated. Do not edit it by hand.

## Rendering

```sh
brew install webp jpeg-turbo
swift scripts/press-kit/render.swift
```

Needs macOS 26 or later, Xcode with Icon Composer, Rust, a Retina main display, an unlocked screen
and a network connection. Pass names from `scenes.json` to render only those screenshots.
The script also writes the pictures of the README in `photos/`: `Deck.webp`, `DeckView.webp`,
`ai-chat.webp` and `terminal.webp`.

- The panel and the chat window are the app's own, drawn by a Debug build
  (`Deck/App/Checks/PanelPicture.swift` and `ChatPicture.swift`) with an empty home folder and database. No
  clipboard history, preference or file of the Mac that renders it is read.
- deckclip runs in a pseudo terminal against that build (`TerminalPicture.swift`), which draws what it
  writes there.
- The icons are exported from `Deck/Resources/deck.icon`.
- Clips name their app by bundle identifier. All of them come with macOS or Xcode.
- The script fails when `icon/`, `logo/` and `screenshots/` together exceed 18 MB, the size
  that fits in an email after encoding.

`scripts/press-kit/outline.swift` writes the lettering in `sources/` from CueFlip Serif. It is
needed only when the words change.

## Rights

- The [Deck Trademark Policy](../legal/TRADEMARKS.md) sets out how Deck's name, icon and logo may be
  used. The press may use the files in `icon/`, `logo/` and `screenshots/` to report on Deck, as
  Section 2(d) of that policy describes.
- `sources/alaskan-coast-range.jpg` is
  [Alaskan Coast Range](https://americanart.si.edu/artwork/alaskan-coast-range-2058) by Albert
  Bierstadt, about 1889, Smithsonian American Art Museum. It is in the public domain.
- CueFlip Serif is proprietary. Its font files are not part of this repository.
