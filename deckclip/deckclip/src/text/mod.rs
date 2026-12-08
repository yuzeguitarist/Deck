//! Everything deckclip says. A text has to be given in every language Deck speaks, or it does not
//! compile.

pub mod accounts;
pub mod app;
pub mod chat;
pub mod clips;
pub mod help;
pub mod home;
pub mod mcp;

use std::fmt::{self, Display};
use std::sync::OnceLock;

use deckclip_core::config::app_support_dir;

pub struct Text {
    pub en: &'static str,
    /// Simplified Chinese.
    pub zh: &'static str,
    /// Traditional Chinese.
    pub tw: &'static str,
    pub ja: &'static str,
    pub ko: &'static str,
    pub de: &'static str,
    pub fr: &'static str,
}

/// Defines texts as constants. In tests `ALL` names them all.
macro_rules! texts {
    ($($name:ident { $($language:ident: $text:expr),* $(,)? })*) => {
        $(pub static $name: $crate::text::Text = $crate::text::Text { $($language: $text),* };)*

        #[cfg(test)]
        pub static ALL: &[(&str, &$crate::text::Text)] = &[$((stringify!($name), &$name)),*];
    };
}
pub(crate) use texts;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Language {
    English,
    Chinese,
    TraditionalChinese,
    Japanese,
    Korean,
    German,
    French,
}

impl Language {
    /// The language a locale like `zh-Hant-TW` or `de_DE.UTF-8` is in, if Deck speaks it.
    fn of_locale(locale: &str) -> Option<Self> {
        let locale = locale.trim().to_lowercase().replace('_', "-");
        let is = |starts: &[&str]| starts.iter().any(|start| locale.starts_with(start));
        if is(&["zh-hant", "zh-tw", "zh-hk", "zh-mo"]) {
            Some(Self::TraditionalChinese)
        } else if is(&["zh"]) {
            Some(Self::Chinese)
        } else if is(&["en"]) {
            Some(Self::English)
        } else if is(&["ja"]) {
            Some(Self::Japanese)
        } else if is(&["ko"]) {
            Some(Self::Korean)
        } else if is(&["de"]) {
            Some(Self::German)
        } else if is(&["fr"]) {
            Some(Self::French)
        } else {
            None
        }
    }

    /// `DECKCLIP_LANG`, else the language Deck is in, else the terminal's.
    pub fn current() -> Self {
        static CURRENT: OnceLock<Language> = OnceLock::new();
        *CURRENT.get_or_init(|| {
            let variable = |name: &str| std::env::var(name).ok();
            let of_deck =
                || std::fs::read_to_string(app_support_dir().join("deckclip_locale")).ok();
            variable("DECKCLIP_LANG")
                .or_else(of_deck)
                .and_then(|locale| Self::of_locale(&locale))
                .or_else(|| {
                    ["LC_ALL", "LC_MESSAGES", "LANG"]
                        .into_iter()
                        .filter_map(variable)
                        .find_map(|locale| Self::of_locale(&locale))
                })
                .unwrap_or(Self::English)
        })
    }
}

impl Text {
    pub fn get(&self) -> &'static str {
        self.in_language(Language::current())
    }

    fn in_language(&self, language: Language) -> &'static str {
        match language {
            Language::English => self.en,
            Language::Chinese => self.zh,
            Language::TraditionalChinese => self.tw,
            Language::Japanese => self.ja,
            Language::Korean => self.ko,
            Language::German => self.de,
            Language::French => self.fr,
        }
    }

    /// The text with `{0}`, `{1}` and so on replaced by `values`.
    pub fn fill(&self, values: &[&dyn Display]) -> String {
        let mut text = self.get().to_string();
        for (index, value) in values.iter().enumerate() {
            text = text.replace(&format!("{{{index}}}"), &value.to_string());
        }
        text
    }
}

impl Display for Text {
    fn fmt(&self, formatter: &mut fmt::Formatter) -> fmt::Result {
        formatter.write_str(self.get())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn locales_name_a_language() {
        for (locale, language) in [
            ("zh-Hans-CN", Some(Language::Chinese)),
            ("zh_TW.UTF-8", Some(Language::TraditionalChinese)),
            ("zh-Hant", Some(Language::TraditionalChinese)),
            ("en_GB.UTF-8", Some(Language::English)),
            ("de_DE", Some(Language::German)),
            ("C", None),
            ("", None),
        ] {
            assert_eq!(Language::of_locale(locale), language, "{locale}");
        }
    }

    /// A value left out in one language, or a sentence left in another, shows here.
    #[test]
    fn every_language_fills_in_the_same_values() {
        let places = |text: &str| {
            let mut found: Vec<char> = text
                .match_indices('{')
                .filter_map(|(at, _)| text[at + 1..].chars().next())
                .filter(char::is_ascii_digit)
                .collect();
            found.sort_unstable();
            found.dedup();
            found
        };
        for (name, text) in [
            accounts::ALL,
            app::ALL,
            chat::ALL,
            clips::ALL,
            help::ALL,
            home::ALL,
            mcp::ALL,
        ]
        .concat()
        {
            for other in [text.zh, text.tw, text.ja, text.ko, text.de, text.fr] {
                assert_eq!(places(other), places(text.en), "{name}: {other}");
                assert_eq!(other.trim().is_empty(), text.en.trim().is_empty(), "{name}");
            }
            let is_han = |c: char| ('\u{4E00}'..='\u{9FFF}').contains(&c);
            for latin in [text.en, text.de, text.fr, text.ko] {
                assert!(!latin.chars().any(is_han), "{name}: {latin}");
            }
        }
    }
}
