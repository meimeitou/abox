#!/usr/bin/env python3
"""Exercise the headless binary with two throwaway identities and public files."""

import argparse
import hashlib
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path


def wait(check, seconds=45, interval=0.15):
    deadline = time.monotonic() + seconds
    last_error = None
    while time.monotonic() < deadline:
        try:
            if value := check():
                return value
        except subprocess.CalledProcessError as exc:
            last_error = exc.stderr
        time.sleep(interval)
    raise TimeoutError(f"{check} timed out, last error {last_error}")


def digest(path):
    hasher = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.digest()


class Peer:
    def __init__(self, binary, root, port, relay):
        self.root = root
        config = root / "client.toml"
        self.cmd = [binary, "--config", config, "--json"]
        self.process = None
        self.call("init", "--name", root.name)
        text = config.read_text().replace("listen_port = 17890", f"listen_port = {port}")
        if relay:
            text = text.replace('relay = ""', f"relay = {json.dumps(relay)}")
            text = text.replace("relay_only = false", "relay_only = true")
        config.write_text(text)

    def call(self, *args, stdin="", reject=False):
        result = subprocess.run(
            self.cmd + list(args), input=stdin, text=True, capture_output=True, timeout=120
        )
        if reject:
            assert result.returncode != 0, args
            return
        result.check_returncode()
        if args[0] != "init":
            return json.loads(result.stdout)

    def start(self):
        self.process = subprocess.Popen(self.cmd + ["run"])
        return wait(lambda: self.call("status")["id"])

    def stop(self):
        if self.process and self.process.poll() is None:
            self.process.kill()
            self.process.wait()

    def online(self):
        return next((p for p in self.call("devices") if p["connected"]), None)

    def received(self, file):
        return list((self.root / "state/inbox").glob("*/" + file.name))

    def verify(self, file):
        copies = wait(lambda: self.received(file), seconds=90)
        assert len(copies) == 1 and digest(copies[0]) == digest(file)


def exercise(binary, root, relay):
    left = Peer(binary, root / "left", 28770, relay)
    right = Peer(binary, root / "right", 28771, relay)
    try:
        a, b = left.start(), right.start()
        if relay:
            wait(lambda: left.call("status")["relay_ready"])
            wait(lambda: right.call("status")["relay_ready"])
        route = ["--relay"] if relay else ["--address", "127.0.0.1:28770"]
        right.call("pair", "join", stdin=left.call("pair", *route)["invite"])
        first = wait(lambda: left.call("pair", "pending"))
        second = wait(lambda: right.call("pair", "pending"))
        assert first["peer"] == b and second["peer"] == a
        assert first["code"] == second["code"]
        left.call("pair", "confirm", b, "wrong", reject=True)
        left.call("pair", "confirm", b, second["code"])
        right.call("pair", "confirm", a, first["code"])
        wait(left.online)
        wait(right.online)
        if relay:
            wait(lambda: right.online()["path"] == "relay")
        print("Paired", right.online()["path"], flush=True)

        folder = root / "docs"
        folder.mkdir()
        sample = folder / "public.txt"
        sample.write_text("ABox public test file")
        (folder / "escape").symlink_to(root / "left/client.toml")
        if not relay:
            left.call("admin", "grant", b[:4], reject=True)
            left.call("admin", "grant", b[:12])
            left.call("admin", "publish", "docs", folder)
            left.call("admin", "publish", "private", left.root, reject=True)
            left.call("pause", "true")
            left.call("receive", "false")
            left.stop()
            assert left.start() == a
            wait(left.online)
            wait(right.online)
            policy = left.call("admin", "list")
            assert b in policy["managers"] and "docs" in policy["roots"]
            status = left.call("diagnose")
            assert status["paused"] and not status["receive"]
            left.call("pause", "false")
            left.call("receive", "true")
            left.call("admin", "revoke", b)
            assert not left.call("admin", "list")["managers"]
            print("Management policy and restart checks passed", flush=True)
        assert right.call("ls", a)["rows"] == []
        left.call("share", "add", b, "docs", folder)
        assert right.call("ls", a)["rows"] == [{"id": "docs", "name": "docs"}]
        assert [r["name"] for r in right.call("ls", a, "docs")["rows"]] == [sample.name]
        right.call("get", a, "docs", "escape", reject=True)
        right.call("get", a, "docs", sample.name)
        right.verify(sample)
        if relay:
            left.call("share", "remove", b, "docs")
        else:
            left.call("admin", "unpublish", "docs")
            assert not right.call("ls", a)["rows"]
        right.call("get", a, "docs", sample.name, reject=True)
        for _ in range(2):
            right.call("send", a, sample)
            wait(lambda: not right.call("tasks")["outgoing"])
            left.verify(sample)
        print("Directory access, revocation and duplicate checks passed", flush=True)
        if relay:
            return

        # Poll the partial file directly. Periodic UI snapshots can lag by a second.
        large = root / "sample.bin"
        with large.open("wb") as output:
            for _ in range(160):
                output.write(os.urandom(1024 * 1024))
        right.call("send", a, large)
        inbox = left.root / "state/runtime/lan/inbox"
        wait(lambda: any(f.stat().st_size >= 8 << 20 for f in inbox.glob("*.resume")),
             interval=0.01)
        right.stop()
        assert not left.received(large), "transfer already completed before interruption"
        assert right.start() == b
        left.verify(large)
        completed = next(
            t for t in left.call("tasks")["transfers"]
            if t["name"] == large.name and t["status"] == "complete"
        )
        assert completed["resumed"] > 0, completed
        print("SHA256 matched, resumed bytes", completed["resumed"])
    finally:
        right.stop()
        left.stop()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--relay", help="Test a private HTTPS relay (host:port) instead")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="abox-test-") as temp:
        exercise(args.binary.resolve(), Path(temp).resolve(), args.relay)
