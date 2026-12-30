"""Resume the pinned Windows box in ~/Downloads, verify it before import."""
import concurrent.futures
import fcntl
import hashlib
import os
from pathlib import Path
import subprocess
import time

URL = ("https://images.packer.gusztavvargadr.me/windows-11-25h2-professional/"
       "2611.0.0/virtualbox/arm64/vagrant.box")
SHA256 = "75e1d9062b758618e42cbc528679a070df5eef23d60f13418c208998bf1d95df"
SIZE = 17_700_981_571
CHUNK = 4 * 1024**2
ROOT = Path.home() / "Downloads" / "abox-arm-lab"
BOX = ROOT / "win11-2611-arm64.box"


def fetch(fd, index):
    start = index * CHUNK
    end = min(SIZE, start + CHUNK) - 1
    for attempt in range(10):
        result = subprocess.run([
            "curl", "-fsSL", "--proto", "=https", "--max-time", "900",
            "--speed-time", "30", "--speed-limit", "2048", "--max-filesize",
            str(CHUNK), "-r", f"{start}-{end}", URL,
        ], stdout=subprocess.PIPE)
        if result.returncode == 0 and len(result.stdout) == end - start + 1:
            if os.pwrite(fd, result.stdout, start) != len(result.stdout):
                raise IOError("Short write")
            return index
        time.sleep(2 + 2 * attempt)
    raise IOError(f"Failed to download chunk {index}")


def download():
    if BOX.exists():
        return
    temp = BOX.with_suffix(".partial")
    log = ROOT / "completed.txt"
    completed = set(log.read_text().splitlines()) if log.exists() and temp.exists() else set()
    count = (SIZE + CHUNK - 1) // CHUNK
    with temp.open("r+b" if temp.exists() else "w+b") as out, log.open("a") as journal:
        with concurrent.futures.ThreadPoolExecutor(12) as pool:
            jobs = [pool.submit(fetch, out.fileno(), i)
                    for i in range(count) if str(i) not in completed]
            for n, job in enumerate(concurrent.futures.as_completed(jobs), len(completed) + 1):
                print(job.result(), file=journal, flush=True)
                if n % 10 == 0:
                    print(f"Windows ARM64: {n}/{count} chunks", flush=True)
    digest = hashlib.sha256()
    with temp.open("rb") as source:
        for block in iter(lambda: source.read(CHUNK), b""):
            digest.update(block)
    if digest.hexdigest() != SHA256:
        raise ValueError("Box SHA256 mismatch. Do not import this file.")
    temp.rename(BOX)
    print("Verified", BOX)


if __name__ == "__main__":
    ROOT.mkdir(mode=0o700, exist_ok=True)
    with (ROOT / "download.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        download()
