#![no_main]

use libfuzzer_sys::fuzz_target;

#[path = "../../deckclip/src/commands/chat/input_layout.rs"]
mod input_layout;
#[path = "../../deckclip/src/commands/chat/input_layout_tests.rs"]
mod input_layout_tests;

fuzz_target!(|bytes: &[u8]| {
    let Some(([width, cursor, row, column], text)) = bytes.split_first_chunk::<4>() else {
        return;
    };
    // The composer turns the line breaks of other systems into its own before they get here.
    let text = String::from_utf8_lossy(text).replace('\r', "\n");
    input_layout_tests::check_layout(
        &text,
        usize::from(*width % 32),
        usize::from(*cursor),
        (usize::from(*row), usize::from(*column)),
    );
});
