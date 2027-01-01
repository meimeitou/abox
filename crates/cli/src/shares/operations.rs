//! Operations on one already authorised root, always relative to pinned handles.
use super::*;
use crate::config::Access;
use rustix::fs::{AtFlags, RenameFlags, mkdirat, renameat_with, unlinkat};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::io::Write;

fn names(dir: &File) -> Result<Vec<String>> {
    let mut names = vec![];
    for e in Dir::read_from(dir)? {
        if let Ok(n) = e?.file_name().to_str()
            && visible(n)
        {
            names.push(n.to_owned());
            ensure!(names.len() <= 100000)
        }
    }
    names.sort_unstable();
    Ok(names)
}
fn walk(
    dir: &File,
    parts: &mut Vec<String>,
    budget: &mut usize,
    visit: &mut impl FnMut(&File, &[String], &fs::Metadata) -> Result<bool>,
) -> Result<bool> {
    if parts.len() >= 32 {
        return Ok(true);
    }
    for n in names(dir)? {
        if *budget == 0 {
            return Ok(false);
        }
        *budget -= 1;
        let Ok(f) = child(dir, n.as_ref(), false) else {
            continue;
        };
        let m = f.metadata()?;
        parts.push(n);
        let keep = if m.is_dir() {
            walk(&f, parts, budget, visit)?
        } else {
            visit(&f, parts, &m)?
        };
        parts.pop();
        if !keep {
            return Ok(false);
        }
    }
    Ok(true)
}

pub(crate) fn search(
    share: &Share,
    parts: &[String],
    keyword: &str,
    offset: usize,
    limit: usize,
) -> Result<Value> {
    let term = keyword.to_lowercase();
    let mut rows = vec![];
    let (mut count, mut bytes, mut budget) = (0, 0, 100000);
    let done = walk(
        &resolve(share, parts)?,
        &mut parts.to_vec(),
        &mut budget,
        &mut |_, path, m| {
            let name = path.last().unwrap();
            let ext = name.rsplit_once('.').map(|(_, e)| e).unwrap_or_default();
            let matches = if let Some(kind) = term.strip_prefix("type=") {
                ext.eq_ignore_ascii_case(kind)
            } else if let Some(min) = term.strip_prefix("size>=") {
                m.len() >= min.parse()?
            } else if let Some(since) = term.strip_prefix("since=") {
                m.mtime() >= since.parse()?
            } else {
                name.to_lowercase().contains(&term)
            };
            if !matches {
                return Ok(true);
            }
            count += 1;
            if count <= offset {
                return Ok(true);
            }
            bytes += path.iter().map(String::len).sum::<usize>() + name.len() + 256;
            if rows.len() >= limit || bytes > 150000 {
                return Ok(false);
            }
            rows.push(
                json!({"name":name,"size":m.len(),"modified":m.mtime(),"dir":false,"path":path}),
            );
            Ok(true)
        },
    )?;
    Ok(json!({"rows":rows,"more":!done && budget!=0,"truncated":!done && budget==0}))
}

fn stats(share: &Share, parts: &[String]) -> Result<Value> {
    let (mut count, mut bytes, mut budget, mut hashed) = (0, 0, 100000, 0u64);
    let mut groups: BTreeMap<u64, Vec<Vec<String>>> = BTreeMap::new();
    let done = walk(
        &resolve(share, parts)?,
        &mut parts.to_vec(),
        &mut budget,
        &mut |_, path, m| {
            count += 1;
            bytes += m.len();
            groups.entry(m.len()).or_default().push(path.to_vec());
            Ok(true)
        },
    )?;
    let mut duplicates = 0;
    let mut examples = vec![];
    let mut saved = 0;
    let mut skipped = false;
    for (size, paths) in groups.into_iter().filter(|(_, g)| g.len() > 1) {
        let mut seen = BTreeMap::new();
        for path in paths {
            if size > (512 << 20) - hashed {
                skipped = true;
                continue;
            }
            let mut f = resolve(share, &path)?.take(size + 1);
            let mut h = Sha256::new();
            let mut buf = [0; 65536];
            let mut total = 0;
            loop {
                let n = f.read(&mut buf)?;
                if n == 0 {
                    break;
                }
                h.update(&buf[..n]);
                total += n as u64;
            }
            if total != size {
                skipped = true;
                continue;
            }
            hashed += size;
            let digest = h.finalize();
            if let Some(first) = seen.get(&digest) {
                duplicates += 1;
                saved += size;
                if examples.len() < 12 {
                    examples.push(json!([first, path]))
                }
            } else {
                seen.insert(digest, path);
            }
        }
    }
    Ok(
        json!({"files":count,"size":bytes,"duplicates":duplicates,"duplicateBytes":saved,"examples":examples,"truncated":skipped||!done}),
    )
}
fn split(share: &Share, path: &[String]) -> Result<(File, String)> {
    let (n, dir) = path.split_last().context("empty path")?;
    ensure!(visible(n) && path.len() <= 32);
    Ok((resolve(share, dir)?, n.clone()))
}
fn move_new(from: &File, src: &str, to: &File, dst: &str) -> Result<()> {
    renameat_with(from, src, to, dst, RenameFlags::NOREPLACE)?;
    to.sync_all()?;
    Ok(())
}
fn newfile(parent: &File, name: &str) -> Result<File> {
    Ok(openat(
        parent,
        name,
        OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::CLOEXEC,
        Mode::RUSR | Mode::WUSR,
    )?
    .into())
}
fn trash(share: &Share) -> Result<File> {
    let root = resolve(share, &[])?;
    let folder = format!(".abox-trash-{}", share.peer);
    match mkdirat(&root, folder.as_str(), Mode::RWXU) {
        Ok(()) | Err(rustix::io::Errno::EXIST) => (),
        Err(e) => return Err(e.into()),
    }
    let d = child(&root, folder.as_ref(), true)?;
    ensure!(
        d.metadata()?.uid() == rustix::process::geteuid().as_raw()
            && d.metadata()?.mode() & 0o077 == 0
    );
    Ok(d)
}
fn receipt(dir: &File, id: &str) -> Result<Vec<String>> {
    ensure!(id.len() == 32 && id.bytes().all(|c| c.is_ascii_hexdigit()));
    let f = child(dir, format!("{id}.json").as_ref(), false)?;
    let parts: Vec<String> = serde_json::from_reader(f.take(16384))?;
    ensure!(!parts.is_empty() && parts.len() <= 32 && parts.iter().all(|p| visible(p)));
    Ok(parts)
}
fn modify(
    share: &Share,
    parts: &[String],
    cmd: &Value,
    upload: Option<File>,
    check: impl Fn() -> bool,
) -> Result<Value> {
    let op = cmd["op"].as_str().context("missing operation")?;
    let manage = share.access == Access::Manage;
    ensure!(manage || share.access == Access::Write);
    ensure!(check());
    match op {
        "mkdir" => {
            let (d, n) = split(share, parts)?;
            mkdirat(&d, n.as_str(), Mode::RWXU)?;
        }
        "copy" | "upload" => {
            let mut f = if op == "upload" {
                upload.context("unknown transfer")?
            } else {
                resolve(share, parts)?
            };
            let m = f.metadata()?;
            ensure!(m.is_file() && m.len() <= 16 << 30);
            let dest: Vec<String> = serde_json::from_value(cmd["to"].clone())?;
            let (d, n) = split(share, &dest)?;
            let temp = format!(".abox-{}", token());
            let mut out = newfile(&d, &temp)?;
            let result = (|| -> Result<()> {
                ensure!(io::copy(&mut (&mut f).take(m.len() + 1), &mut out)? == m.len());
                out.sync_all()?;
                ensure!(check());
                move_new(&d, &temp, &d, &n)
            })();
            if result.is_err() {
                let _ = unlinkat(&d, temp.as_str(), AtFlags::empty());
            }
            result?;
        }
        "move" if manage => {
            let (d, n) = split(share, parts)?;
            let _ = child(&d, n.as_ref(), false)?;
            let dest: Vec<String> = serde_json::from_value(cmd["to"].clone())?;
            let (to, name) = split(share, &dest)?;
            move_new(&d, &n, &to, &name)?;
        }
        "trash" if manage => {
            let (d, n) = split(share, parts)?;
            let _ = child(&d, n.as_ref(), false)?;
            let bin = trash(share)?;
            let id = token();
            let mut record = newfile(&bin, &format!("{id}.json"))?;
            record.write_all(&serde_json::to_vec(parts)?)?;
            record.sync_all()?;
            move_new(&d, &n, &bin, &id)?;
            return Ok(json!({"id":id}));
        }
        "bin" if manage => {
            let bin = trash(share)?;
            let mut rows = vec![];
            for id in names(&bin)? {
                if let Ok(path) = receipt(&bin, &id) {
                    rows.push(json!({"id":id,"path":path}));
                    if rows.len() == 20 {
                        break;
                    }
                }
            }
            return Ok(json!({"rows":rows}));
        }
        "restore" if manage => {
            let bin = trash(share)?;
            let id = cmd["id"].as_str().context("missing id")?;
            let (d, n) = split(share, &receipt(&bin, id)?)?;
            move_new(&bin, id, &d, &n)?;
            unlinkat(&bin, format!("{id}.json").as_str(), AtFlags::empty())?;
        }
        _ => bail!("unsupported operation"),
    }
    Ok(json!({"ok":true}))
}
pub fn handle(node: &Node, peer: &str, q: &Value) -> Result<Value> {
    let share = node
        .cfg
        .lock()
        .unwrap()
        .shares
        .iter()
        .find(|s| s.peer == peer && q["root"] == s.id)
        .cloned()
        .context("no access")?;
    let check = || node.cfg.lock().unwrap().shares.contains(&share);
    let path: Vec<String> = serde_json::from_value(q["path"].clone())?;
    let cmd: Value = serde_json::from_str(q["query"].as_str().context("missing command")?)?;
    let mut upload = None;
    match cmd["op"].as_str() {
        Some("preview") => {
            use base64::{Engine, engine::general_purpose::STANDARD};
            use std::io::{Seek, SeekFrom};
            let mut f = resolve(&share, &path)?;
            let meta = f.metadata()?;
            ensure!(meta.is_file() && meta.len() <= 16 << 20);
            let offset = cmd["offset"].as_u64().context("offset")?;
            ensure!(offset < meta.len());
            f.seek(SeekFrom::Start(offset))?;
            let mut bytes = vec![];
            f.take(192 * 1024).read_to_end(&mut bytes)?;
            ensure!(check());
            return Ok(json!({"bytes":STANDARD.encode(bytes),"size":meta.len()}));
        }
        Some("stats") => {
            let r = stats(&share, &path)?;
            ensure!(check());
            return Ok(r);
        }
        Some("send") => {
            ensure!(share.access == Access::Manage);
            let snapshot = node.lan.snapshot();
            let target = snapshot
                .devices
                .iter()
                .find(|p| p.trusted && p.connected && p.id != peer && cmd["target"] == p.id)
                .context("destination offline")?;
            let source = resolve(&share, &path)?;
            let name = path.last().context("missing file")?.clone();
            return crate::transfers::stage_handle(node, target.id.clone(), name, source, check);
        }
        Some("upload") => {
            // Each endpoint assigns a local transfer ID. Match the authenticated
            // receipt by its shared content digest, size, sender and filename.
            ensure!(share.access != Access::Read);
            let digest = cmd["digest"].as_str().context("digest")?;
            ensure!(digest.len() == 64 && digest.bytes().all(|b| b.is_ascii_hexdigit()));
            for _ in 0..20 {
                let snapshot = node.lan.snapshot();
                if let Some(t) = snapshot.transfers.iter().find(|t| {
                    t.peer == peer
                        && t.incoming
                        && t.tree.is_none()
                        && t.status == "complete"
                        && t.digest == digest
                        && cmd["name"] == t.name
                        && cmd["size"] == t.size
                }) {
                    upload = Some(File::open(
                        node.cfg
                            .lock()
                            .unwrap()
                            .lan()
                            .join("inbox")
                            .join(format!("{}.data", t.id)),
                    )?);
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(75));
            }
        }
        _ => {}
    }
    modify(&share, &path, &cmd, upload, check)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn mutations_never_overwrite_or_escape_and_trash_survives_restart() -> Result<()> {
        let path = std::env::temp_dir().canonicalize()?.join(token());
        fs::create_dir(&path)?;
        let mut s = Share {
            path: path.clone(),
            id: "test".into(),
            peer: "a".repeat(64),
            access: Access::Read,
        };
        let file = vec!["file.txt".into()];
        fs::write(path.join("file.txt"), "test")?;
        let copy = json!({"op":"copy","to":["b.txt"]});
        let remove = json!({"op":"trash"});
        assert!(modify(&s, &file, &copy, None, || true).is_err());
        s.access = Access::Write;
        assert!(modify(&s, &file, &remove, None, || true).is_err());
        assert!(modify(&s, &file, &copy, None, || false).is_err());
        modify(&s, &file, &copy, None, || true)?;
        assert!(modify(&s, &file, &copy, None, || true).is_err());
        assert_eq!(stats(&s, &[])?["duplicates"], 1);
        s.access = Access::Manage;
        for path in [json!(["..", "bad"]), json!(["/bad"]), json!([".hidden"])] {
            assert!(modify(&s, &file, &json!({"op":"move","to":path}), None, || true).is_err());
        }
        let stored = modify(&s, &file, &remove, None, || true)?;
        assert!(!path.join("file.txt").exists());
        let restore = json!({"op":"restore","id":stored["id"]});
        fs::write(path.join("file.txt"), "different")?;
        assert!(modify(&s, &[], &restore, None, || true).is_err());
        assert_eq!(fs::read(path.join("file.txt"))?, b"different");
        fs::remove_file(path.join("file.txt"))?;
        let restored: Share = serde_json::from_value(json!(s))?;
        modify(&restored, &[], &restore, None, || true)?;
        assert_eq!(fs::read(path.join("file.txt"))?, b"test");
        assert!(modify(&restored, &[], &restore, None, || true).is_err());
        fs::remove_dir_all(path)?;
        Ok(())
    }
}
