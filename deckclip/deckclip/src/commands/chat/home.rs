//! What an empty chat shows: Deck, the chosen model, what to ask and the newest chats.

use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::deck::{ChatSummary, Clip};
use crate::output::ago;
use crate::term::{Color, Line, Style, Theme};
use crate::text::{chat, home, Language, Text};
use crate::ui::{logo, Entry, List};

/// How many of the newest chats are shown.
pub const RECENT: usize = 5;
const WIDEST: usize = 70;
/// Cells between the icon and what is beside it.
const GAP: usize = 4;

pub struct Home {
    pub version: String,
    items: List<Start>,
    /// Whether the keys move through what is offered.
    pub has_keys: bool,
    /// Number of rows above the list in the last frame, for hit testing.
    above: usize,
    /// When the icon came up.
    born: Instant,
    /// Position in the last frame.
    icon: Option<(usize, usize)>,
    ideas: Vec<(&'static Text, String)>,
    chats: Vec<ChatSummary>,
}

/// Something to begin with.
#[derive(Clone, Debug)]
pub enum Start {
    /// What to ask.
    Idea(&'static str),
    Chat(ChatSummary),
}

impl Default for Home {
    fn default() -> Self {
        let mut home = Self {
            version: String::new(),
            items: List::new(Vec::new()),
            has_keys: false,
            above: 0,
            born: Instant::now(),
            icon: None,
            ideas: general_ideas(),
            chats: Vec::new(),
        };
        home.refresh();
        home
    }
}

impl Home {
    pub fn set_recent(&mut self, chats: Vec<ChatSummary>) {
        self.chats = chats.into_iter().take(RECENT).collect();
        self.refresh();
    }

    /// The first suggestion depends on the type of the newest item.
    pub fn set_newest(&mut self, clip: Option<Clip>) {
        self.ideas = general_ideas();
        if let Some((idea, about)) = clip.as_ref().and_then(idea_for) {
            self.ideas.insert(0, (idea, about));
            self.ideas.truncate(3);
        }
        self.refresh();
    }

    fn refresh(&mut self) {
        let ideas = self.ideas.iter().enumerate().map(|(index, (idea, about))| {
            let entry = Entry::new(Start::Idea(idea.get()), idea.get()).detail(about.as_str());
            entry.heading((index == 0).then(|| home::IDEAS.to_string()))
        });
        let chats = self.chats.iter().enumerate().map(|(index, chat)| {
            let entry = Entry::new(Start::Chat(chat.clone()), chat.title.as_str());
            let entry = entry.detail(ago(chat.updated));
            entry.heading((index == 0).then(|| chat::RECENT.to_string()))
        });
        self.items = List::new(ideas.chain(chats).collect());
    }

    pub fn items(&mut self) -> &mut List<Start> {
        &mut self.items
    }

    /// Chooses what is in a row; false when that is nothing.
    pub fn point(&mut self, row: usize) -> bool {
        row.checked_sub(self.above)
            .is_some_and(|row| self.items.point(row))
    }

    /// Whether the icon still changes.
    pub fn is_moving(&self) -> bool {
        logo::is_flowing(self.born.elapsed())
    }

    /// Shows the icon coming up again.
    pub fn begin(&mut self) {
        self.born = Instant::now();
        self.has_keys = false;
    }

    /// Everything in `height` rows, a little above their middle.
    pub fn lines(
        &mut self,
        about: [Line; 2],
        (columns, height): (usize, usize),
        theme: Theme,
        is_hovered: bool,
    ) -> Vec<Line> {
        let room = columns.min(WIDEST);
        let mut lines = self.head(about, room, height, theme);
        lines.push(Line::new());
        let mut above = lines.len();
        if height >= lines.len() + 4 {
            // Nothing is selected until an arrow key is pressed.
            self.items.is_active = self.has_keys || is_hovered;
            let items = self.items.lines(room, height - lines.len(), theme);
            lines.extend(items);
        } else {
            above = usize::MAX;
        }
        let top = height.saturating_sub(lines.len()) * 2 / 5;
        self.above = above.saturating_add(top);
        let left = (columns - room) / 2;
        self.icon = has_room_for_icon(room, height).then_some((top, left + 2));
        let mut page = vec![Line::new(); top];
        page.extend(lines.into_iter().map(|line| line.after(left)));
        page.resize(height, Line::new());
        page
    }

    /// The icon as a picture, with the row and column it has within what was drawn last.
    pub fn picture(&self, theme: Theme) -> Option<(&'static [u8], usize, usize)> {
        let ground = theme.ground.filter(|_| theme.has_pictures)?;
        let (row, column) = self.icon?;
        Some((logo::picture(ground), row, column))
    }

    /// The icon with Deck's name, version and the model beside it.
    fn head(&self, about: [Line; 2], room: usize, height: usize, theme: Theme) -> Vec<Line> {
        let mut name = Line::styled("Deck", Style::BOLD);
        name.push(format!("  {}", self.version), Style::DIM);
        let mut beside = vec![name];
        beside.extend(about);
        if !has_room_for_icon(room, height) || theme.ground.is_none() {
            let mark = Line::styled("● ", Style::color(Color::ROSE));
            return beside
                .into_iter()
                .enumerate()
                .map(|(index, line)| {
                    let mut row = Line::from("  ");
                    row.append(if index == 0 {
                        mark.clone()
                    } else {
                        "  ".into()
                    });
                    row.append(line);
                    row.truncated(room)
                })
                .collect();
        }
        let first = (logo::HEIGHT - beside.len()) / 2;
        // The picture is drawn separately, so its cells stay empty.
        let mut rows = if theme.has_pictures {
            vec![Line::new(); logo::HEIGHT]
        } else {
            logo::outline(self.born.elapsed())
        };
        for (index, line) in beside.into_iter().enumerate() {
            let row = &mut rows[first + index];
            *row = std::mem::take(row)
                .with(logo::WIDTH + GAP, line)
                .truncated(room - 2);
        }
        rows.into_iter().map(|row| row.after(2)).collect()
    }
}

fn has_room_for_icon(room: usize, height: usize) -> bool {
    height >= 20 && room >= 44
}

/// Two generic suggestions that rotate.
fn general_ideas() -> Vec<(&'static Text, String)> {
    const ALL: [&Text; 6] = [
        &home::LINKS_OF_TODAY,
        &home::RULE,
        &home::YESTERDAY,
        &home::NUMBERS,
        &home::COMMANDS,
        &home::INVOICES,
    ];
    let now = SystemTime::now().duration_since(UNIX_EPOCH);
    let turn = (now.unwrap_or(Duration::ZERO).as_secs() / 60) as usize;
    let idea = |step: usize| (ALL[(turn + step) % ALL.len()], String::new());
    vec![idea(0), idea(1), idea(2)]
}

/// What one would ask about a clip, and which that is.
fn idea_for(clip: &Clip) -> Option<(&'static Text, String)> {
    let line: String = clip.one_line().chars().take(60).collect();
    let idea = match clip.kind.as_str() {
        "url" => &home::ABOUT_LINK,
        "code" => &home::ABOUT_CODE,
        "image" => return Some((&home::ABOUT_PICTURE, String::new())),
        "color" => &home::ABOUT_COLOR,
        "text" | "richText" if is_foreign(&clip.text, Language::current()) => {
            &home::ABOUT_FOREIGN_TEXT
        }
        "text" | "richText" if clip.text.chars().count() > 400 => &home::ABOUT_LONG_TEXT,
        "text" | "richText"
            if clip.text.split_whitespace().count() > 5 || clip.text.chars().count() > 20 =>
        {
            &home::ABOUT_TEXT
        }
        _ => return None,
    };
    Some((idea, line))
}

/// Whether a text is in a script that the language is not written in.
fn is_foreign(text: &str, language: Language) -> bool {
    let letters: Vec<char> = text.chars().filter(|c| c.is_alphabetic()).collect();
    if letters.len() < 12 {
        return false;
    }
    let latin = letters.iter().filter(|c| (**c as u32) < 0x250).count();
    let is_latin = latin * 10 > letters.len() * 8;
    match language {
        Language::English | Language::German | Language::French => latin * 2 < letters.len(),
        _ => is_latin,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::term::Ground;

    fn home(count: usize) -> Home {
        let mut home = Home::default();
        let chat = |index| ChatSummary {
            id: format!("id {index}"),
            title: format!("Chat {index}"),
            model: String::new(),
            snippet: String::new(),
            updated: 0,
            answering: false,
        };
        home.set_recent((0..count).map(chat).collect());
        home
    }

    fn lines(home: &mut Home, size: (usize, usize), theme: Theme) -> Vec<Line> {
        home.lines(["Opus".into(), Line::new()], size, theme, false)
    }

    #[test]
    fn the_newest_chats_are_there_to_click() {
        let theme = Theme {
            ground: Some(Ground::usual(true, true)),
            ..Theme::default()
        };
        for theme in [theme, Theme::default()] {
            let mut home = home(8);
            let lines = lines(&mut home, (80, 30), theme);
            assert_eq!(lines.len(), 30);
            let row = lines.iter().position(|line| line.text().contains("Chat 3"));
            assert!(home.point(row.unwrap()));
            assert!(
                matches!(home.items().selected(), Some(Start::Chat(chat)) if chat.id == "id 3")
            );
            assert!(!lines.iter().any(|line| line.text().contains("Chat 6")));
        }
    }

    #[test]
    fn little_room_shows_little() {
        for size in [(30, 5), (24, 3), (200, 60)] {
            assert_eq!(lines(&mut home(3), size, Theme::default()).len(), size.1);
        }
    }

    #[test]
    fn what_was_copied_last_is_asked_about_first() {
        let clip = |kind: &str, text: &str| Clip {
            item_id: 1,
            kind: kind.into(),
            text: text.into(),
            text_truncated: false,
            app_name: "Safari".into(),
            timestamp: 0,
            custom_title: None,
        };
        let mut home = home(0);
        home.set_newest(Some(clip("url", "https://deckclip.app")));
        assert_eq!(home.ideas.len(), 3);
        assert!(std::ptr::eq(home.ideas[0].0, &home::ABOUT_LINK));
        assert!(idea_for(&clip("text", "ok")).is_none());
        assert!(is_foreign("The quick brown fox jumps", Language::Chinese));
        assert!(!is_foreign(
            "敏捷的棕色狐狸跳过了懒狗的背上去了",
            Language::Chinese
        ));
        assert!(is_foreign(
            "敏捷的棕色狐狸跳过了懒狗的背上去了",
            Language::German
        ));
    }
}
