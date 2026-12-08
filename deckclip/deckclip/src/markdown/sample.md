# 部署 Deck 到新 Mac

一段**普通**的正文，里面有 `inline code`、[一个链接](https://deckclip.app/docs) 和 *斜体*。This paragraph mixes languages and is long enough to wrap at every width the tests use, 包括中文标点，也要好好断行。

## Steps

1. Install the app
   - download the disk image
   - drag it to Applications, and accept that a long nested item wraps under its own text
2. 打开「设置 › 命令行」
3. Run the check:

   ```sh
   deckclip health --json | jq '.ok'   # prints true
   ```

- [x] signed
- [ ] notarized

> Quoted text with `code` that also needs more than one row in narrow terminals.
>
> Second paragraph.

| Command | What it does | Exit |
|:--------|:------------:|-----:|
| `deckclip read` | prints the newest clip | 0 |
| `deckclip -p "…"` | 一次性提问，适合脚本 | 0–5 |

```rust
fn main() {
    let answer = 42; // a comment
    println!("{answer}");
}
```

https://example.com/a/very/long/address/without/any/place/to/break?query=with&more=parameters

---

最后一段。
