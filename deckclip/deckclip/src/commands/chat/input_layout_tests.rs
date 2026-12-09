use super::input_layout::InputLayout;
use std::ops::Range;
use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

fn cells(text: &str) -> usize {
    let width = |character: &str| match character {
        "\t" => 4,
        other => other.width().max(1),
    };
    text.graphemes(true).map(width).sum()
}

/// The places between the characters of a line, with its start and end.
fn places(line: &str) -> Vec<usize> {
    let starts = line.grapheme_indices(true).map(|(at, _)| at);
    starts.chain([line.len()]).collect()
}

/// Whether a row may end at `at` without breaking a word.
fn is_between_words(line: &str, at: usize) -> bool {
    let before = line[..at].graphemes(true).next_back();
    let after = line[at..].graphemes(true).next();
    let is_wide = |character: &str| character.width() > 1;
    before.is_some_and(|it| it == " " || it == "\t" || is_wide(it)) || after.is_some_and(is_wide)
}

/// Each row is the longest beginning of what is left of its line that fits and ends between words,
/// or else the longest that fits. The first character of a row always fits.
fn reference_rows(text: &str, width: usize) -> Vec<Range<usize>> {
    let mut rows = Vec::new();
    let mut offset = 0;
    for line in text.split('\n') {
        let places = places(line);
        let mut start = 0;
        loop {
            let first = line[start..].graphemes(true).next().map_or(0, str::len);
            let fits = |end: &usize| {
                let mut row = &line[start..*end];
                while let Some(" " | "\t") = row.graphemes(true).next_back() {
                    row = &row[..row.len() - 1];
                }
                row.len() <= first || cells(row) <= width
            };
            let rest = places.iter().copied().filter(|end| *end > start);
            let ends: Vec<usize> = rest.take_while(fits).collect();
            let is_end = |at: &&usize| **at == line.len() || is_between_words(line, **at);
            let longest = ends.iter().rev().find(is_end).or(ends.last());
            let end = longest.copied().unwrap_or(start);
            rows.push(offset + start..offset + end);
            start = end;
            if start == line.len() {
                break;
            }
        }
        offset += line.len() + 1;
    }
    rows
}

pub(super) fn check_layout(text: &str, width: usize, cursor: usize, click: (usize, usize)) {
    let layout = InputLayout::new(text, width);
    let width = width.max(2);
    let rows = reference_rows(text, width);
    assert_eq!(layout.rows, rows, "{text:?} in {width}");

    let all: Vec<usize> = places(text);
    let cursor = all[cursor % all.len()];
    let row = rows.iter().rposition(|row| row.start <= cursor).unwrap();
    let column = cells(&text[rows[row].start..cursor]).min(width);
    assert_eq!(
        layout.position(cursor),
        (row, column),
        "{text:?} in {width}"
    );

    let (row, column) = (click.0 % rows.len(), click.1);
    let goes_on = rows
        .get(row + 1)
        .is_some_and(|next| next.start == rows[row].end);
    let Range { start, end } = rows[row];
    let nearest = all
        .iter()
        .filter(|at| (start..=end).contains(at) && !(goes_on && **at == end && end > start))
        .min_by_key(|at| {
            (
                cells(&text[start..**at]).abs_diff(column),
                std::cmp::Reverse(**at),
            )
        });
    assert_eq!(
        Some(&layout.offset(row, column)),
        nearest,
        "{text:?} in {width}"
    );
}

#[test]
fn exhaustive_small_layouts_match_reference() {
    const ALPHABET: [char; 6] = ['a', ' ', '界', '\u{301}', '\n', '\t'];
    let mut texts = vec![String::new()];
    let mut level = texts.clone();
    for _ in 0..5 {
        level = level
            .iter()
            .flat_map(|prefix| ALPHABET.map(|character| format!("{prefix}{character}")))
            .collect();
        texts.extend(level.iter().cloned());
    }
    for text in texts {
        for width in [0, 2, 3, 5, usize::MAX] {
            for cursor in 0..=text.graphemes(true).count() {
                for click in [(cursor, 2), (cursor + 1, width)] {
                    check_layout(&text, width, cursor, click);
                }
            }
        }
    }
}

#[test]
fn unusual_characters_match_reference() {
    let texts = [
        // Characters wider than a row.
        "\u{1100}\u{1100}",
        "a \u{1100}\u{1100}\u{1100} \tb",
        "क्ष्म界",
        // A space that is part of the character before it.
        "a\u{601} b",
    ];
    for text in texts {
        for width in 0..8 {
            for cursor in 0..=text.graphemes(true).count() {
                check_layout(text, width, cursor, (cursor, width));
            }
        }
    }
}
