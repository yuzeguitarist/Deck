# Third-Party Notices

Deck includes or depends on the following components. Each is licensed under its own
terms, which the Deck License does not change.

| Component | Where | License |
|---|---|---|
| [sqlite-vec](https://github.com/asg017/sqlite-vec) by Alex Garcia | [`sqlite-vec.c`](Deck/ThirdParty/sqlite-vec/sqlite-vec.c), [`sqlite-vec.h`](Deck/ThirdParty/sqlite-vec/sqlite-vec.h) (modified: NEON kernels enabled on arm64; used under the MIT option, text below) | MIT OR Apache-2.0 |
| [SQLite.swift](https://github.com/stephencelis/SQLite.swift) by Stephen Celis | [SwiftPM dependency](Deck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) | MIT |
| Rust crates used by DeckClip | [`deckclip/Cargo.lock`](deckclip/Cargo.lock) | See each crate's license |

Trademarks of third parties appear only to identify their products: application
icons under `Deck/Resources/MigrationSourceIcons/` (CliperX, Flycut, Maccy, Paste,
PasteBar, PasteNow) and provider logos under `Deck/Resources/AIProviderIcon/`
(Anthropic, OpenAI, Ollama) belong to their respective owners.

## sqlite-vec license (MIT)

```text
MIT License

Copyright (c) 2024 Alex Garcia

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
