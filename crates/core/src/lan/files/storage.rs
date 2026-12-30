//! Maintenance only owns unfinished inbox artifacts. Completed receipts,
//! source files, queued copies and unknown entries are never purge targets.
use super::*;
use std::time::SystemTime;

static RECEIVING: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());
pub(super) struct Receiving(PathBuf);
impl Receiving {
    pub(super) fn new(root: &Path) -> Self {
        RECEIVING.lock().unwrap().push(root.to_owned());
        Self(root.to_owned())
    }
}
impl Drop for Receiving {
    fn drop(&mut self) {
        let mut roots = RECEIVING.lock().unwrap();
        if let Some(i) = roots.iter().position(|r| r == &self.0) {
            roots.swap_remove(i);
        }
    }
}

fn usage(path: &Path, depth: usize) -> Result<(u64, SystemTime)> {
    let meta = fs::symlink_metadata(path)?;
    let mut stamp = meta.modified()?;
    if !meta.is_dir() {
        return Ok((if meta.is_file() { meta.len() } else { 0 }, stamp));
    }
    ensure!(depth < 64);
    let mut total = 0;
    for child in fs::read_dir(path)? {
        let (size, time) = usage(&child?.path(), depth + 1)?;
        total += size;
        stamp = stamp.max(time);
    }
    Ok((total, stamp))
}

pub fn inspect(dir: &Path, days: i32) -> Result<serde_json::Value> {
    ensure!((-1..=365).contains(&days));
    let root = dir.join("inbox");
    fs::create_dir_all(&root)?;
    ensure!(root.symlink_metadata()?.is_dir());
    let mut bytes = 0;
    let mut removed = 0;
    let mut busy = false;
    let mut errors = 0;
    for entry in fs::read_dir(&root)? {
        let path = entry?.path();
        if !path.file_stem().is_some_and(|s| {
            s.len() == 64 && s.as_encoded_bytes().iter().all(u8::is_ascii_hexdigit)
        }) {
            continue;
        }
        let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
        if !matches!(ext, "resume" | "treepart" | "building" | "part" | "tmp") {
            continue;
        }
        // Check freshness and detach under the same lock used by incoming jobs.
        // Large directory removal happens after unlocking.
        let active = RECEIVING.lock().unwrap();
        let blocked = active.contains(&root);
        if blocked || days < 0 {
            drop(active);
            busy |= blocked;
            bytes += usage(&path, 0).map_or(0, |v| v.0);
            continue;
        }
        let Ok((n, stamp)) = usage(&path, 0) else {
            errors += 1;
            continue;
        };
        if days > 0
            && !stamp
                .elapsed()
                .is_ok_and(|d| d.as_secs() >= days as u64 * 86400)
        {
            bytes += n;
            continue;
        }
        let trash = root.join(format!("{}.tmp", SecretKey::generate().public()));
        if fs::rename(&path, &trash).is_err() {
            errors += 1;
            bytes += n;
            continue;
        }
        drop(active);
        let result = if trash.symlink_metadata()?.is_dir() {
            fs::remove_dir_all(trash)
        } else {
            fs::remove_file(trash)
        };
        if result.is_err() {
            errors += 1;
            bytes += n;
        } else {
            removed += n;
        }
    }
    Ok(
        serde_json::json!({"free":free_space(&root)?,"partial":bytes,"removed":removed,"busy":busy,"errors":errors}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn maintenance_and_admission() {
        let dir = std::env::temp_dir().join(SecretKey::generate().public().to_string());
        let f = Files::new(&dir).unwrap();
        let a = SecretKey::generate().public();
        let b = SecretKey::generate().public();
        let receive = |peer, name: &str| f.begin(peer, name.into(), 24, Some(oneshot::channel().0));
        let j = receive(a, "A").unwrap();
        assert!(receive(a, "a").is_err());
        let k = receive(a, "b").unwrap();
        assert!(receive(a, "c").is_err());
        let l = receive(b, "A").unwrap();
        assert!(receive(b, "B").is_err());
        assert!(f.begin(a, "A".into(), 24, None).is_ok());
        let key = f.root.join(a.to_string());
        let part = key.with_extension("resume");
        let complete = key.with_extension("data");
        let tree = key.with_extension("treepart");
        fs::create_dir(&tree).unwrap();
        fs::write(tree.join("1"), b"fresh").unwrap();
        fs::write(&part, b"old").unwrap();
        fs::write(&complete, b"keep").unwrap();
        fs::write(f.root.join("unknown.resume"), b"keep").unwrap();
        let old = SystemTime::now() - Duration::from_secs(8 * 86400);
        fs::File::options()
            .write(true)
            .open(&part)
            .unwrap()
            .set_modified(old)
            .unwrap();
        assert_eq!(inspect(&dir, 0).unwrap()["busy"], true);
        assert!(part.exists());
        drop((j, k, l));
        assert_eq!(inspect(&dir, 7).unwrap()["removed"], 3);
        assert!(!part.exists());
        assert!(tree.exists());
        assert_eq!(inspect(&dir, 0).unwrap()["removed"], 5);
        assert!(!tree.exists());
        assert!(complete.exists() && f.root.join("unknown.resume").exists());
        fs::remove_dir_all(dir).unwrap();
    }
}
