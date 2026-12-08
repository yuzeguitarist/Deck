//! Pictures in the terminal, with the graphics protocol of kitty. Others such as Ghostty, WezTerm and Rex
//! know it, too.

use std::time::{Duration, Instant};

use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;

use super::panel::Place;

/// Asks whether the terminal shows pictures, with one of a single pixel.
pub(super) const QUESTION: &str = "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\";
/// What it answers with when it does.
pub(super) const YES: &str = "_Gi=31;OK";

/// Image id. Only one picture is used at a time.
const ID: u32 = 4711;
/// How much of a picture a sequence may carry.
const CHUNK: usize = 4096;

/// A PNG and where it stands. It is as high as its place and as wide as that makes it.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Picture {
    pub png: &'static [u8],
    pub place: Place,
}

impl Picture {
    /// Whether it ends before a row.
    pub fn is_above(&self, row: usize) -> bool {
        self.place.row + self.place.height <= row
    }
}

/// Delay after a resize before the picture is sent again.
const CALM: Duration = Duration::from_millis(120);

/// What the terminal has of the picture.
#[derive(Default)]
pub(super) struct Shown {
    sent: Option<&'static [u8]>,
    place: Option<Place>,
    /// Time of the last event that may have discarded the picture.
    doubt: Option<Instant>,
}

impl Shown {
    /// What the terminal has to be sent so that it shows `picture`, or none.
    pub fn change(&mut self, picture: Option<Picture>) -> String {
        let mut out = String::new();
        if picture.is_some() && self.is_waiting() {
            return out;
        }
        let is_same = picture.is_none_or(|picture| self.sent == Some(picture.png));
        let has_moved = self.place != picture.map(|it| it.place) || !is_same;
        // Deletes the previous placement.
        let may_be_there = self.place.is_some() || self.doubt.take().is_some();
        if may_be_there && (has_moved || picture.is_none()) {
            out.push_str(&format!("\x1b_Ga=d,d=i,i={ID},q=2\x1b\\"));
            self.place = None;
        }
        let Some(picture) = picture else {
            return out;
        };
        if !is_same || self.sent.is_none() {
            send(picture.png, &mut out);
            self.sent = Some(picture.png);
        }
        if self.place.is_none() {
            let Place {
                row,
                column,
                height,
                ..
            } = picture.place;
            // The cursor stays where it is, and the terminal does not answer.
            out.push_str(&format!(
                "\x1b[{};{}H\x1b_Ga=p,i={ID},p=1,r={height},C=1,q=2\x1b\\",
                row + 1,
                column + 1
            ));
            self.place = Some(picture.place);
        }
        out
    }

    /// The terminal was cleared, or another window shows it now. Terminals that run apart from their
    /// window, such as Rex, do not give it the pictures that came before.
    pub fn forget(&mut self) {
        (self.sent, self.place) = (None, None);
        self.doubt = Some(Instant::now());
    }

    /// Whether the picture is sent a little later.
    pub fn is_waiting(&self) -> bool {
        self.doubt.is_some_and(|since| since.elapsed() < CALM)
    }
}

fn send(png: &[u8], out: &mut String) {
    let data = BASE64.encode(png);
    let chunks: Vec<&str> = data
        .as_bytes()
        .chunks(CHUNK)
        .map(|chunk| std::str::from_utf8(chunk).unwrap_or_default())
        .collect();
    let last = chunks.len().saturating_sub(1);
    for (index, chunk) in chunks.into_iter().enumerate() {
        let more = u8::from(index < last);
        if index == 0 {
            out.push_str(&format!(
                "\x1b_Ga=t,f=100,i={ID},q=2,m={more};{chunk}\x1b\\"
            ));
        } else {
            out.push_str(&format!("\x1b_Gm={more};{chunk}\x1b\\"));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_picture_is_sent_once_and_moved_when_it_has_to() {
        static PNG: [u8; 9000] = [7; 9000];
        let at = |row| {
            let place = Place {
                row,
                column: 3,
                width: 16,
                height: 8,
            };
            Some(Picture { png: &PNG, place })
        };
        let mut shown = Shown::default();
        let first = shown.change(at(2));
        assert_eq!(first.matches("a=t").count(), 1);
        assert_eq!(first.matches("\x1b_G").count(), 3 + 1);
        assert!(first.contains("\x1b[3;4H\x1b_Ga=p"));
        assert_eq!(shown.change(at(2)), "");
        let moved = shown.change(at(5));
        assert!(moved.contains("a=d") && moved.contains("a=p") && !moved.contains("a=t"));
        assert!(shown.change(None).contains("a=d"));
        assert_eq!(shown.change(None), "");
        // A terminal that was cleared gets it again, but not while it is still being resized.
        shown.change(at(1));
        shown.forget();
        assert!(shown.is_waiting());
        assert_eq!(shown.change(at(1)), "");
        assert!(shown.change(None).contains("a=d"));
        shown.forget();
        shown.doubt = Instant::now().checked_sub(CALM);
        let again = shown.change(at(1));
        assert!(again.contains("a=t") && again.contains("\x1b[2;4H"));
    }
}
