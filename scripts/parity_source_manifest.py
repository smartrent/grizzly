#!/usr/bin/env python3
"""Record exact git-aware working-tree inputs; verify them even after failed checks."""
import hashlib
import json
import pathlib
import subprocess
import sys


def snapshot(roots):
    records = []
    for root in roots:
        def git(*args):
            return subprocess.check_output(["git", "-C", root, *args])

        paths = git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split(b"\0")
        files = {}
        for raw in sorted(set(paths)):
            if raw:
                name = raw.decode()
                path = pathlib.Path(root, name)
                files[name] = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None
        records.append({
            "root": root,
            "revision": git("rev-parse", "HEAD").decode().strip(),
            "branch": git("rev-parse", "--abbrev-ref", "HEAD").decode().strip(),
            "status": git("status", "--short").decode(),
            "files": files,
        })
    return {"worktrees": records}


def verify(before, after):
    # Index-only changes do not alter tested bytes; still record status on both sides.
    def identity(manifest):
        return [{key: r[key] for key in ("root", "revision", "branch", "files")}
                for r in manifest["worktrees"]]

    return identity(before) == identity(after)


if __name__ == "__main__":
    if sys.argv[1] == "write":
        pathlib.Path(sys.argv[2]).write_text(json.dumps(snapshot(sys.argv[3:]), indent=2) + "\n")
    elif sys.argv[1] == "verify":
        before, after = (json.loads(pathlib.Path(p).read_text()) for p in sys.argv[2:4])
        if not verify(before, after):
            sys.exit("Source/branch revisions changed during validation; results cannot be accepted")
    else:
        sys.exit("usage: parity_source_manifest.py write OUTPUT ROOT... | verify BEFORE AFTER")
