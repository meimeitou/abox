"""Check one ABox rehearsal against Android InputDispatcher and ActivityManager."""
import argparse
import json
import re
import sys
from pathlib import Path


def read_events(lines, package):
    name = re.compile(r'(?<![\w.])' + re.escape(package) + r'(?![\w.])')
    delays = []
    anr = crash = False
    for line in lines:
        if not name.search(line) or "Application Not Responding:" in line:
            continue
        if "InputDispatcher:" in line and (match := re.search(r'spent (\d+)ms processing MotionEvent', line)):
            delays.append(int(match[1]))
        if "am_anr" in line or "ANR in " in line or "Input dispatching timed out" in line:
            anr = True
        if "am_crash" in line or "Fatal signal " in line:
            crash = True
    return dict(anr=anr, crash=crash, slowInputMs=delays)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--package", default="com.example.aboxp30lab")
    args = parser.parse_args()
    with args.log.open(errors="replace") as stream:
        result = read_events(stream, args.package)
    print(json.dumps(result))
    sys.exit(int(result["anr"] or result["crash"] or max(result["slowInputMs"], default=0) >= 5000))
