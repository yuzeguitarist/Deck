//! Whether Deck is behind the socket. Any program the person runs could listen at that path, and
//! deckclip sends clipboard text and API keys over it, so it only talks to the app it ships in.

use std::ffi::{c_int, c_void, CStr};
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};

use tokio::net::UnixStream;

const SOL_LOCAL: c_int = 0;
const LOCAL_PEERTOKEN: c_int = 0x006;
const PATH_SIZE: usize = 4096;

/// Names one running process. Unlike a process id it is never given to another process.
type AuditToken = [u32; 8];

extern "C" {
    fn proc_pidpath_audittoken(token: *mut AuditToken, buffer: *mut c_void, size: u32) -> c_int;
}

/// A deckclip built from source is in no app and accepts any Deck.
pub fn is_deck(stream: &UnixStream) -> bool {
    let Some(app) = containing_app() else {
        return true;
    };
    let expected = app.join("Contents/MacOS/Deck");
    let found = executable_behind(stream);
    if found.as_deref() != Some(expected.as_path()) {
        tracing::warn!(
            "the socket belongs to {found:?}, not {}",
            expected.display()
        );
        return false;
    }
    true
}

fn containing_app() -> Option<PathBuf> {
    let executable = std::env::current_exe().ok()?.canonicalize().ok()?;
    executable
        .ancestors()
        .find(|folder| folder.extension().is_some_and(|it| it == "app"))
        .map(Path::to_path_buf)
}

fn executable_behind(stream: &UnixStream) -> Option<PathBuf> {
    let mut token: AuditToken = [0; 8];
    let mut size = size_of::<AuditToken>() as libc::socklen_t;
    // SAFETY: `token` is as large as `size` says, and the descriptor is open while `stream` lives.
    let status = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            SOL_LOCAL,
            LOCAL_PEERTOKEN,
            (&raw mut token).cast(),
            &raw mut size,
        )
    };
    if status != 0 || size as usize != size_of::<AuditToken>() {
        return None;
    }
    let mut path = [0u8; PATH_SIZE];
    // SAFETY: `path` is as large as the size passed with it.
    let length = unsafe {
        proc_pidpath_audittoken(&raw mut token, path.as_mut_ptr().cast(), PATH_SIZE as u32)
    };
    if length <= 0 {
        return None;
    }
    let path = CStr::from_bytes_until_nul(&path).ok()?.to_str().ok()?;
    Path::new(path).canonicalize().ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::UnixListener;

    #[tokio::test]
    async fn names_the_program_behind_a_socket() {
        let path = std::env::temp_dir().join(format!("deckclip-peer-{}", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).unwrap();
        let (stream, accepted) = tokio::join!(UnixStream::connect(&path), listener.accept());
        let _ = std::fs::remove_file(&path);
        let _other_end = accepted.unwrap();
        let this = std::env::current_exe().unwrap().canonicalize().unwrap();
        assert_eq!(executable_behind(&stream.unwrap()), Some(this));
    }
}
