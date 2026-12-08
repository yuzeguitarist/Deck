//! How the chat looks: the conversation in a column, below it what goes on, the composer and what the
//! keys do now.

use std::ops::Range;
use std::time::Duration;

use anyhow::Result;

use super::slash::Action;
use super::{ChatView, Doing, Popup, SILENCE};
use crate::cli::Permissions;
use crate::term::{keys_line, width, Color, Cursor, Line, Picture, Place, Style};
use crate::text::{app, chat, Text};
use crate::ui::{drop, duration, glowing, logo};

/// Longer rows are tiring to read.
const WIDEST: usize = 104;
/// Minimum size for drawing the page.
const LEAST: (usize, usize) = (24, 7);
/// The composer's edge and an empty cell beside it.
const EDGE: usize = 2;
/// The mark before what the person writes, and an empty cell.
const MARK: usize = 2;
/// Style of frames and separators.
const FRAME: Style = Style::color(Color::Tone(34));
/// Elapsed time is shown only after this delay.
const PATIENCE: Duration = Duration::from_secs(3);
/// Text that was just written shows by itself that the model is at work.
const FLUENT: Duration = Duration::from_millis(1500);
/// How many waiting messages are listed.
const LISTED: usize = 3;

/// Where things were drawn last, for the mouse.
#[derive(Default)]
pub struct Places {
    /// The conversation, or the home page.
    pub view: Place,
    /// The text in the composer.
    pub text: Place,
    icon: Option<Picture>,
    /// Clickable regions in z-order, topmost last.
    spots: Vec<(Place, Spot)>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Spot {
    Transcript,
    Home,
    /// The bar at the side.
    Bar,
    Composer,
    Popup,
    Card,
    Queued(usize),
    /// Goes to the end of the conversation.
    End,
    Permissions,
    Action(Action),
    Actions,
}

/// What is at a place, and the row and column within it.
#[derive(Default)]
pub struct Target {
    pub spot: Option<Spot>,
    pub row: usize,
    pub column: usize,
}

impl Places {
    pub fn find(&self, (row, column): (usize, usize)) -> Target {
        let found = self.spots.iter().rev().find_map(|(place, spot)| {
            let (row, column) = place.find(row, column)?;
            Some(Target {
                spot: Some(*spot),
                row,
                column,
            })
        });
        found.unwrap_or_default()
    }

    fn add(&mut self, spot: Spot, (row, height): (usize, usize), columns: Range<usize>) -> Place {
        let place = Place {
            row,
            height,
            column: columns.start,
            width: columns.len(),
        };
        self.spots.push((place, spot));
        place
    }
}

/// The page while it is put together, as rows of a column in the middle of the terminal.
struct Page {
    rows: Vec<Line>,
    left: usize,
    width: usize,
}

impl Page {
    fn put(&mut self, row: usize, line: Line) {
        self.put_at(row, self.left, line);
    }

    fn put_at(&mut self, row: usize, column: usize, line: Line) {
        if let Some(behind) = self.rows.get_mut(row) {
            *behind = std::mem::take(behind).with(column, line);
        }
    }
}

impl ChatView {
    pub(super) fn draw(&mut self) -> Result<()> {
        let (page, cursor) = self.page();
        self.session.draw(page, cursor)?;
        Ok(())
    }

    /// Everything as it looks now, and the cursor.
    pub(super) fn page(&mut self) -> (Vec<Line>, Option<Cursor>) {
        // Below the minimum size the page is clipped to its last rows.
        let size = self.session.size();
        let (columns, rows) = (size.0.max(LEAST.0), size.1.max(LEAST.1));
        let width = columns.saturating_sub(4).clamp(8, WIDEST);
        let mut page = Page {
            rows: vec![Line::new(); rows],
            left: columns.saturating_sub(width) / 2,
            width,
        };
        self.places = Places::default();

        // Laid out bottom-up: every part gets its height and the transcript the rest.
        let has_space = rows >= 16;
        let margin = usize::from(self.session.has_edge() && rows >= 24);
        let mut bottom = rows - margin;
        if rows >= 8 {
            bottom -= 1;
            let hints = self.hint_line(width);
            page.put(bottom, hints);
            self.add_hint_spots(bottom, &page);
        }
        let cursor = if self.has_card() {
            self.draw_card(&mut page, &mut bottom, rows)
        } else {
            self.draw_composer(&mut page, &mut bottom, rows)
        };
        self.draw_queue(&mut page, &mut bottom);
        let composer = bottom;
        self.session.stand_on(bottom, page.left, page.width);
        // From the first message on everything has its place, whatever goes on.
        let mut top = margin;
        if has_space && !self.transcript.is_empty() {
            self.draw_header(&mut page, top);
            top += 2;
        }
        self.draw_conversation(&mut page, top..bottom.max(top), columns);
        let top = self.draw_popup(&mut page, composer, rows);
        // The icon would cover the popup.
        let icon = self.places.icon;
        self.session
            .set_picture(icon.filter(|icon| icon.is_above(top)));
        let cut = rows - size.1;
        page.rows.drain(..cut);
        let cursor = cursor.and_then(|cursor| {
            let row = cursor.row.checked_sub(cut)?;
            Some(Cursor { row, ..cursor })
        });
        (page.rows, cursor)
    }

    fn draw_header(&mut self, page: &mut Page, row: usize) {
        let Some(open) = &self.chat else {
            return;
        };
        let mut right = Line::new();
        if self.context.tokens > 0 {
            let percent = self.context.percent();
            let style = if percent >= 80 {
                Style::color(Color::Yellow)
            } else {
                Style::DIM
            };
            right.push(chat::CONTEXT.fill(&[&percent]), style);
        }
        let room = page.width.saturating_sub(right.width() + 2 * EDGE + 2);
        let title = Line::styled(open.title.as_str(), Style::DIM).truncated(room);
        let end = page.left + EDGE + title.width();
        self.places.add(
            Spot::Action(Action::Rename),
            (row, 1),
            page.left + EDGE..end,
        );
        page.put_at(row, page.left + EDGE, title);
        page.put_at(row, page.left + page.width - EDGE - right.width(), right);
    }

    fn draw_conversation(&mut self, page: &mut Page, rows: Range<usize>, columns: usize) {
        let theme = self.session.theme;
        let within = page.left..page.left + page.width;
        if self.transcript.is_empty() && !self.is_busy() {
            let place = (rows.start, rows.len());
            self.places.view = self.places.add(Spot::Home, place, within);
            let target = self.places.find(self.pointer.at);
            let is_hovered = target.spot == Some(Spot::Home) && self.home.point(target.row);
            let about = [Line::styled(self.model(), Style::DIM), Line::new()];
            let size = (page.width, rows.len());
            let lines = self.home.lines(about, size, theme, is_hovered);
            let picture = self.home.picture(theme);
            self.places.icon = picture.map(|(png, row, column)| Picture {
                png,
                place: Place {
                    row: rows.start + row,
                    column: page.left + column,
                    width: logo::WIDTH,
                    height: logo::HEIGHT,
                },
            });
            for (row, line) in rows.zip(lines) {
                page.put(row, line);
            }
            return;
        }
        // Below it: what goes on, set off by an empty row.
        let below = if rows.len() >= 8 { 2 } else { 1 };
        let view = rows.start..rows.end.saturating_sub(below).max(rows.start);
        let place = (view.start, view.len());
        self.places.view = self.places.add(Spot::Transcript, place, within);
        let target = self.places.find(self.pointer.at);
        let is_hovered = target.spot == Some(Spot::Transcript);
        self.transcript.fit(page.width, view.len(), theme);
        let hovered = self.transcript.block_in_view(target.row);
        let moving = drop(self.elapsed());
        let lines = self
            .transcript
            .draw(&moving, hovered.filter(|_| is_hovered));
        for (row, line) in view.clone().zip(lines) {
            page.put(row, line);
        }
        if let Some(bar) = self.transcript.bar() {
            let column = columns - 1;
            self.places.add(Spot::Bar, place, column..columns);
            for (row, mark) in view.clone().zip(bar) {
                page.put_at(row, column, mark);
            }
        }
        let used = self.transcript.rows().min(view.len());
        let gap = if used > 0 { below - 1 } else { 0 };
        let row = (view.start + used + gap).min(rows.end.saturating_sub(1));
        self.draw_activity(page, row, rows.end.saturating_sub(1));
    }

    /// What is going on, right below the conversation, and at the bottom the way back to its end.
    fn draw_activity(&mut self, page: &mut Page, row: usize, last: usize) {
        if !self.transcript.is_at_end() {
            let style = Style::color(Color::TEAL).on(self.session.theme.selection);
            let pill = Line::styled(format!(" ↓ {} ", chat::TO_THE_END), style);
            let column = page.left + (page.width.saturating_sub(pill.width())) / 2;
            self.places
                .add(Spot::End, (last, 1), column..column + pill.width());
            page.put_at(last, column, pill);
            return;
        }
        let Some(doing) = self.doing().filter(|_| !self.has_card()) else {
            return;
        };
        let elapsed = self.elapsed();
        let mut line = drop(elapsed);
        line.push(" ", Style::PLAIN);
        if self.is_silent() {
            line.push(doing, Style::color(Color::Yellow));
        } else {
            line.append(glowing(&format!("{doing}…"), elapsed));
        }
        if elapsed >= PATIENCE {
            line.push(format!("  {}", duration(elapsed)), Style::DIM);
        }
        page.put(row, line.truncated(page.width - EDGE));
    }

    fn elapsed(&self) -> std::time::Duration {
        let work = self.work.as_ref().map(|work| work.started);
        let started = self.answer.as_ref().map(|answer| answer.started).or(work);
        started.map_or_else(
            || std::time::Duration::from_millis(u64::from(clock_milliseconds())),
            |started| started.elapsed(),
        )
    }

    /// Whether the model has not been heard from for long.
    fn is_silent(&self) -> bool {
        let is_running = self.transcript.running_call().is_some();
        let heard = self.answer.as_ref().map(|answer| answer.heard);
        !is_running && heard.is_some_and(|heard| heard.elapsed() > SILENCE)
    }

    /// What goes on, where the conversation does not show it by itself.
    fn doing(&self) -> Option<String> {
        if let Some(work) = &self.work {
            return Some(work.about.clone());
        }
        if self.is_answered_elsewhere {
            return Some(chat::ANSWERED_ELSEWHERE.to_string());
        }
        let answer = self.answer.as_ref()?;
        if self.is_silent() {
            return Some(chat::STILL_WAITING.fill(&[&self.model()]));
        }
        if let Some(call) = self.transcript.running_call() {
            return Some(call.title.clone());
        }
        match answer.doing {
            Doing::Summarizing => Some(chat::SUMMARIZING.to_string()),
            Doing::Writing if answer.heard.elapsed() < FLUENT || !answer.arriving.is_empty() => {
                None
            }
            _ => Some(chat::THINKING.to_string()),
        }
    }

    /// Messages that are sent when the answer is complete.
    fn draw_queue(&mut self, page: &mut Page, bottom: &mut usize) {
        let shown = self.queue.len().min(LISTED);
        for index in (0..shown).rev() {
            *bottom = bottom.saturating_sub(1);
            let words: Vec<&str> = self.queue[index].text.split_whitespace().collect();
            let mut line = Line::styled(format!("{} ", chat::QUEUED), Style::DIM);
            line.push(words.join(" "), Style::DIM);
            if index + 1 == shown && self.queue.len() > shown {
                let more = format!("  +{}", self.queue.len() - shown);
                line = line.truncated(page.width - 2 * EDGE - more.len());
                line.push(more, Style::DIM);
            }
            let columns = page.left + EDGE..page.left + page.width - EDGE;
            self.places.add(Spot::Queued(index), (*bottom, 1), columns);
            page.put_at(
                *bottom,
                page.left + EDGE,
                line.truncated(page.width - 2 * EDGE),
            );
        }
    }

    // ─── The composer ───

    fn draw_composer(
        &mut self,
        page: &mut Page,
        bottom: &mut usize,
        rows: usize,
    ) -> Option<Cursor> {
        let theme = self.session.theme;
        let hints = *bottom;
        let is_shell = self.composer.text().starts_with('!');
        let frame = match is_shell {
            true => Style::color(Color::Magenta),
            false => FRAME,
        };
        let room = page.width - 2 * EDGE - MARK;
        let limit = (rows / 3).clamp(1, 14);
        let height = self.composer.height(room).clamp(1, limit);
        let (text, at) = self.composer.lines(room, height, theme);

        *bottom = bottom.saturating_sub(1);
        page.put(
            *bottom,
            frame_line(
                ("╰", "╯"),
                Line::new(),
                self.model_label(room),
                page.width,
                frame,
            ),
        );
        self.add_label_spots(page, *bottom, room);
        let mut inside: Vec<Line> = Vec::new();
        for attachment in &self.attached {
            let name: Vec<&str> = attachment.display_text.split_whitespace().collect();
            let mut line = Line::styled("+ ", Style::color(Color::TEAL));
            line.push(name.join(" "), Style::PLAIN);
            inside.push(line.truncated(room));
        }
        let above = inside.len();
        inside.extend(text);
        if self.composer.is_empty() {
            inside[above] = Line::styled(self.placeholder().get(), Style::DIM).truncated(room);
        }
        let first = bottom.saturating_sub(inside.len());
        for (index, line) in inside.into_iter().enumerate() {
            let mut row = Line::styled("│ ", frame);
            let mark = if is_shell {
                Style::color(Color::Magenta)
            } else {
                Style::color(Color::ROSE)
            };
            row.push(if index == above { "› " } else { "  " }, mark.bold());
            row.append(line);
            let mut row = row.filled(page.width - EDGE, None);
            row.push(" │", frame);
            page.put(first + index, row);
        }
        self.places.text = Place {
            row: first + above,
            column: page.left + EDGE + MARK,
            width: room,
            height,
        };
        self.places.spots.push((self.places.text, Spot::Composer));
        *bottom = first.saturating_sub(1);
        page.put(
            *bottom,
            frame_line(
                ("╭", "╮"),
                self.state_label(),
                Line::new(),
                page.width,
                frame,
            ),
        );
        let is_writing =
            self.search.is_none() && self.transcript.chosen().is_none() && !self.home.has_keys;
        if let (Some((field, _)), false) = (&self.search, is_writing) {
            let (_, column) = field.shown(page.width / 3, Style::PLAIN);
            let start = page.left + EDGE + width(chat::FIND.get()) + 2;
            return Some(Cursor {
                row: hints,
                column: start + column,
            });
        }
        is_writing.then_some(Cursor {
            row: first + above + at.row,
            column: page.left + EDGE + MARK + at.column,
        })
    }

    /// What the message is, when it is not simply the next one.
    fn state_label(&self) -> Line {
        if self.editing.is_some() {
            return Line::from(chat::EDITING.get());
        }
        if self.composer.text().starts_with('!') {
            return Line::styled(chat::SHELL_MODE.get(), Style::color(Color::Magenta));
        }
        if self.stash.is_some() {
            return Line::styled(chat::HAS_STASH.get(), Style::DIM);
        }
        Line::new()
    }

    fn model_label(&self, room: usize) -> Line {
        let mut label = if self.state.selection.usable || self.options.model.is_some() {
            Line::styled(self.model(), Style::DIM)
        } else {
            Line::styled(chat::NO_ACCOUNT.get(), Style::color(Color::Yellow))
        };
        let (mode, style) = self.mode();
        label = label.truncated(room.saturating_sub(width(mode) + 7));
        label.push(" · ", FRAME);
        label.push(mode, style);
        label
    }

    fn mode(&self) -> (&'static str, Style) {
        match self.permissions() {
            Permissions::Ask => (chat::MODE_ASK.get(), Style::DIM),
            Permissions::Auto => (chat::MODE_AUTO.get(), Style::color(Color::TEAL)),
            Permissions::Full => (chat::MODE_FULL.get(), Style::color(Color::Yellow)),
        }
    }

    /// The model and what it may do, in the composer's lower edge.
    fn add_label_spots(&mut self, page: &Page, row: usize, room: usize) {
        let label = self.model_label(room).width();
        let end = page.left + page.width - 3;
        let mode = end - width(self.mode().0).min(end);
        self.places
            .add(Spot::Action(Action::Model), (row, 1), end - label..mode);
        self.places.add(Spot::Permissions, (row, 1), mode..end);
    }

    fn placeholder(&self) -> &'static Text {
        if self.is_busy() {
            &chat::HINT_WHILE_ANSWERING
        } else if self.chat.is_some() {
            &chat::HINT_NEXT
        } else {
            &chat::HINT_FIRST
        }
    }

    // ─── What needs a yes ───

    fn draw_card(&mut self, page: &mut Page, bottom: &mut usize, rows: usize) -> Option<Cursor> {
        let theme = self.session.theme;
        let count = self.approvals.len();
        let card = self.approvals.front_mut()?;
        let mut title = Line::styled(
            card.approval.call.title.as_str(),
            Style::color(Color::TEAL).bold(),
        );
        if count > 1 {
            title.push(format!("  +{}", count - 1), Style::DIM);
        }
        let (mut lines, cursor) = card.lines(page.width, (rows * 2 / 3).max(8), theme);
        lines.push(Line::new());
        let first = bottom.saturating_sub(lines.len());
        let columns = page.left..page.left + page.width;
        self.places.add(Spot::Card, (first, lines.len()), columns);
        for (index, line) in lines.into_iter().enumerate() {
            page.put(first + index, line);
        }
        *bottom = first.saturating_sub(2);
        let rule = Line::styled("─".repeat(page.width), Style::color(Color::TEAL));
        page.put(*bottom, rule);
        page.put(*bottom + 1, title.after(EDGE).truncated(page.width));
        cursor.map(|cursor| Cursor {
            row: first + cursor.row,
            column: page.left + cursor.column,
        })
    }

    // ─── Above the composer ───

    /// Returns the first row that is not the page any more.
    fn draw_popup(&mut self, page: &mut Page, bottom: usize, rows: usize) -> usize {
        let theme = self.session.theme;
        let inner = page.width - 2;
        let height = (rows / 2).clamp(3, 11).min(bottom.saturating_sub(1));
        let lines = match &mut self.popup {
            Popup::Commands(list) => list.lines(inner, height, theme),
            Popup::Clips(finder) => finder.lines(inner, height, theme),
            Popup::None | Popup::Dismissed => return bottom,
        };
        let first = bottom.saturating_sub(lines.len());
        let columns = page.left + 1..page.left + 1 + inner;
        self.places.add(Spot::Popup, (first, lines.len()), columns);
        for (index, line) in lines.into_iter().enumerate() {
            page.put(first + index, line.after(1).filled(page.width, theme.panel));
        }
        if let Some(above) = first.checked_sub(1) {
            let edge = match theme.panel {
                Some(panel) => Line::styled("▄".repeat(page.width), Style::color(panel)),
                None => Line::styled("─".repeat(page.width), FRAME),
            };
            page.put(above, edge);
        }
        first.saturating_sub(1)
    }

    // ─── The last line ───

    /// What the keys do now, or what there is to say.
    fn hint_line(&self, room: usize) -> Line {
        if let Some((field, count)) = &self.search {
            return search_line(field, *count, self.transcript.current_hit(), room);
        }
        if let Some((notice, _)) = &self.notice {
            return notice.clone().after(EDGE).truncated(room);
        }
        if let Some((clip, _)) = self.offer.as_ref().filter(|_| !self.has_card()) {
            let mut line = Line::styled("ctrl+v ", Style::color(Color::TEAL).bold()).after(EDGE);
            line.push(chat::ATTACH_COPIED.get(), Style::PLAIN);
            line.push(format!("  {}", clip.one_line()), Style::DIM);
            return line.truncated(room - EDGE);
        }
        if self.states.is_none() && self.looked_for_deck_once() {
            let text = format!("  {}", app::NOT_RUNNING);
            return Line::styled(text, Style::color(Color::Yellow)).truncated(room);
        }
        let mut right = Line::new();
        if let Some((name, used)) = self.scarce_plan() {
            right.push(format!("{name} {used:.0}%"), Style::color(Color::Yellow));
        }
        let left = keys_line(
            self.hints().get(),
            room.saturating_sub(right.width() + EDGE + 2),
        );
        let gap = room.saturating_sub(right.width() + EDGE);
        let mut line = left.filled(gap, None);
        line.append(right);
        line
    }

    fn hints(&self) -> &'static Text {
        if self.has_card() {
            return &chat::CARD_KEYS;
        }
        if let Some(index) = self.transcript.chosen() {
            let block = &self.transcript.blocks()[index];
            return if block.is_message() {
                &chat::MESSAGE_KEYS
            } else if block.can_open() {
                &chat::DETAIL_KEYS
            } else {
                &chat::READING_KEYS
            };
        }
        if self.home.has_keys {
            return &chat::RECENT_KEYS;
        }
        match (&self.popup, self.composer.is_empty()) {
            (Popup::Commands(_), _) => &chat::COMMAND_KEYS,
            (Popup::Clips(_), _) => &chat::MENU_KEYS,
            (_, true) if self.is_busy() && self.queue.is_empty() => &chat::STOP_KEYS,
            (_, true) if self.is_busy() => &chat::QUEUE_KEYS,
            (_, false) if self.is_busy() => &chat::WAITING_KEYS,
            (_, true) if self.transcript.is_empty() => &chat::HOME_KEYS,
            (_, true) => &chat::IDLE_KEYS,
            (_, false) => &chat::WRITING_KEYS,
        }
    }

    /// A click on the last line lists all actions.
    fn add_hint_spots(&mut self, row: usize, page: &Page) {
        let columns = page.left..page.left + page.width;
        if self.search.is_none() && !self.has_card() {
            self.places.add(Spot::Actions, (row, 1), columns);
        }
    }

    /// The connection to Deck is unknown until the first response.
    fn looked_for_deck_once(&self) -> bool {
        self.transcript.is_empty() || self.chat.is_some()
    }

    /// A limit of the chosen plan that is nearly used up.
    fn scarce_plan(&self) -> Option<(&str, f64)> {
        let account = self.state.account(&self.state.selection.provider)?;
        let windows = account.usage.as_ref()?.iter();
        let fullest = windows.max_by(|a, b| a.used.total_cmp(&b.used))?;
        (fullest.used >= 0.8).then_some((fullest.name.as_str(), fullest.used * 100.0))
    }
}

fn search_line(field: &crate::ui::Field, count: usize, at: usize, room: usize) -> Line {
    let mut line = Line::styled(format!("  {}  ", chat::FIND), Style::BOLD);
    let (text, _) = field.shown(room / 3, Style::PLAIN);
    line.append(text);
    if !field.is_empty() {
        let text = if count > 0 {
            format!("   {}/{count}", at + 1)
        } else {
            format!("   {}", chat::NOT_FOUND)
        };
        line.push(text, Style::DIM);
    }
    let keys = keys_line(chat::FIND_KEYS.get(), room);
    let gap = room.saturating_sub(keys.width() + EDGE);
    if gap > line.width() {
        line = line.filled(gap, None);
        line.append(keys);
    }
    line.truncated(room)
}

/// An edge of a box, with something written into it at its start and its end.
fn frame_line(corners: (&str, &str), left: Line, right: Line, width: usize, style: Style) -> Line {
    let mut line = Line::styled(format!("{}─", corners.0), style);
    if !left.is_empty() {
        line.push(" ", Style::PLAIN);
        line.append(left.truncated(width.saturating_sub(8)));
        line.push(" ", Style::PLAIN);
    }
    let end = if right.is_empty() {
        2
    } else {
        right.width() + 4
    };
    let gap = width.saturating_sub(line.width() + end);
    line.push("─".repeat(gap), style);
    if !right.is_empty() {
        line.push(" ", Style::PLAIN);
        line.append(right);
        line.push(" ", Style::PLAIN);
    }
    line.push(format!("─{}", corners.1), style);
    line
}

/// Phase of an animation without a start time.
fn clock_milliseconds() -> u32 {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    now.map_or(0, |it| (it.as_millis() % 100_000) as u32)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edges_are_as_wide_as_the_box() {
        for (left, right) in [("", ""), ("Edit", ""), ("", "Opus  Auto"), ("Edit", "Opus")] {
            let line = frame_line(("╭", "╮"), Line::from(left), Line::from(right), 40, FRAME);
            assert_eq!(line.width(), 40, "{left} {right}");
            assert!(line.text().ends_with("─╮"));
        }
    }

    #[test]
    fn the_topmost_thing_is_clicked() {
        let mut places = Places::default();
        places.add(Spot::Transcript, (0, 10), 0..40);
        places.add(Spot::Popup, (5, 5), 2..38);
        assert_eq!(places.find((3, 3)).spot, Some(Spot::Transcript));
        let target = places.find((6, 4));
        assert_eq!(
            (target.spot, target.row, target.column),
            (Some(Spot::Popup), 1, 2)
        );
        assert_eq!(places.find((11, 4)).spot, None);
    }
}
