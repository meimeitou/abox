pub const ABI_VERSION: u32 = 5;

#[cfg(feature = "lan")]
pub mod lan;

/// Verify a completed local copy against the manifest independently of transport.
#[cfg(feature = "lan")]
pub fn file_sha256(path: &std::path::Path) -> std::io::Result<String> {
    use sha2::{Digest, Sha256};
    use std::io::Read;
    let mut file = std::fs::File::open(path)?;
    let mut hash = Sha256::new();
    let mut buf = vec![0; 512 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            return Ok(data_encoding::HEXLOWER.encode(&hash.finalize()));
        }
        hash.update(&buf[..n]);
    }
}
