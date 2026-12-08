//! Frames: `DE CC`, the length of what follows as four big-endian bytes, then the bytes.

use thiserror::Error;

pub const MAGIC: [u8; 2] = [0xDE, 0xCC];
pub const HEADER_SIZE: usize = 6;

/// The largest frame either side accepts once the other has proved itself.
pub const MAX_FRAME_SIZE: usize = 16 * 1024 * 1024;

/// The largest frame of the handshake.
pub const MAX_HANDSHAKE_SIZE: usize = 4 * 1024;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum CodecError {
    #[error("not a Deck frame")]
    InvalidMagic,
    #[error("frame of {size} bytes, more than the {limit} allowed")]
    TooLarge { size: usize, limit: usize },
}

/// The header of a frame that carries `length` bytes.
pub fn header(length: usize, limit: usize) -> Result<[u8; HEADER_SIZE], CodecError> {
    if length > limit {
        return Err(CodecError::TooLarge {
            size: length,
            limit,
        });
    }
    let [a, b, c, d] = (length as u32).to_be_bytes();
    Ok([MAGIC[0], MAGIC[1], a, b, c, d])
}

/// The number of bytes the frame starting with `buffer` carries; `None` until its header is complete.
pub fn length(buffer: &[u8], limit: usize) -> Result<Option<usize>, CodecError> {
    if !MAGIC.starts_with(&buffer[..buffer.len().min(MAGIC.len())]) {
        return Err(CodecError::InvalidMagic);
    }
    let Some(header) = buffer.get(..HEADER_SIZE) else {
        return Ok(None);
    };
    let size = u32::from_be_bytes([header[2], header[3], header[4], header[5]]) as usize;
    if size > limit {
        return Err(CodecError::TooLarge { size, limit });
    }
    Ok(Some(size))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_header_reads_back() {
        let header = header(70_000, MAX_FRAME_SIZE).unwrap();
        assert_eq!(length(&header, MAX_FRAME_SIZE), Ok(Some(70_000)));
    }

    #[test]
    fn a_partial_header_waits_for_the_rest() {
        let header = header(5, MAX_FRAME_SIZE).unwrap();
        for end in 0..HEADER_SIZE {
            assert_eq!(length(&header[..end], MAX_FRAME_SIZE), Ok(None));
        }
    }

    #[test]
    fn other_bytes_are_refused_at_once() {
        assert_eq!(length(b"G", 10), Err(CodecError::InvalidMagic));
        assert_eq!(
            length(&[0xDE, 0xCD, 0, 0, 0, 1], 10),
            Err(CodecError::InvalidMagic)
        );
    }

    #[test]
    fn sizes_beyond_the_limit_are_refused_both_ways() {
        let refused = CodecError::TooLarge {
            size: 11,
            limit: 10,
        };
        assert_eq!(header(11, 10), Err(refused));
        let header = header(11, 11).unwrap();
        assert_eq!(
            length(&header, 10),
            Err(CodecError::TooLarge {
                size: 11,
                limit: 10
            })
        );
    }
}
