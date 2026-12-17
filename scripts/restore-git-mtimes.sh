#!/usr/bin/env bash
# Restores clean tracked file mtimes to their last reachable git commit time so
# cached SwiftPM/.build artifacts keep exact stat mtime matches across fresh
# checkouts (e.g. actions/checkout).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ROOT

main() {
  python3 - "${ROOT}" <<'PY'
import os
import subprocess
import sys

root = sys.argv[1]

def git(*args):
    return subprocess.check_output(["git", "-C", root, *args])

tracked = {f for f in git("ls-files", "-z").split(b"\0") if f}
dirty = {
    f
    for args in (
        ("diff", "--name-only", "-z", "HEAD"),
        ("diff", "--cached", "--name-only", "-z", "HEAD"),
    )
    for f in git(*args).split(b"\0")
    if f
}
remaining = tracked - dirty
if not remaining:
    sys.exit(0)

head_ts = int(git("log", "-1", "--format=%ct").strip())
mtimes = {}
ts = None
after_header = False

out = git(
    "log", "-m", "--first-parent", "--no-renames",
    "--format=COMMIT:%ct", "--name-only", "-z",
)
for token in out.split(b"\0"):
    if not token:
        continue
    if token.startswith(b"COMMIT:"):
        ts = int(token[7:])
        after_header = True
        continue
    if after_header and token.startswith(b"\n"):
        token = token[1:]
    after_header = False
    if ts is not None and token in remaining and token not in mtimes:
        mtimes[token] = ts
        if len(mtimes) == len(remaining):
            break

for rel in remaining:
    path = os.path.join(root.encode(), rel)
    if os.path.exists(path) and not os.path.islink(path):
        stamp = mtimes.get(rel, head_ts)
        os.utime(path, (stamp, stamp))
PY
}

main "$@"
