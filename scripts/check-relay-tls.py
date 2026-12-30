"""Check the relay's public DNS name with SNI and the private CA before a rollout."""

import argparse
import http.client
import ipaddress
import json
from pathlib import Path
import re
import ssl
import sys


def check(host, port, context):
    conn = http.client.HTTPSConnection(host, port, timeout=6, context=context)
    try:
        conn.connect()
        peer = conn.sock.getpeername()[0]
        tls = conn.sock.version()
        conn.request("GET", "/healthz")
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError(f"HTTP {response.status}")
        data = json.loads(response.read(4096))
        if not isinstance(data, dict) or data.get("status") != "ok":
            raise ValueError("unexpected /healthz response")
        print(f"OK {host}:{port} via {peer} {tls} HTTP 200 status=ok")
        return True
    except (OSError, ValueError, http.client.HTTPException) as exc:
        print(f"FAIL {host}:{port} {exc}", file=sys.stderr)
        return False
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, metavar="NAME[:PORT]")
    parser.add_argument("--ca", type=Path,
                        default=Path(__file__).resolve().parents[1] / "target/abox-domain-ca.pem")
    parser.add_argument("--compare-ip", type=ipaddress.ip_address,
                        help="Optional diagnostic control. Never counts as a DNS-name pass.")
    args = parser.parse_args()
    host, sep, raw_port = args.host.partition(":")
    if sep and not re.fullmatch(r"[0-9]{1,5}", raw_port):
        parser.error("invalid HTTPS port")
    port = int(raw_port) if sep else 443
    if not 1 <= port <= 65535:
        parser.error("HTTPS port must be within 1..65535")
    labels = host.split(".")
    if (len(host) > 253 or len(labels) < 2 or
            not re.search("[a-zA-Z]", labels[-1]) or
            not all(re.fullmatch(r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?", label)
                    for label in labels)):
        parser.error("--host must be a DNS name. Use --compare-ip for IP addresses")
    try:
        context = ssl.create_default_context(cafile=str(args.ca))
    except OSError as exc:
        parser.error(f"cannot load {args.ca}: {exc}")
    ok = check(host, port, context)
    if args.compare_ip:
        check(str(args.compare_ip), port, context)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
