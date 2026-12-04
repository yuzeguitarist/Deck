use super::input_layout::{
    cursor_from_visual_position, move_cursor_vertical, wrapped_input_layout, VerticalDirection,
};
use std::cmp::Reverse;
use std::ops::Range;
use unicode_width::UnicodeWidthChar;

fn scalar_width(ch: char) -> usize {
    UnicodeWidthChar::width(ch)
        .filter(|width| *width > 0)
        .unwrap_or(1)
}

// Model wrapping one logical line at a time, keeping source offsets in Unicode scalars.
fn reference_rows(scalars: &[char], width: usize) -> Vec<Range<usize>> {
    let mut rows = Vec::new();
    let mut offset = 0;
    for line in scalars.split(|ch| *ch == '\n') {
        let mut start = 0;
        while start < line.len() {
            let mut cells = 0;
            let count = line[start..]
                .iter()
                .enumerate()
                .take_while(|(index, ch)| {
                    cells += scalar_width(**ch);
                    *index == 0 || cells <= width
                })
                .count();
            rows.push(offset + start..offset + start + count);
            start += count;
        }
        if line.is_empty() {
            rows.push(offset..offset);
        }
        offset += line.len() + 1;
    }
    rows
}

fn nearest_offset(scalars: &[char], row: &Range<usize>, col: usize) -> usize {
    let columns = std::iter::once(0).chain(scalars[row.clone()].iter().scan(0, |col, ch| {
        *col += scalar_width(*ch);
        Some(*col)
    }));
    row.clone()
        .chain(std::iter::once(row.end))
        .zip(columns)
        .min_by_key(|(index, x)| (x.abs_diff(col), Reverse(*index)))
        .expect("every row has a cursor position")
        .0
}

pub(super) fn check_layout(input: &str, width: usize, cursor: usize, click: (usize, usize)) {
    let scalars: Vec<_> = input.chars().collect();
    let caret = cursor.min(scalars.len());
    let mut rows = reference_rows(&scalars, width.max(1));
    // At a soft wrap both neighboring rows contain the same scalar offset.
    let mut caret_row = rows
        .iter()
        .rposition(|row| row.start <= caret && caret <= row.end)
        .expect("the caret belongs to a row");
    let mut caret_col = scalars[rows[caret_row].start..caret]
        .iter()
        .map(|ch| scalar_width(*ch))
        .sum::<usize>();
    if caret_col >= width.max(1) && caret == rows[caret_row].end {
        caret_row += 1;
        rows.insert(caret_row, caret..caret);
        caret_col = 0;
    }

    let actual = wrapped_input_layout(input, cursor, width);
    assert_eq!(
        (actual.cursor_row, actual.cursor_col),
        (caret_row, caret_col)
    );
    assert_eq!(actual.rows.len(), rows.len());
    for (row, expected) in actual.rows.iter().zip(&rows) {
        assert_eq!(row.start_char..row.end_char, *expected);
        assert!(row
            .text
            .chars()
            .eq(scalars[expected.clone()].iter().copied()));
    }
    assert_eq!(
        cursor_from_visual_position(&actual, caret_row, caret_col),
        caret
    );
    let (row, col) = click;
    assert_eq!(
        cursor_from_visual_position(&actual, row, col),
        nearest_offset(&scalars, &rows[row.min(rows.len() - 1)], col),
    );
    for (delta, direction) in [(-1, VerticalDirection::Up), (1, VerticalDirection::Down)] {
        let target = caret_row.checked_add_signed(delta);
        let expected = match target.and_then(|index| rows.get(index)) {
            Some(row) => nearest_offset(&scalars, row, caret_col),
            None if delta < 0 => rows[caret_row].start,
            None => rows[caret_row].end,
        };
        assert_eq!(
            move_cursor_vertical(input, cursor, width, direction),
            expected
        );
    }
}

#[test]
fn exhaustive_small_layouts_match_reference() {
    const ALPHABET: [char; 5] = ['a', '界', '\u{301}', '\n', '\t'];
    let mut inputs = vec![String::new()];
    let mut level = inputs.clone();
    for _ in 0..4 {
        level = level
            .iter()
            .flat_map(|prefix| ALPHABET.map(|ch| format!("{prefix}{ch}")))
            .collect();
        inputs.extend(level.iter().cloned());
    }
    for input in inputs {
        for width in [0, 1, 2, 3, 5, usize::MAX] {
            for cursor in 0..=input.chars().count() + 1 {
                for click in [(0, 1), (cursor, width), (usize::MAX, usize::MAX)] {
                    check_layout(&input, width, cursor, click);
                }
            }
        }
    }
}
