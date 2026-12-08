//! Deck's icon: four balls of which two flow into each other, one of them rose, one teal. Where the
//! terminal shows pictures it is the real one, elsewhere a thin line around it.

use std::time::Duration;

use crate::term::{Color, Ground, Line, Style};

/// Cells.
pub const WIDTH: usize = 16;
pub const HEIGHT: usize = 8;

const ON_DARK: &[u8] = include_bytes!("../assets/icon-dark.png");
const ON_LIGHT: &[u8] = include_bytes!("../assets/icon-light.png");

/// How long the two take to flow together.
const FLOW: Duration = Duration::from_millis(900);
/// Dots in a cell of Braille.
const ACROSS: usize = 2;
const DOWN: usize = 4;

/// The icon as a PNG, for a dark or a light background.
pub fn picture(ground: Ground) -> &'static [u8] {
    if ground.is_dark() {
        ON_DARK
    } else {
        ON_LIGHT
    }
}

/// Whether the outline still changes.
pub fn is_flowing(age: Duration) -> bool {
    age < FLOW
}

/// The outline `age` after it came up.
pub fn outline(age: Duration) -> Vec<Line> {
    let share = (age.as_secs_f32() / FLOW.as_secs_f32()).min(1.0);
    // Fast at first, then it settles.
    let flow = 1.0 - (1.0 - share).powi(3);
    (0..HEIGHT)
        .map(|row| {
            let mut line = Line::new();
            for column in 0..WIDTH {
                let (text, style) = cell(column, row, flow);
                line.push(text, style);
            }
            line
        })
        .collect()
}

fn cell(column: usize, row: usize, flow: f32) -> (String, Style) {
    // The bits of the dots, row by row.
    const BITS: [[u32; ACROSS]; DOWN] = [[0x01, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]];
    const COLORS: [Color; 3] = [Color::ROSE, Color::TEAL, Color::Tone(72)];
    let mut dots = 0;
    let mut count = [0; COLORS.len()];
    for (down, bits) in BITS.iter().enumerate() {
        for (across, bit) in bits.iter().enumerate() {
            let x = (column * ACROSS + across) as f32 + 0.5;
            let y = (row * DOWN + down) as f32 + 0.5;
            if let Some(shape) = shape_at(x, y, flow) {
                dots |= bit;
                count[shape] += 1;
            }
        }
    }
    if dots == 0 {
        return (" ".into(), Style::PLAIN);
    }
    let shape = (0..COLORS.len())
        .max_by_key(|index| count[*index])
        .unwrap_or(0);
    let text = char::from_u32(0x2800 + dots).unwrap_or(' ').to_string();
    (text, Style::color(COLORS[shape]))
}

/// The shape whose edge a dot is on.
fn shape_at(x: f32, y: f32, flow: f32) -> Option<usize> {
    let side = (WIDTH * ACROSS) as f32;
    let ball =
        |cx: f32, cy: f32, radius: f32| ((x - cx).powi(2) + (y - cy).powi(2)).sqrt() - radius;
    // They come from further apart.
    let apart = (1.0 - flow) * 1.5;
    let upper = ball(side * 0.755 + apart, side * 0.245 - apart, 7.2);
    let lower = ball(side * 0.245 - apart, side * 0.755 + apart, 7.2);
    let small = 5.8 * (0.6 + 0.4 * flow);
    let shapes = [
        ball(side * 0.2, side * 0.2, small),
        ball(side * 0.8, side * 0.8, small),
        joined(upper, lower, 0.5 + 20.5 * flow),
    ];
    // Just inside of it, so that the line is one dot wide.
    shapes
        .into_iter()
        .position(|distance| (-1.0..0.0).contains(&distance))
}

/// The distance to two shapes that flow into each other where they are closer than `reach`.
fn joined(a: f32, b: f32, reach: f32) -> f32 {
    let near = (reach - (a - b).abs()).max(0.0) / reach;
    a.min(b) - near * near * reach * 0.25
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_outline_has_its_size_and_comes_to_rest() {
        let rest = outline(FLOW);
        assert_eq!(rest.len(), HEIGHT);
        assert!(rest.iter().all(|line| line.width() == WIDTH));
        assert_eq!(rest, outline(FLOW * 3));
        assert_ne!(rest, outline(FLOW / 4));
    }

    #[test]
    fn there_is_a_picture_for_either_background() {
        for is_dark in [true, false] {
            let png = picture(Ground::usual(is_dark, true));
            assert!(png.starts_with(b"\x89PNG"));
        }
        assert_ne!(ON_DARK, ON_LIGHT);
    }
}
