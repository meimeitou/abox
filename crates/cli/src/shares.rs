use crate::{
    config::{Config, Share},
    daemon::{Node, token},
};
use abox_core::lan::clipboard::Action;
use anyhow::{Context, Result, bail, ensure};
use rustix::fs::{Dir, Mode, OFlags, openat};
use serde_json::{Value, json};
use std::{
    fs::{self, File},
    io::{self, Read},
    os::unix::fs::MetadataExt,
    path::Component,
};

pub(crate) mod operations;

fn visible(s: &str) -> bool {
    !s.trim().is_empty()
        && !s.starts_with('.')
        && s.len() <= 240
        && !s.contains(['/', ':', '\\'])
        && !s
            .chars()
            .any(|c| c.is_control() || matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}'))
}

// Walk from / with pinned directory descriptors. Never re-open a checked path by name.
fn child(parent: &File, name: &std::ffi::OsStr, dir: bool) -> Result<File> {
    let flags = OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::NONBLOCK;
    let f = File::from(openat(
        parent,
        name,
        if dir {
            flags | OFlags::DIRECTORY
        } else {
            flags
        },
        Mode::empty(),
    )?);
    let m = f.metadata()?;
    ensure!(m.is_dir() || (m.is_file() && m.nlink() == 1));
    Ok(f)
}
fn resolve(share: &Share, parts: &[String]) -> Result<File> {
    let mut f = File::open("/")?;
    for component in share.path.components() {
        if let Component::Normal(name) = component {
            f = child(&f, name, true)?;
        }
    }
    for part in parts {
        ensure!(visible(part));
        f = child(&f, part.as_ref(), false)?;
    }
    Ok(f)
}

fn list(dir: &File, parts: &[String], offset: usize) -> Result<Value> {
    ensure!(parts.len() < 32);
    let mut names = Vec::new();
    for entry in Dir::read_from(dir)? {
        let entry = entry?;
        if let Ok(name) = entry.file_name().to_str()
            && visible(name)
        {
            names.push(name.to_owned());
            ensure!(names.len() <= 100_000);
        }
    }
    names.sort_unstable();
    let mut rows = Vec::new();
    let mut size = 0;
    for name in names {
        let Ok(file) = child(dir, name.as_ref(), false) else {
            continue;
        };
        let m = file.metadata()?;
        if size < offset {
            size += 1;
            continue;
        }
        let mut path = parts.to_vec();
        path.push(name.clone());
        let row = json!({"name":name,"dir":m.is_dir(),"size":m.len(),"path":path});
        let bytes = serde_json::to_vec(&row)?.len();
        if rows.len() >= 100 || size + bytes > 300 * 1024 {
            return Ok(json!({"rows":rows,"more":true}));
        }
        size += bytes;
        rows.push(row);
    }
    Ok(json!({"rows":rows,"more":false}))
}

fn reply(cfg: &Config, peer: &str, q: &Value) -> Result<Value> {
    let action = q["action"].as_str().context("missing action")?;
    if action == "device_info" {
        let system = fs::read_to_string("/proc/sys/kernel/osrelease")
            .unwrap_or_else(|_| std::env::consts::ARCH.into());
        return Ok(
            json!({"platform":"Linux","system":system.trim().chars().take(64).collect::<String>(),"model":cfg.name,"app":env!("CARGO_PKG_VERSION")}),
        );
    }
    let mut allowed = cfg.shares.iter().filter(|r| r.peer == peer);
    if action == "roots" {
        return Ok(
            json!({"rows":allowed.map(|r|json!({"id":r.id,"name":r.id})).collect::<Vec<_>>()}),
        );
    }
    let share = allowed.find(|r| q["root"] == r.id).context("no access")?;
    let parts: Vec<String> = serde_json::from_value(q["path"].clone())?;
    if action == "search" {
        return operations::search(
            share,
            &parts,
            q["query"].as_str().context("query")?,
            q["offset"].as_u64().unwrap_or_default() as usize,
            100,
        );
    }
    let f = resolve(share, &parts)?;
    if action == "list" {
        let mut page = list(&f, &parts, q["offset"].as_u64().unwrap_or(0) as usize)?;
        page["access"] = json!(share.access);
        return Ok(page);
    }
    let meta = f.metadata()?;
    ensure!(meta.is_file());
    match action {
        "preview" => {
            let mut bytes = Vec::new();
            f.take(32768).read_to_end(&mut bytes)?;
            if bytes.starts_with(b"\x89PNG")
                || bytes.starts_with(&[255, 216, 255])
                || bytes.starts_with(b"%PDF")
            {
                return Ok(
                    json!({"text":format!("{} · {} B · 请下载后打开",parts.last().unwrap(),meta.len()),"binary":true}),
                );
            }
            ensure!(!bytes.contains(&0));
            Ok(json!({"text":String::from_utf8_lossy(&bytes),"truncated":meta.len()>32768}))
        }
        "download" => {
            ensure!(meta.len() <= 16 << 30);
            let id = token();
            let path = cfg.lan().join("outbox").join(&id);
            let mut dst = File::create_new(&path)?;
            if io::copy(&mut f.take(meta.len() + 1), &mut dst).ok() != Some(meta.len()) {
                let _ = fs::remove_file(path);
                bail!("copy failed")
            }
            Ok(json!({"token":id}))
        }
        _ => bail!("unsupported"),
    }
}

pub fn serve(node: &std::sync::Arc<Node>, event: Value) {
    let id = event["id"].as_str().unwrap().to_owned();
    let peer = event["peer"].as_str().unwrap();
    let active = || {
        node.lan.snapshot().devices.iter().any(|p| {
            p.id == peer
                && p.connected
                && p.trusted
                && p.session.as_deref() == event["session"].as_str()
        })
    };
    let op = &event["request"]["action"];
    if op == "agent_rpc" || op == "linux_files" {
        if !active() || !node.lan.clipboard(Action::Pending { id: id.clone() }) {
            return;
        }
        let q = &event["request"];
        let result = if op == "agent_rpc" {
            crate::executor::handle(node, peer, q).unwrap_or_else(|_| json!({"v":1,"denied":true}))
        } else {
            operations::handle(node, peer, q)
                .unwrap_or_else(|_| json!({"error":"没有访问权限、目标已存在或文件不可用"}))
        };
        if active() {
            node.lan.clipboard(Action::Serve { id, result });
        }
        return;
    }
    if event["request"]["action"] == "linux_admin" {
        let result = node.manage(peer, &event);
        node.lan.clipboard(Action::Serve { id, result });
        return;
    }
    let cfg = node.cfg.lock().unwrap().clone();
    let q = &event["request"];
    let mut result = if active() {
        reply(&cfg, peer, q).ok()
    } else {
        None
    };
    let staged = result
        .as_ref()
        .and_then(|v| v["token"].as_str())
        .map(|s| cfg.lan().join("outbox").join(s));
    let current = node.cfg.lock().unwrap();
    if !active()
        || !cfg
            .shares
            .iter()
            .filter(|s| s.peer == peer)
            .eq(current.shares.iter().filter(|s| s.peer == peer))
    {
        result = None
    }
    let sent = result.is_some();
    let accepted = node.lan.clipboard(Action::Serve {
        id,
        result: result.unwrap_or_else(|| json!({"error":"未授权或文件不可用"})),
    });
    if (!accepted || !sent)
        && let Some(path) = staged
    {
        let _ = fs::remove_file(path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn grants_are_scoped_and_paths_cannot_escape() -> Result<()> {
        let tmp = std::env::temp_dir().canonicalize()?.join(token());
        fs::create_dir_all(tmp.join("docs"))?;
        let share = Share {
            id: "docs".into(),
            access: Default::default(),
            peer: "a".repeat(64),
            path: tmp.join("docs"),
        };
        fs::write(tmp.join("secret"), "secret")?;
        fs::write(share.path.join("readme"), "public")?;
        symlink(tmp.join("secret"), share.path.join("escape"))?;
        symlink(&tmp, share.path.join("parent"))?;
        fs::hard_link(tmp.join("secret"), share.path.join("hard"))?;
        for path in [
            vec!["..", "secret"],
            vec!["parent", "secret"],
            vec!["escape"],
            vec!["hard"],
            vec!["/etc/passwd"],
            vec![".hidden"],
        ] {
            assert!(
                resolve(
                    &share,
                    &path.into_iter().map(String::from).collect::<Vec<_>>()
                )
                .is_err()
            );
        }
        let cfg = Config {
            name: "Linux".into(),
            state_dir: tmp.join("private"),
            listen_port: 0,
            relay: String::new(),
            relay_only: false,
            receive: false,
            shares: vec![share.clone()],
            management: Default::default(),
        };
        cfg.validate()?;
        let query = json!({"root":"docs","action":"list","path":[]});
        assert!(reply(&cfg, "b", &query).is_err());
        let rows = reply(&cfg, &share.peer, &query)?;
        assert_eq!(rows["rows"].as_array().unwrap().len(), 1);
        assert_eq!(rows["rows"][0]["name"], "readme");
        let mut invalid = cfg.clone();
        invalid.shares[0].path = tmp.clone();
        assert!(invalid.validate().is_err());
        fs::remove_dir_all(tmp)?;
        Ok(())
    }
}
