//! The file Mirror (ADR-0003): the desktop's small library copied wholesale onto
//! the Companion as opaque blobs, plus the **content hash** that gives each Clip
//! its stable cross-device identity. Two devices hold the same Clip under
//! different row ids and file paths; the hash of the bytes is what they agree on,
//! so [`crate::sync`] can pair "the same Clip" and field-level merge it.

use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

/// Stream a file through SHA-256 and return the hex digest — a Clip's stable,
/// cross-device identity. Read in chunks so a video never loads wholly into RAM.
pub fn content_hash(path: &Path) -> io::Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let read = file.read(&mut buf)?;
        if read == 0 {
            break;
        }
        hasher.update(&buf[..read]);
    }
    Ok(hex(&hasher.finalize()))
}

/// Mirror one video file to `dst`, returning the content hash both devices then
/// store so the copy is recognized as the same Clip.
pub fn mirror_file(src: &Path, dst: &Path) -> io::Result<String> {
    std::fs::copy(src, dst)?;
    content_hash(dst)
}

/// The destination path a Mirrored Clip's video streams into, under `library_dir`
/// and prefixed by the content hash so it is unique and collision-free regardless
/// of the original file name. Ensures the library directory exists. The caller
/// streams the bytes straight to this path (never buffering the whole file).
pub fn clip_path(
    library_dir: &Path,
    content_hash: &str,
    file_name: &str,
) -> io::Result<std::path::PathBuf> {
    std::fs::create_dir_all(library_dir)?;
    Ok(library_dir.join(format!("{content_hash}-{file_name}")))
}

fn hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push_str(&format!("{:02x}", byte));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn temp_with(contents: &[u8]) -> tempfile::NamedTempFile {
        let mut file = tempfile::NamedTempFile::new().unwrap();
        file.write_all(contents).unwrap();
        file.flush().unwrap();
        file
    }

    #[test]
    fn content_hash_is_stable_and_content_sensitive() {
        let a = temp_with(b"the same clip bytes");
        let a_again = temp_with(b"the same clip bytes");
        let other = temp_with(b"a different clip");

        // Same bytes hash the same — the two devices agree on one identity.
        assert_eq!(
            content_hash(a.path()).unwrap(),
            content_hash(a_again.path()).unwrap()
        );
        // Different bytes hash differently — distinct Clips stay distinct.
        assert_ne!(
            content_hash(a.path()).unwrap(),
            content_hash(other.path()).unwrap()
        );
        // A real SHA-256 hex digest.
        assert_eq!(content_hash(a.path()).unwrap().len(), 64);
    }

    #[test]
    fn mirroring_copies_the_bytes_and_returns_their_hash() {
        let src = temp_with(b"clip payload");
        let dir = tempfile::tempdir().unwrap();
        let dst = dir.path().join("mirrored.mp4");

        let hash = mirror_file(src.path(), &dst).unwrap();

        // The copy is byte-identical and carries the source's identity.
        assert_eq!(std::fs::read(&dst).unwrap(), b"clip payload");
        assert_eq!(hash, content_hash(src.path()).unwrap());
    }
}
