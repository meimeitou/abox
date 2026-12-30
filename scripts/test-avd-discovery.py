"""Exercise real bidirectional discovery without provisioning trust or peer IDs.

Run with adb on PATH and a running ARM64 emulator. Build the debug lan
example for macOS and aarch64-linux-android first (see README).
"""
import os
import pathlib
import signal
import subprocess
import tempfile
import time
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
SERIAL = os.environ.get("ANDROID_SERIAL", "emulator-5554")
ADB = ["adb", "-s", SERIAL]


def state(proc):
    print("state", file=proc.stdin, flush=True)
    own = None
    found = set()
    for line in proc.stdout:
        if line.startswith("id="):
            own = line.split()[0][3:]
        elif line.startswith("peer=") and "nearby=true" in line:
            found.add(line.split()[0][5:])
        elif line.strip() == "end" and own is not None:
            return own, found
    raise RuntimeError("lan exited before reporting discovery state")


def check(host, guest):
    for attempt in range(1, 17):
        time.sleep(1)
        mac, mac_sees = state(host)
        avd, avd_sees = state(guest)
        print(f"{attempt}s Mac sees AVD={avd in mac_sees}, AVD sees Mac={mac in avd_sees}", flush=True)
        if mac and avd and mac != avd and avd in mac_sees and mac in avd_sees:
            return
    raise RuntimeError("bidirectional discovery failed")


def timeout(signum, frame):
    raise TimeoutError("lan did not finish reporting discovery state")


def main():
    if not SERIAL.startswith("emulator-") or not SERIAL[9:].isdigit():
        raise ValueError("Set ANDROID_SERIAL to a local emulator serial")
    subprocess.run(ADB + ["emu", "avd", "name"], check=True)
    remote = "/data/local/tmp/abox-discovery-" + uuid.uuid4().hex
    subprocess.run(ADB + ["shell", "mkdir", remote], check=True)
    try:
        guest_bin = ROOT / "target/aarch64-linux-android/debug/examples/lan"
        subprocess.run(ADB + ["push", str(guest_bin), remote + "/lan"], check=True)
        subprocess.run(ADB + ["shell", "chmod", "700", remote + "/lan"], check=True)
        with tempfile.TemporaryDirectory() as directory:
            commands = [
                [str(ROOT / "target/debug/examples/lan"), directory],
                ADB + ["shell", "-T", remote + "/lan", remote + "/state"],
            ]
            clients = []
            try:
                for command in commands:
                    clients.append(subprocess.Popen(command, stdin=subprocess.PIPE,
                                                    stdout=subprocess.PIPE, text=True))
                signal.signal(signal.SIGALRM, timeout)
                signal.alarm(30)
                check(*clients)
            finally:
                signal.alarm(0)
                for client in clients:
                    client.stdin.close()
                    try:
                        client.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        client.kill()
                        client.wait()
    finally:
        subprocess.run(ADB + ["shell", "rm", "-rf", remote], check=True)


if __name__ == "__main__":
    main()
