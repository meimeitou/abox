//! Local-only reverse deltas. The live SHA-256 object always stays readable by DIR1.
//! Persist the replacement before unlinking anything. A full object wins after a crash.
use anyhow::{Result, ensure};
use data_encoding::HEXLOWER;
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io::{Read, Seek, SeekFrom, Write},
    path::Path,
};

const BLOCK: usize = 1 << 20;
const HEADER: u64 = 4 + 64;

fn valid(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}
fn read(path: &Path) -> Result<File> {
    let mut options = File::options();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.custom_flags(0x0020_0000); // FILE_FLAG_OPEN_REPARSE_POINT
    }
    let f = options.read(true).open(path)?;
    let meta = f.metadata()?;
    ensure!(meta.is_file());
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        ensure!(meta.file_attributes() & 0x400 == 0); // FILE_ATTRIBUTE_REPARSE_POINT
    }
    Ok(f)
}
fn publish(path: &Path, build: impl FnOnce(&mut File) -> Result<bool>) -> Result<bool> {
    let tmp = path.with_extension("building");
    if tmp.try_exists()? {
        fs::remove_file(&tmp)?;
    }
    let mut out = File::options()
        .read(true)
        .write(true)
        .create_new(true)
        .open(&tmp)?;
    let result = (|| {
        if !build(&mut out)? {
            return Ok(false);
        }
        out.sync_all()?;
        fs::rename(&tmp, path)?;
        File::open(path.parent().unwrap())?.sync_all()?;
        Ok(true)
    })();
    if !matches!(result, Ok(true)) {
        let _ = fs::remove_file(tmp);
    }
    result
}
fn compact(dir: &Path, old: &str, base: &str) -> Result<()> {
    let src = dir.join(old);
    let mut a = read(&src)?;
    let mut b = read(&dir.join(base))?;
    let len = a.metadata()?.len();
    if !(2 * BLOCK as u64..=16 << 30).contains(&len) || len != b.metadata()?.len() {
        return Ok(());
    }
    let saved = publish(&src.with_extension("rev"), |out| {
        out.write_all(b"ABR1")?;
        out.write_all(base.as_bytes())?;
        let mut x = vec![0; BLOCK];
        let mut y = vec![0; BLOCK];
        let mut prev = Sha256::new();
        let mut current = Sha256::new();
        let mut written = HEADER;
        for i in 0..len.div_ceil(BLOCK as u64) {
            let n = (len - i * BLOCK as u64).min(BLOCK as u64) as usize;
            a.read_exact(&mut x[..n])?;
            b.read_exact(&mut y[..n])?;
            prev.update(&x[..n]);
            current.update(&y[..n]);
            if x[..n] != y[..n] {
                written += 4 + n as u64;
                if written >= len {
                    return Ok(false);
                }
                out.write_all(&(i as u32).to_le_bytes())?;
                out.write_all(&x[..n])?;
            }
        }
        ensure!(
            HEXLOWER.encode(&prev.finalize()) == old
                && HEXLOWER.encode(&current.finalize()) == base
        );
        Ok(true)
    })?;
    if saved {
        fs::remove_file(src)?;
    }
    Ok(())
}

fn header(file: &mut File) -> Result<String> {
    let mut buf = [0; HEADER as usize];
    file.read_exact(&mut buf)?;
    let id = std::str::from_utf8(&buf[4..])?;
    ensure!(&buf[..4] == b"ABR1" && valid(id));
    Ok(id.to_owned())
}
fn restore(dir: &Path, hash: &str) -> Result<()> {
    ensure!(valid(hash));
    let mut chain = Vec::new();
    let mut id = hash.to_string();
    while !dir.join(&id).try_exists()? {
        ensure!(chain.len() < 64 && !chain.contains(&id));
        let parent = header(&mut read(&dir.join(&id).with_extension("rev"))?)?;
        chain.push(id);
        id = parent;
    }
    if chain.is_empty() {
        return Ok(());
    }
    let mut base = read(&dir.join(id))?;
    let size = base.metadata()?.len();
    ensure!(size <= 16 << 30);
    publish(&dir.join(hash), |out| {
        ensure!(std::io::copy(&mut base, out)? == size);
        let mut buf = vec![0; BLOCK];
        for child in chain.iter().rev() {
            let mut patch = read(&dir.join(child).with_extension("rev"))?;
            header(&mut patch)?;
            let end = patch.metadata()?.len();
            ensure!(end < size);
            while patch.stream_position()? < end {
                let mut index = [0; 4];
                patch.read_exact(&mut index)?;
                let offset = u32::from_le_bytes(index) as u64 * BLOCK as u64;
                ensure!(offset < size);
                let data = &mut buf[..(size - offset).min(BLOCK as u64) as usize];
                patch.read_exact(data)?;
                out.seek(SeekFrom::Start(offset))?;
                out.write_all(data)?;
            }
        }
        out.rewind()?;
        let mut digest = Sha256::new();
        loop {
            let n = out.read(&mut buf)?;
            if n == 0 {
                break;
            }
            digest.update(&buf[..n]);
        }
        ensure!(HEXLOWER.encode(&digest.finalize()) == hash);
        Ok(true)
    })?;
    Ok(())
}

#[derive(serde::Deserialize)]
struct Job {
    dir: std::path::PathBuf,
    restore: Option<String>,
    #[serde(default)]
    current: BTreeSet<String>,
    #[serde(default)]
    history: BTreeMap<String, String>,
}
pub fn run(json: &str) -> Result<()> {
    let Job {
        dir,
        restore: requested,
        current,
        history,
    } = serde_json::from_str(json)?;
    ensure!(
        dir.is_absolute()
            && dir.file_name().is_some_and(|v| v == "objects")
            && dir.symlink_metadata()?.is_dir()
    );
    if let Some(hash) = requested {
        return restore(&dir, &hash);
    }
    ensure!(current.iter().chain(history.keys()).all(|s| valid(s)));
    // Materialize any live version that would outlast its parent before pruning it.
    let mut obsolete = vec![];
    for e in fs::read_dir(&dir)? {
        let path = e?.path();
        if path.extension().is_none_or(|ext| ext != "rev") {
            continue;
        }
        let Some(hash) = path
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| valid(s))
        else {
            continue;
        };
        if !history.contains_key(hash) && !current.contains(hash) {
            obsolete.push(path);
            continue;
        }
        if !dir.join(hash).try_exists()? {
            let parent = header(&mut read(&path)?)?;
            if current.contains(hash)
                || (!history.contains_key(&parent) && !current.contains(&parent))
            {
                restore(&dir, hash)?;
            } else {
                continue;
            }
        }
        obsolete.push(path);
    }
    for path in obsolete {
        fs::remove_file(path)?;
    }
    for (old, base) in history {
        if current.contains(&base) && !current.contains(&old) && dir.join(&old).try_exists()? {
            compact(&dir, &old, &base)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    fn put(dir: &Path, data: &[u8]) -> String {
        let id = HEXLOWER.encode(&Sha256::digest(data));
        fs::write(dir.join(&id), data).unwrap();
        id
    }
    #[test]
    fn roundtrip_chain_tail_expiry_and_damage() -> Result<()> {
        let root = std::env::temp_dir().join(iroh::SecretKey::generate().public().to_string());
        let dir = root.join("objects");
        fs::create_dir_all(&dir)?;
        let mut buf = vec![1; BLOCK * 3 + 11];
        let a = put(&dir, &buf);
        buf[BLOCK] = 2;
        let b = put(&dir, &buf);
        buf[BLOCK * 3] = 3;
        let c = put(&dir, &buf);
        compact(&dir, &a, &b)?;
        compact(&dir, &b, &c)?;
        let patch = dir.join(&a).with_extension("rev");
        let data = fs::read(&patch)?;
        assert!(data.len() < BLOCK + 100);
        assert!(!dir.join(&a).exists());
        fs::write(&patch, &data[..data.len() - 1])?;
        assert!(restore(&dir, &a).is_err());
        assert!(!dir.join(&a).exists());
        fs::write(&patch, &data)?;
        restore(&dir, &a)?;
        assert_eq!(fs::read(dir.join(&a))?, vec![1; buf.len()]);
        fs::remove_file(dir.join(&a))?;
        run(&json!({"dir":dir,"current":[c],"history":{(a.clone()):""}}).to_string())?;
        assert!(dir.join(a).exists());
        assert!(!dir.join(b).with_extension("rev").exists());
        assert!(restore(&dir, "../x").is_err());
        fs::remove_dir_all(root)?;
        Ok(())
    }
}
