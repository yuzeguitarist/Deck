//! Colours that fit the terminal they are shown in.

use std::fmt::Write;

/// The terminal's own colours, tones between its background and its text, and Deck's two.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Color {
    Red,
    Green,
    Yellow,
    Magenta,
    Cyan,
    /// From 0, the background, to 100, the text.
    Tone(u8),
    /// The colours of Deck's icon: from 0, the rose of what the person says and does, to 100, the teal
    /// of what answers them and what they can act on. It can glow, up to 100.
    Deck {
        hue: u8,
        glow: u8,
    },
}

impl Color {
    pub const ROSE: Color = Color::Deck { hue: 0, glow: 0 };
    pub const TEAL: Color = Color::Deck { hue: 100, glow: 0 };
}

/// What to write with: whether there are colours at all, and the two that tones are mixed from.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Ink {
    pub colors: bool,
    /// None if the terminal does not report its colors.
    pub ground: Option<Ground>,
    /// Whether the ground is not the terminal's own, and every cell gets its colours.
    pub paints: bool,
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Ground {
    pub background: [f32; 3],
    pub text: [f32; 3],
    /// Whether the terminal shows any colour, or only the 256 of its palette.
    pub is_exact: bool,
}

// The channels are read from the terminal and never NaN.
impl Eq for Ground {}

/// Tone of secondary text. Readable on light and dark backgrounds.
pub const MUTED: u8 = 60;

impl Ink {
    /// Colours without knowing the terminal's own.
    pub fn plain(colors: bool) -> Self {
        Self {
            colors,
            ground: None,
            paints: false,
        }
    }

    /// The codes for a colour of text.
    pub(super) fn text(self, color: Color, out: &mut String) {
        let _ = match (named(color), color, self.ground) {
            (Some(code), ..) => write!(out, ";{}", 30 + code),
            (None, Color::Tone(tone), Some(ground)) => {
                out.push_str(";38");
                ground.mix(tone).write(ground.is_exact, out)
            }
            (None, Color::Deck { hue, glow }, ground) => {
                out.push_str(";38");
                deck(hue, glow, ground).write(ground.is_some_and(|it| it.is_exact), out)
            }
            // Falls back to the dim attribute when the foreground is unknown.
            (None, Color::Tone(..90), None) => write!(out, ";2"),
            _ => Ok(()),
        };
    }

    /// The codes for a colour behind text.
    pub(super) fn behind(self, color: Color, out: &mut String) {
        let _ = match (named(color), color, self.ground) {
            (Some(code), ..) => write!(out, ";{}", 40 + code),
            (None, Color::Tone(tone), Some(ground)) => {
                out.push_str(";48");
                ground.mix(tone).write(ground.is_exact, out)
            }
            _ => Ok(()),
        };
    }
}

fn named(color: Color) -> Option<u8> {
    match color {
        Color::Red => Some(1),
        Color::Green => Some(2),
        Color::Yellow => Some(3),
        Color::Magenta => Some(5),
        Color::Cyan => Some(6),
        Color::Tone(_) | Color::Deck { .. } => None,
    }
}

/// Deck's colours, as light as they have to be to be read on the ground.
fn deck(hue: u8, glow: u8, ground: Option<Ground>) -> Mixed {
    // Rose and teal, plain and glowing. Without a ground they have to do on any.
    const ON_DARK: [[f32; 3]; 4] = [
        [236.0, 154.0, 156.0],
        [112.0, 202.0, 208.0],
        [255.0, 226.0, 222.0],
        [214.0, 250.0, 250.0],
    ];
    const ON_LIGHT: [[f32; 3]; 4] = [
        [190.0, 74.0, 84.0],
        [8.0, 120.0, 134.0],
        [236.0, 150.0, 154.0],
        [96.0, 184.0, 194.0],
    ];
    const ANYWHERE: [[f32; 3]; 4] = [
        [215.0, 110.0, 118.0],
        [60.0, 160.0, 170.0],
        [215.0, 135.0, 140.0],
        [95.0, 185.0, 190.0],
    ];
    let colors = match ground {
        Some(ground) if ground.is_dark() => ON_DARK,
        Some(_) => ON_LIGHT,
        None => ANYWHERE,
    };
    let (hue, glow) = (
        f32::from(hue.min(100)) / 100.0,
        f32::from(glow.min(100)) / 100.0,
    );
    let between = |from: f32, to: f32, share: f32| from + (to - from) * share;
    Mixed([0, 1, 2].map(|index| {
        let plain = between(colors[0][index], colors[1][index], hue);
        let glowing = between(colors[2][index], colors[3][index], hue);
        between(plain, glowing, glow).round() as u8
    }))
}

impl Ground {
    /// Colours of a page on a terminal that does not tell its own.
    pub fn usual(is_dark: bool, is_exact: bool) -> Self {
        let (background, text) = if is_dark { (0.09, 0.88) } else { (0.99, 0.11) };
        Self {
            background: [background; 3],
            text: [text; 3],
            is_exact,
        }
    }

    pub fn is_dark(self) -> bool {
        self.background.iter().sum::<f32>() < self.text.iter().sum()
    }

    fn mix(self, tone: u8) -> Mixed {
        let share = f32::from(tone.min(100)) / 100.0;
        let mixed = |index: usize| {
            let (from, to) = (self.background[index], self.text[index]);
            ((from + (to - from) * share).clamp(0.0, 1.0) * 255.0).round() as u8
        };
        Mixed([mixed(0), mixed(1), mixed(2)])
    }
}

struct Mixed([u8; 3]);

impl Mixed {
    fn write(self, is_exact: bool, out: &mut String) -> std::fmt::Result {
        let [red, green, blue] = self.0;
        if is_exact {
            write!(out, ";2;{red};{green};{blue}")
        } else {
            write!(out, ";5;{}", self.nearest())
        }
    }

    /// The nearest of the 24 greys and the 216 colours of the palette.
    fn nearest(&self) -> u8 {
        const STEPS: [i32; 6] = [0, 95, 135, 175, 215, 255];
        let [red, green, blue] = self.0.map(i32::from);
        let distance = |other: [i32; 3]| {
            let [r, g, b] = other;
            (r - red).pow(2) + (g - green).pow(2) + (b - blue).pow(2)
        };
        let greys = (0..24).map(|index| (232 + index, [8 + index * 10; 3]));
        let colors = (0..216).map(|index| {
            let step = |part: i32| STEPS[(part % 6) as usize];
            (16 + index, [step(index / 36), step(index / 6), step(index)])
        });
        let nearest = greys.chain(colors).min_by_key(|(_, it)| distance(*it));
        nearest.map_or(0, |(index, _)| index as u8)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ground(background: f32, text: f32, is_exact: bool) -> Ink {
        Ink {
            colors: true,
            ground: Some(Ground {
                background: [background; 3],
                text: [text; 3],
                is_exact,
            }),
            paints: false,
        }
    }

    fn behind(ink: Ink, tone: u8) -> String {
        let mut out = String::new();
        ink.behind(Color::Tone(tone), &mut out);
        out
    }

    #[test]
    fn tones_lie_between_the_background_and_the_text() {
        assert_eq!(behind(ground(0.0, 1.0, true), 20), ";48;2;51;51;51");
        assert_eq!(behind(ground(1.0, 0.0, true), 20), ";48;2;204;204;204");
        assert_eq!(behind(ground(0.0, 1.0, false), 20), ";48;5;236");
    }

    #[test]
    fn without_knowing_the_background_nothing_is_put_behind_text() {
        let ink = Ink::plain(true);
        assert_eq!(behind(ink, 20), "");
        let mut out = String::new();
        ink.text(Color::Tone(MUTED), &mut out);
        assert_eq!(out, ";2");
    }
}
