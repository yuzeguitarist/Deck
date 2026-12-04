#![no_main]

use libfuzzer_sys::fuzz_target;

#[path = "../../deckclip/src/commands/chat/input_layout.rs"]
mod input_layout;
#[path = "../../deckclip/src/commands/chat/input_layout_tests.rs"]
mod input_layout_tests;

fuzz_target!(|bytes: &[u8]| {
    let Some(([width, cursor, row, col], text)) = bytes.split_first_chunk::<4>() else {
        return;
    };
    let input = String::from_utf8_lossy(text);
    let width = usize::from(*width % 32);
    let cursor = usize::from(*cursor) % (input.chars().count() + 2);
    input_layout_tests::check_layout(
        &input,
        width,
        cursor,
        (usize::from(*row), usize::from(*col)),
    );
});
