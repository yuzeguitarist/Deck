//! Markdown for the terminal: rendered as styled lines, and taken in as a model writes it.

mod highlight;
mod render;
mod stream;
mod table;

pub use render::{code_blocks, render, COPY_CODE};
pub use stream::MarkdownStream;
