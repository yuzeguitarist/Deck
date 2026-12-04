use unicode_width::UnicodeWidthChar;

#[derive(Debug)]
pub(super) struct WrappedInputRow {
    pub(super) text: String,
    pub(super) start_char: usize,
    pub(super) end_char: usize,
}

#[derive(Debug)]
pub(super) struct WrappedInputLayout {
    pub(super) rows: Vec<WrappedInputRow>,
    pub(super) cursor_row: usize,
    pub(super) cursor_col: usize,
}

pub(super) fn wrapped_input_layout(input: &str, cursor: usize, width: usize) -> WrappedInputLayout {
    let width = width.max(1);
    let cursor = cursor.min(input.chars().count());
    let mut rows = vec![WrappedInputRow {
        text: String::new(),
        start_char: 0,
        end_char: 0,
    }];
    let mut row = 0usize;
    let mut col = 0usize;
    let mut offset = 0usize;
    let mut cursor_row = 0usize;
    let mut cursor_col = 0usize;

    for ch in input.chars() {
        if offset == cursor {
            cursor_row = row;
            cursor_col = col;
        }

        if ch == '\n' {
            rows[row].end_char = offset;
            row += 1;
            rows.push(WrappedInputRow {
                text: String::new(),
                start_char: offset + 1,
                end_char: offset + 1,
            });
            col = 0;
            offset += 1;
            continue;
        }

        let ch_width = char_display_width(ch);
        if !rows[row].text.is_empty() && col + ch_width > width {
            rows[row].end_char = offset;
            row += 1;
            rows.push(WrappedInputRow {
                text: String::new(),
                start_char: offset,
                end_char: offset,
            });
            col = 0;
            if offset == cursor {
                cursor_row = row;
                cursor_col = 0;
            }
        }

        rows[row].text.push(ch);
        col += ch_width;
        offset += 1;
        rows[row].end_char = offset;
    }

    if offset == cursor {
        cursor_row = row;
        cursor_col = col;
    }

    // At a soft wrap the scan has already moved the caret to the next row.
    // At a full line's end the caret needs another row of its own.
    if rows[cursor_row].end_char == cursor && cursor_col >= width {
        rows.insert(
            cursor_row + 1,
            WrappedInputRow {
                text: String::new(),
                start_char: cursor,
                end_char: cursor,
            },
        );
        cursor_row += 1;
        cursor_col = 0;
    }

    WrappedInputLayout {
        rows,
        cursor_row,
        cursor_col,
    }
}

pub(super) fn char_display_width(ch: char) -> usize {
    UnicodeWidthChar::width(ch).unwrap_or(0).max(1)
}

pub(super) fn cursor_from_visual_position(
    layout: &WrappedInputLayout,
    row: usize,
    col: usize,
) -> usize {
    let Some(target_row) = layout.rows.get(row).or_else(|| layout.rows.last()) else {
        return 0;
    };

    let mut best_index = target_row.start_char;
    let mut best_distance = usize::MAX;
    let mut display_col = 0usize;
    let mut char_index = target_row.start_char;

    let mut consider = |candidate_col: usize, candidate_index: usize| {
        let distance = candidate_col.abs_diff(col);
        if distance <= best_distance {
            best_distance = distance;
            best_index = candidate_index;
        }
    };

    consider(0, target_row.start_char);
    for ch in target_row.text.chars() {
        display_col += char_display_width(ch);
        char_index += 1;
        consider(display_col, char_index);
    }

    best_index
}

pub(super) enum VerticalDirection {
    Up,
    Down,
}

pub(super) fn move_cursor_vertical(
    text: &str,
    cursor: usize,
    width: usize,
    direction: VerticalDirection,
) -> usize {
    let layout = wrapped_input_layout(text, cursor, width);
    let target_row = match direction {
        VerticalDirection::Up => layout.cursor_row.saturating_sub(1),
        VerticalDirection::Down => (layout.cursor_row + 1).min(layout.rows.len() - 1),
    };

    if target_row != layout.cursor_row {
        return cursor_from_visual_position(&layout, target_row, layout.cursor_col);
    }

    match direction {
        VerticalDirection::Up => layout.rows[target_row].start_char,
        VerticalDirection::Down => layout.rows[target_row].end_char,
    }
}
