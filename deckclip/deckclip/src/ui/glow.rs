//! What moves while something goes on: a light that runs through words.

use std::time::Duration;

use unicode_segmentation::UnicodeSegmentation;

use crate::term::{width, Color, Line, Style};

/// How often something that moves is drawn.
pub const FRAME: Duration = Duration::from_millis(50);
/// How long the light takes from one cell to the next.
const STEP: f32 = 0.045;
/// How many cells it reaches to either side.
const REACH: f32 = 4.0;
/// How long the colours take from rose to teal and back.
const ROUND: f32 = 3.2;

/// Where between rose and teal the time is.
pub fn hue(at: Duration) -> u8 {
    let turn = at.as_secs_f32() / ROUND * std::f32::consts::TAU;
    (50.0 - 50.0 * turn.cos()) as u8
}

/// A drop that swells and shrinks.
pub fn drop(at: Duration) -> Line {
    const SHAPES: [&str; 6] = ["·", "∙", "•", "●", "•", "∙"];
    let shape = SHAPES[(at.as_millis() / 130) as usize % SHAPES.len()];
    Line::styled(
        shape,
        Style::color(Color::Deck {
            hue: hue(at),
            glow: 0,
        }),
    )
}

/// Words with a light that runs through them, from time to time.
pub fn glowing(text: &str, at: Duration) -> Line {
    let cells = width(text) as f32;
    // Between two runs there is a moment without it.
    let light = (at.as_secs_f32() / STEP) % (cells + 2.0 * REACH + 14.0) - REACH;
    let mut line = Line::new();
    let mut column = 0.0;
    for cluster in text.graphemes(true) {
        let cell = width(cluster) as f32;
        let distance = (column + cell / 2.0 - light).abs();
        let glow = ((1.0 - distance / REACH).max(0.0) * 100.0) as u8;
        let hue = hue(at + Duration::from_secs_f32(column * 0.05));
        // Steps, so that neighbours share their colour and little has to be sent.
        let (hue, glow) = (hue / 10 * 10, glow / 20 * 20);
        line.push(cluster, Style::color(Color::Deck { hue, glow }));
        column += cell;
    }
    line
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_light_moves_and_the_words_stay() {
        let text = "Searching 剪贴板";
        let frames: Vec<Line> = (0..40).map(|index| glowing(text, FRAME * index)).collect();
        assert!(frames.iter().all(|line| line.text() == text));
        assert!(frames.windows(2).filter(|pair| pair[0] != pair[1]).count() > 20);
        assert_eq!(hue(Duration::ZERO), 0);
    }
}
