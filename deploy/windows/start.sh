#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
box="$HOME/Downloads/abox-arm-lab/win11-2611-arm64.box"
version=2611.0.0
name=gusztavvargadr/windows-11-25h2-professional
checksum=75e1d9062b758618e42cbc528679a070df5eef23d60f13418c208998bf1d95df
command -v VBoxManage
command -v vagrant
vagrant validate
if ! vagrant box list | grep -F "$name " | grep -F virtualbox | grep -F "$version" | grep -q arm64; then
  if [[ ! -f "$box" ]]; then
    echo "Missing verified ARM64 box: $box" >&2
    exit 1
  fi
  metadata=$(mktemp -d)
  trap 'rm -f "$metadata/box.json"; rmdir "$metadata"' EXIT
  python3 - "$box" "$name" "$version" "$checksum" > "$metadata/box.json" <<'PY'
import json, sys
from pathlib import Path
path, name, version, checksum = sys.argv[1:]
provider = dict(name="virtualbox", architecture="arm64", url=Path(path).as_uri(),
                checksum_type="sha256", checksum=checksum)
print(json.dumps(dict(name=name, versions=[dict(version=version, providers=[provider])])))
PY
  vagrant box add "$metadata/box.json" --provider virtualbox --architecture arm64 --box-version "$version"
fi
vagrant up --provider virtualbox
python3 verify.py "$@"
