//! One approved immutable object per stream. The receiver's basis and file
//! paths never leave this device. No arbitrary block-addressed reads.
use super::*;
use sha2::{Digest, Sha256};
use std::io::SeekFrom;
use std::path::Path;
use tokio::fs::File;
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};

const BLOCK: usize = 1024 * 1024;
const WORK: Duration = Duration::from_secs(300);

fn length(size: u64, i: usize) -> usize {
    (size - i as u64 * BLOCK as u64).min(BLOCK as u64) as usize
}

async fn manifest(f: &mut File, size: u64) -> Result<Vec<u8>> {
    let mut data = vec![0; BLOCK];
    let mut hashes = Vec::new();
    for i in 0..size.div_ceil(BLOCK as u64) as usize {
        let buf = &mut data[..length(size, i)];
        f.read_exact(buf).await?;
        hashes.extend_from_slice(blake3::hash(buf).as_bytes());
    }
    Ok(hashes)
}

pub(super) async fn send(
    path: &Path,
    size: u64,
    mut tx: SendStream,
    mut rx: RecvStream,
) -> Result<()> {
    ensure!(path.symlink_metadata()?.is_file());
    let mut file = File::open(path).await?;
    ensure!(file.metadata().await?.len() == size);
    tx.write_all(&[5]).await?;
    let hashes = manifest(&mut file, size).await?;
    timeout(WAIT, tx.write_all(&hashes)).await??;
    let mut need = vec![0; hashes.len() / 32];
    timeout(WORK, rx.read_exact(&mut need)).await??;
    ensure!(need.iter().all(|n| *n <= 1));
    let mut data = vec![0; BLOCK];
    file.rewind().await?;
    let mut next = 0;
    for (i, n) in need.into_iter().enumerate() {
        if n == 0 {
            continue;
        }
        if i != next {
            file.seek(SeekFrom::Start((i * BLOCK) as u64)).await?;
        }
        let buf = &mut data[..length(size, i)];
        file.read_exact(buf).await?;
        timeout(WORK, tx.write_all(buf)).await??;
        next = i + 1;
    }
    tx.finish()?;
    Ok(())
}

// Recheck the actual bytes on every resume. There is no trusted bitmap on
// disk. A partial write or a corrupt basis just makes the block missing.
async fn reuse(file: &mut File, basis: Option<&Path>, hashes: &[u8], size: u64) -> Result<Vec<u8>> {
    let mut need = vec![1; hashes.len() / 32];
    let mut buf = vec![0; BLOCK];
    let have = file.metadata().await?.len();
    for (i, h) in hashes.as_chunks::<32>().0.iter().enumerate() {
        let n = length(size, i);
        if (i * BLOCK + n) as u64 > have {
            break;
        }
        file.read_exact(&mut buf[..n]).await?;
        if blake3::hash(&buf[..n]).as_bytes() == h {
            need[i] = 0;
        }
    }
    if let Some(path) = basis
        && need.contains(&1)
        && path.is_file()
    {
        let mut prior = File::open(path).await?;
        let total = prior.metadata().await?.len();
        let mut wanted = std::collections::HashMap::<&[u8], Vec<usize>>::new();
        for (i, h) in hashes.as_chunks::<32>().0.iter().enumerate() {
            if need[i] == 1 {
                wanted.entry(h.as_slice()).or_default().push(i);
            }
        }
        for i in 0..total.div_ceil(BLOCK as u64) as usize {
            if wanted.is_empty() {
                break;
            }
            let data = &mut buf[..length(total, i)];
            prior.read_exact(data).await?;
            if let Some(indices) = wanted.remove(blake3::hash(data).as_bytes().as_slice()) {
                for j in indices {
                    ensure!(data.len() == length(size, j));
                    file.seek(SeekFrom::Start((j * BLOCK) as u64)).await?;
                    file.write_all(data).await?;
                    need[j] = 0;
                }
            }
        }
    }
    Ok(need)
}

// A private copy-on-write clone lets us keep unchanged blocks in place.
// Preserve moved-block reuse by indexing the clone and reading moved blocks
// from the immutable basis (never from an already patched destination).
#[cfg(target_vendor = "apple")]
fn clone_basis(src: &Path, dst: &Path, size: u64) -> bool {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};
    if !src
        .symlink_metadata()
        .is_ok_and(|m| m.is_file() && m.len() == size)
    {
        return false;
    }
    let (Ok(a), Ok(b)) = (
        CString::new(src.as_os_str().as_bytes()),
        CString::new(dst.as_os_str().as_bytes()),
    ) else {
        return false;
    };
    // SAFETY: both C strings remain alive for the entire call. clonefile
    // fails if the destination exists, preserving any interrupted transfer.
    unsafe { libc::clonefile(a.as_ptr(), b.as_ptr(), 0) == 0 }
}

#[cfg(any(target_vendor = "apple", test))]
async fn reuse_clone(file: &mut File, src: &Path, hashes: &[u8], size: u64) -> Result<Vec<u8>> {
    let mut prior = File::open(src).await?;
    let mut buf = vec![0; BLOCK];
    let mut positions = std::collections::HashMap::new();
    let mut need = vec![1; hashes.len() / 32];
    for (i, h) in hashes.as_chunks::<32>().0.iter().enumerate() {
        let data = &mut buf[..length(size, i)];
        file.read_exact(data).await?;
        let digest = *blake3::hash(data).as_bytes();
        positions.insert(digest, i);
        if digest == *h {
            need[i] = 0;
        }
    }
    for (i, h) in hashes.as_chunks::<32>().0.iter().enumerate() {
        if need[i] == 1
            && let Some(&j) = positions.get(h)
            && length(size, i) == length(size, j)
        {
            let data = &mut buf[..length(size, i)];
            prior.seek(SeekFrom::Start((j * BLOCK) as u64)).await?;
            prior.read_exact(data).await?;
            file.seek(SeekFrom::Start((i * BLOCK) as u64)).await?;
            file.write_all(data).await?;
            need[i] = 0;
        }
    }
    Ok(need)
}

pub(super) async fn receive(
    folder: &Path,
    query: &Query,
    basis: Option<String>,
    mut tx: SendStream,
    mut rx: RecvStream,
) -> Result<Value> {
    let size = query.query.parse::<u64>()?;
    let hash = &query.path[0];
    let mut hashes = vec![0; size.div_ceil(BLOCK as u64) as usize * 32];
    timeout(WORK, rx.read_exact(&mut hashes)).await??;
    let tmp = folder.join(format!(".{hash}.resume"));
    let prior = basis.map(|h| folder.join(h));
    #[cfg(target_vendor = "apple")]
    let cloned = prior.as_deref().filter(|src| clone_basis(src, &tmp, size));
    let mut options = File::options();
    #[cfg(unix)]
    options.custom_flags(libc::O_NOFOLLOW);
    #[cfg(windows)]
    options.custom_flags(0x0020_0000); // FILE_FLAG_OPEN_REPARSE_POINT
    let mut file = options
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&tmp)
        .await?;
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        let meta = file.metadata().await?;
        ensure!(meta.is_file() && meta.file_attributes() & 0x400 == 0);
    }
    let need = match prior.as_deref() {
        #[cfg(target_vendor = "apple")]
        Some(src) if cloned.is_some() => reuse_clone(&mut file, src, &hashes, size).await?,
        path => reuse(&mut file, path, &hashes, size).await?,
    };
    tx.write_all(&need).await?;
    tx.finish()?;
    let mut downloaded = 0usize;
    let mut buf = vec![0; BLOCK];
    let mut digest = Sha256::new();
    file.rewind().await?;
    for (i, n) in need.iter().enumerate() {
        let data = &mut buf[..length(size, i)];
        if *n == 1 {
            timeout(WORK, rx.read_exact(data)).await??;
            ensure!(blake3::hash(data).as_bytes() == &hashes[i * 32..][..32]);
            file.write_all(data).await?;
            downloaded += data.len();
        } else {
            file.read_exact(data).await?;
        }
        digest.update(data);
    }
    ensure!(timeout(WAIT, rx.read_to_end(0)).await??.is_empty());
    ensure!(data_encoding::HEXLOWER.encode(&digest.finalize()) == *hash);
    file.flush().await?;
    file.set_len(size).await?;
    file.sync_all().await?;
    drop(file);
    tokio::fs::rename(&tmp, folder.join(hash)).await?;
    Ok(
        json!({"verified":true,"bytes":downloaded,"blocks":need.len(),"requested":need.iter().filter(|&&n|n==1).count(),"metadata":need.len()+hashes.len()}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn repair_partial_and_reuse_moved_blocks() -> Result<()> {
        let root = std::env::temp_dir().join(SecretKey::generate().public().to_string());
        tokio::fs::create_dir(&root).await?;
        let a = vec![1; BLOCK];
        let b = vec![2; BLOCK];
        let c = vec![3; BLOCK];
        let source = root.join("source");
        let prior = root.join("prior");
        let partial = root.join("partial");
        let bytes = [&b[..], &a, &c, b"tail"].concat();
        tokio::fs::write(&source, &bytes).await?;
        tokio::fs::write(&prior, [&a[..], &b].concat()).await?;
        tokio::fs::write(&partial, [&b[..], &c, &c, b"xxxx"].concat()).await?;
        let size = bytes.len() as u64;
        let hashes = manifest(&mut File::open(source).await?, size).await?;
        let mut file = File::options()
            .read(true)
            .write(true)
            .open(&partial)
            .await?;
        assert_eq!(
            reuse(&mut file, Some(&prior), &hashes, size).await?,
            [0, 0, 0, 1]
        );
        file.flush().await?;
        assert_eq!(
            &tokio::fs::read(partial).await?[..3 * BLOCK],
            &bytes[..3 * BLOCK]
        );
        let clone = root.join("clone");
        tokio::fs::write(&clone, [&a[..], &b, &c, b"xxxx"].concat()).await?;
        let mut copy = File::options().read(true).write(true).open(&clone).await?;
        assert_eq!(
            reuse_clone(&mut copy, &prior, &hashes, size).await?,
            [0, 0, 0, 1]
        );
        copy.flush().await?;
        assert_eq!(
            &tokio::fs::read(clone).await?[..3 * BLOCK],
            &bytes[..3 * BLOCK]
        );
        tokio::fs::remove_dir_all(root).await?;
        Ok(())
    }
}
