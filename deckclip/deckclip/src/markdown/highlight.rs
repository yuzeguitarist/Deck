//! Colours for code: comments, strings, numbers and keywords of the languages people paste most.
//! A language Deck does not know is left plain.

use crate::term::{Color, Line, Style};

const KEYWORD: Style = Style::color(Color::Magenta);
const STRING: Style = Style::color(Color::Green);
const NUMBER: Style = Style::color(Color::Yellow);
const NAME: Style = Style::color(Color::Cyan);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Language {
    Known(&'static Syntax),
    Diff,
    Unknown,
}

#[derive(PartialEq, Eq, Debug)]
pub struct Syntax {
    names: &'static [&'static str],
    line_comments: &'static [&'static str],
    block_comment: Option<(&'static str, &'static str)>,
    quotes: &'static [&'static str],
    keywords: &'static [&'static str],
    /// Upper and lower case of keywords are the same.
    any_case: bool,
    /// A string before a colon is a name.
    has_keys: bool,
    /// `$name` is a variable.
    has_dollars: bool,
}

const PLAIN: Syntax = Syntax {
    names: &[],
    line_comments: &["//"],
    block_comment: Some(("/*", "*/")),
    quotes: &["\"", "'"],
    keywords: &[],
    any_case: false,
    has_keys: false,
    has_dollars: false,
};

static SYNTAXES: &[Syntax] = &[
    Syntax {
        names: &["swift"],
        quotes: &["\"\"\"", "\""],
        keywords: &[
            "Self",
            "actor",
            "any",
            "as",
            "associatedtype",
            "async",
            "await",
            "break",
            "case",
            "catch",
            "class",
            "continue",
            "default",
            "defer",
            "deinit",
            "do",
            "else",
            "enum",
            "extension",
            "false",
            "fileprivate",
            "final",
            "for",
            "func",
            "guard",
            "if",
            "import",
            "in",
            "init",
            "inout",
            "internal",
            "is",
            "lazy",
            "let",
            "mutating",
            "nil",
            "nonisolated",
            "open",
            "override",
            "private",
            "protocol",
            "public",
            "repeat",
            "return",
            "self",
            "some",
            "static",
            "struct",
            "subscript",
            "super",
            "switch",
            "throw",
            "throws",
            "true",
            "try",
            "typealias",
            "var",
            "weak",
            "where",
            "while",
        ],
        ..PLAIN
    },
    Syntax {
        names: &["rust", "rs"],
        quotes: &["\""],
        keywords: &[
            "Self", "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
            "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match",
            "mod", "move", "mut", "pub", "ref", "return", "self", "static", "struct", "super",
            "trait", "true", "type", "unsafe", "use", "where", "while",
        ],
        ..PLAIN
    },
    Syntax {
        names: &["js", "javascript", "jsx", "ts", "typescript", "tsx", "mjs"],
        quotes: &["\"", "'", "`"],
        keywords: &[
            "abstract",
            "as",
            "async",
            "await",
            "break",
            "case",
            "catch",
            "class",
            "const",
            "continue",
            "default",
            "delete",
            "do",
            "else",
            "enum",
            "export",
            "extends",
            "false",
            "finally",
            "for",
            "from",
            "function",
            "if",
            "implements",
            "import",
            "in",
            "instanceof",
            "interface",
            "let",
            "new",
            "null",
            "of",
            "private",
            "public",
            "readonly",
            "return",
            "static",
            "super",
            "switch",
            "this",
            "throw",
            "true",
            "try",
            "type",
            "typeof",
            "undefined",
            "var",
            "void",
            "while",
            "yield",
        ],
        ..PLAIN
    },
    Syntax {
        names: &["python", "py"],
        line_comments: &["#"],
        block_comment: None,
        quotes: &["\"\"\"", "'''", "\"", "'"],
        keywords: &[
            "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
            "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
            "if", "import", "in", "is", "lambda", "match", "nonlocal", "not", "or", "pass",
            "raise", "return", "self", "try", "while", "with", "yield",
        ],
        ..PLAIN
    },
    Syntax {
        names: &["sh", "bash", "zsh", "shell", "fish", "console"],
        line_comments: &["#"],
        block_comment: None,
        keywords: &[
            "case", "do", "done", "elif", "else", "end", "esac", "export", "fi", "for", "function",
            "if", "in", "local", "return", "set", "then", "until", "while",
        ],
        has_dollars: true,
        ..PLAIN
    },
    Syntax {
        names: &["go"],
        quotes: &["\"", "`", "'"],
        keywords: &[
            "break",
            "case",
            "chan",
            "const",
            "continue",
            "default",
            "defer",
            "else",
            "false",
            "for",
            "func",
            "go",
            "if",
            "import",
            "interface",
            "map",
            "nil",
            "package",
            "range",
            "return",
            "select",
            "struct",
            "switch",
            "true",
            "type",
            "var",
        ],
        ..PLAIN
    },
    Syntax {
        names: &[
            "c",
            "cpp",
            "c++",
            "h",
            "objc",
            "objective-c",
            "java",
            "kotlin",
            "kt",
            "cs",
            "csharp",
            "dart",
        ],
        keywords: &[
            "auto",
            "bool",
            "break",
            "case",
            "catch",
            "char",
            "class",
            "const",
            "continue",
            "default",
            "do",
            "double",
            "else",
            "enum",
            "extends",
            "extern",
            "false",
            "final",
            "float",
            "for",
            "fun",
            "if",
            "implements",
            "import",
            "int",
            "interface",
            "long",
            "namespace",
            "new",
            "null",
            "nullptr",
            "override",
            "package",
            "private",
            "protected",
            "public",
            "return",
            "short",
            "static",
            "struct",
            "super",
            "switch",
            "template",
            "this",
            "throw",
            "true",
            "try",
            "typedef",
            "typename",
            "unsigned",
            "using",
            "val",
            "var",
            "virtual",
            "void",
            "while",
        ],
        ..PLAIN
    },
    Syntax {
        names: &["json", "jsonc", "json5", "yaml", "yml", "toml"],
        line_comments: &["//", "#"],
        keywords: &["false", "null", "true"],
        has_keys: true,
        ..PLAIN
    },
    Syntax {
        names: &["sql", "sqlite", "postgres", "mysql"],
        line_comments: &["--"],
        keywords: &[
            "and", "as", "asc", "by", "case", "create", "delete", "desc", "distinct", "drop",
            "else", "end", "exists", "from", "group", "having", "in", "index", "inner", "insert",
            "into", "is", "join", "key", "left", "like", "limit", "not", "null", "on", "or",
            "order", "outer", "primary", "right", "select", "set", "table", "then", "union",
            "update", "values", "when", "where", "with",
        ],
        any_case: true,
        ..PLAIN
    },
    Syntax {
        names: &["html", "xml", "svg", "vue"],
        line_comments: &[],
        block_comment: Some(("<!--", "-->")),
        ..PLAIN
    },
    Syntax {
        names: &["css", "scss", "less"],
        line_comments: &[],
        ..PLAIN
    },
    Syntax {
        names: &["ruby", "rb"],
        line_comments: &["#"],
        block_comment: None,
        keywords: &[
            "begin", "case", "class", "def", "do", "else", "elsif", "end", "ensure", "false", "if",
            "in", "module", "nil", "not", "or", "require", "rescue", "return", "self", "then",
            "true", "unless", "until", "when", "while", "yield",
        ],
        ..PLAIN
    },
];

impl Language {
    /// The language a code block names after its fence.
    pub fn named(info: &str) -> Self {
        let name = info
            .split(|c: char| c.is_whitespace() || c == ',' || c == '{')
            .next()
            .unwrap_or_default()
            .to_lowercase();
        if name == "diff" || name == "patch" {
            return Language::Diff;
        }
        SYNTAXES
            .iter()
            .find(|syntax| syntax.names.contains(&name.as_str()))
            .map_or(Language::Unknown, Language::Known)
    }
}

pub fn highlight(language: Language, code: &str) -> Vec<Line> {
    match language {
        Language::Unknown => code.split('\n').map(Line::from).collect(),
        Language::Diff => code.split('\n').map(diff_line).collect(),
        Language::Known(syntax) => Highlighter::new(syntax).run(code),
    }
}

fn diff_line(line: &str) -> Line {
    let style = match line.as_bytes().first() {
        Some(b'+') => STRING,
        Some(b'-') => Style::color(Color::Red),
        Some(b'@') => NAME,
        _ => Style::PLAIN,
    };
    Line::styled(line, style)
}

struct Highlighter {
    syntax: &'static Syntax,
    lines: Vec<Line>,
}

impl Highlighter {
    fn new(syntax: &'static Syntax) -> Self {
        Self {
            syntax,
            lines: vec![Line::new()],
        }
    }

    fn run(mut self, code: &str) -> Vec<Line> {
        let syntax = self.syntax;
        let mut rest = code;
        let mut previous = ' ';
        while !rest.is_empty() {
            let b0 = rest.as_bytes()[0];
            let starts_word = !previous.is_alphanumeric() && previous != '_';
            let (length, style) = if let Some(comment) = self.comment(rest, previous) {
                (comment, Style::DIM)
            } else if let Some(quote) = syntax.quotes.iter().find(|quote| rest.starts_with(**quote))
            {
                let length = string_length(rest, quote);
                let is_key = syntax.has_keys && rest[length..].trim_start().starts_with(':');
                (length, if is_key { NAME } else { STRING })
            } else if syntax.has_dollars && b0 == b'$' {
                let name = word_length(&rest[1..]);
                (1 + name, if name > 0 { NAME } else { Style::PLAIN })
            } else if b0.is_ascii_digit() && starts_word {
                let bytes = rest.as_bytes();
                let mut end = 1;
                while end < bytes.len() {
                    let b = bytes[end];
                    if b.is_ascii_alphanumeric() || b == b'.' || b == b'_' {
                        end += 1;
                    } else {
                        break;
                    }
                }
                (end, NUMBER)
            } else if b0.is_ascii_alphabetic()
                || b0 == b'_'
                || (b0 >= 0x80 && rest.chars().next().is_some_and(char::is_alphabetic))
            {
                let length = word_length(rest);
                let word = &rest[..length];
                let is_keyword = is_keyword(syntax, word);
                let is_key = syntax.has_keys
                    && rest[length..].starts_with([':', ' ', '='])
                    && rest[length..].trim_start().starts_with([':', '=']);
                (
                    length,
                    if is_keyword {
                        KEYWORD
                    } else if is_key {
                        NAME
                    } else {
                        Style::PLAIN
                    },
                )
            } else {
                let len = if b0 < 0x80 {
                    1
                } else {
                    rest.chars().next().map_or(1, char::len_utf8)
                };
                (len, Style::PLAIN)
            };
            let (piece, after) = rest.split_at(length);
            self.add(piece, style);
            let last_b = piece.as_bytes()[piece.len() - 1];
            previous = if last_b < 0x80 {
                last_b as char
            } else {
                piece.chars().last().unwrap_or(' ')
            };
            rest = after;
        }
        self.lines
    }

    fn comment(&self, rest: &str, previous: char) -> Option<usize> {
        if let Some((open, close)) = self.syntax.block_comment {
            if let Some(body) = rest.strip_prefix(open) {
                let end = body.find(close).map(|at| open.len() + at + close.len());
                return Some(end.unwrap_or(rest.len()));
            }
        }
        // In addresses and shell words the same characters are no comment.
        let allowed = previous.is_whitespace() || (previous != ':' && rest.starts_with("//"));
        let is_comment = self
            .syntax
            .line_comments
            .iter()
            .any(|mark| rest.starts_with(mark));
        (is_comment && allowed).then(|| rest.find('\n').unwrap_or(rest.len()))
    }

    fn add(&mut self, text: &str, style: Style) {
        for (index, part) in text.split('\n').enumerate() {
            if index > 0 {
                self.lines.push(Line::new());
            }
            if let Some(line) = self.lines.last_mut() {
                line.push(part, style);
            }
        }
    }
}

#[inline]
fn is_keyword(syntax: &Syntax, word: &str) -> bool {
    if syntax.keywords.is_empty() {
        return false;
    }
    if !syntax.any_case {
        return syntax.keywords.binary_search(&word).is_ok();
    }
    let bytes = word.as_bytes();
    if bytes.len() <= 16 {
        let mut lower = [0u8; 16];
        for (dst, &b) in lower[..bytes.len()].iter_mut().zip(bytes) {
            *dst = b.to_ascii_lowercase();
        }
        if let Ok(lower_str) = std::str::from_utf8(&lower[..bytes.len()]) {
            return syntax.keywords.binary_search(&lower_str).is_ok();
        }
    }
    syntax
        .keywords
        .iter()
        .any(|keyword| keyword.eq_ignore_ascii_case(word))
}

fn word_length(text: &str) -> usize {
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_alphanumeric() || b == b'_' {
            i += 1;
        } else if b < 0x80 {
            return i;
        } else {
            return i + text[i..]
                .find(|c: char| !c.is_alphanumeric() && c != '_')
                .unwrap_or(text.len() - i);
        }
    }
    bytes.len()
}

/// The length of the string `text` starts with. Only strings with a long quote go past a line's end.
fn string_length(text: &str, quote: &str) -> usize {
    let spans_lines = quote.len() > 1 || quote == "`";
    let bytes = text.as_bytes();
    let qbytes = quote.as_bytes();
    let q0 = qbytes[0];
    let mut i = qbytes.len();
    let mut escaped = false;
    while i < bytes.len() {
        let b = bytes[i];
        if escaped {
            escaped = false;
            // Skip entire UTF-8 scalar after backslash so multi-byte chars aren't split.
            if b >= 0x80 {
                i += text[i..].chars().next().map_or(1, char::len_utf8);
                continue;
            }
        } else if b == b'\\' {
            escaped = true;
        } else if b == b'\n' && !spans_lines {
            return i;
        } else if b == q0 && bytes[i..].starts_with(qbytes) {
            return i + qbytes.len();
        }
        i += 1;
    }
    text.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spans(language: &str, code: &str) -> Vec<(String, Style)> {
        highlight(Language::named(language), code)
            .into_iter()
            .flat_map(|line| line.spans)
            .map(|span| (span.text, span.style))
            .collect()
    }

    fn style_of(language: &str, code: &str, text: &str) -> Style {
        let found = spans(language, code);
        found
            .iter()
            .find(|(part, _)| part == text)
            .unwrap_or_else(|| panic!("{text:?} in {found:?}"))
            .1
    }

    #[test]
    fn code_is_never_changed() {
        let code = "func a() { \"s\\\"t\" /* b\nc */ }\n\n  // end 'x";
        for language in [
            "swift", "python", "sh", "json", "sql", "html", "diff", "nothing",
        ] {
            let shown: Vec<String> = highlight(Language::named(language), code)
                .iter()
                .map(Line::text)
                .collect();
            assert_eq!(shown.join("\n"), code, "{language}");
        }
    }

    #[test]
    fn the_parts_of_code_are_told_apart() {
        let code = "let name = \"Deck\" // 42\nreturn 42";
        assert_eq!(style_of("swift", code, "let"), KEYWORD);
        assert_eq!(style_of("swift", code, "\"Deck\""), STRING);
        assert_eq!(style_of("swift", code, "// 42"), Style::DIM);
        assert_eq!(style_of("swift", code, "42"), NUMBER);
    }

    #[test]
    fn addresses_are_no_comments() {
        assert!(spans("js", "a(\"x\") https://deckclip.app b")
            .iter()
            .all(|(_, style)| *style != Style::DIM));
        assert!(spans("sh", "echo a#b $HOME").contains(&("$HOME".into(), NAME)));
    }

    #[test]
    fn keys_and_values_differ_in_json() {
        let code = "{\"name\": \"Deck\", \"ok\": true}";
        assert_eq!(style_of("json", code, "\"name\""), NAME);
        assert_eq!(style_of("json", code, "\"Deck\""), STRING);
        assert_eq!(style_of("json", code, "true"), KEYWORD);
    }

    #[test]
    fn changed_lines_of_a_diff_are_coloured() {
        let code = "@@ -1 +1 @@\n-old\n+new";
        assert_eq!(style_of("diff", code, "+new"), STRING);
        assert_eq!(style_of("diff", code, "-old"), Style::color(Color::Red));
    }

    #[test]
    fn keyword_tables_are_sorted_for_binary_search() {
        for syntax in SYNTAXES {
            for pair in syntax.keywords.windows(2) {
                assert!(
                    pair[0] < pair[1],
                    "unsorted keywords in {:?}: {:?} >= {:?}",
                    syntax.names,
                    pair[0],
                    pair[1]
                );
            }
        }
    }
}
