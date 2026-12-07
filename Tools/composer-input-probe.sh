#!/bin/zsh
# Checks native composer editing in an unshown window, using isolated preferences and storage.
set -euo pipefail
cd "$(dirname "$0")/.."

source Tools/probe-app.sh
probe_root="$(mktemp -d "${TMPDIR:-/tmp}/bloom-composer-probe.XXXXXX")"
trap 'rm -rf "$probe_root"' EXIT
probe_app="$probe_root/Bloom Composer Probe.app"
bloom_prepare_probe_app "$probe_app" "be.spatie.bloom.composer-probe" "Bloom Composer Probe"

python3 - "$probe_app" "$probe_root" <<'PY'
import json
import pathlib
import subprocess
import sys

app, root = map(pathlib.Path, sys.argv[1:])
binary = app / 'Contents/MacOS/Bloom'
if b'--composer-input-probe' not in binary.read_bytes():
    raise SystemExit('Build the debug app with swift build before running this probe.')
report = root / 'report.json'
log = root / 'stderr.log'
subprocess.run(
    ['open', '-g', '-n', '-W', str(app), '--stderr', str(log),
     '--args', '--composer-input-probe', str(report)],
    timeout=90, check=True,
)
if log.exists():
    print(log.read_text())
result = json.loads(report.read_text())
print(json.dumps(result, indent=2))
if not result['passed']:
    raise SystemExit('Composer input probe failed.')
PY
