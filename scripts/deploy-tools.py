#!/usr/bin/env python3
"""Deploy Yab's own tool files into ~/Documents/GitHub/fast on the farm's Macs.

This is the Yab half of what the farm's deploy-farm.py did before the farm left this repo
(2026-11-17): the files that people and agents run from a Yab checkout on those Macs (./adhd,
./mini, ./runs, scripts/runs, the guides). The farm's runtime, ssh config and skill are deployed
from the separate farm repository (`python3 runtime/deploy-farm.py`).

    python3 scripts/deploy-tools.py adhd m4 renderer-2
    python3 scripts/deploy-tools.py --check adhd m4      compare only

Each file is checked against what is installed before it is replaced (a file changed meanwhile
stops the deploy), the old copy is kept under ~/.local/state/yab-farm/deploy-backups, and every
file is verified after. Uses the existing SSH access; changes nothing else.
"""
import base64
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
FILES = ["adhd", "mini", "runs", "farm", "scripts/runs/RunsApp.swift", "scripts/runs/AgentIcons/codex.png",
         "scripts/runs/AppIcon.png", "scripts/runs/test_runs.py", "scripts/runs/swift", "scripts/runs/power.sh",
         "scripts/provision-renderer.sh", "docs/runs.md", "docs/testing-blackout.md", "docs/remote-mini.md",
         "AGENTS.md", "CLAUDE.md", ".claude/skills/adhd/SKILL.md"]
HOSTS = ("adhd", "m4", "renderer-2", "m2", "m2pro")

REMOTE = r'''
import base64, hashlib, json, os, pathlib, shutil, sys, tempfile, time, uuid
request = json.load(sys.stdin)
home = pathlib.Path.home()
repo, state = home / "Documents/GitHub/fast", home / ".local/state/yab-farm"
def target(rel):
    p = pathlib.PurePosixPath(rel)
    if p.is_absolute() or ".." in p.parts: raise ValueError("invalid path")
    result = repo / rel
    if result.is_symlink(): raise ValueError("refusing to replace symlink: " + rel)
    return result
def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest() if p.exists() else None
names = request["files"]
if request["op"] == "inventory":
    result = {name: sha(target(name)) for name in names}
else:
    for name in names:
        if sha(target(name)) != request["before"][name]:
            raise RuntimeError("file changed during deployment: " + name)
    backup = state / "deploy-backups" / ("tools-" + str(int(time.time())) + "-" + uuid.uuid4().hex[:8])
    for name, entry in names.items():
        p = target(name); data = base64.b64decode(entry["data"])
        if sha(p) == entry["sha"]: continue
        if p.exists():
            saved = backup / name; saved.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(p, saved)
        p.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=p.parent)
        with os.fdopen(fd, "wb") as out: out.write(data)
        os.chmod(tmp, entry["mode"]); os.replace(tmp, p)
    result = {"backup": str(backup), "hashes": {name: sha(target(name)) for name in names}}
print("TOOLS_DEPLOY=" + json.dumps(result))
'''


def request(host, payload):
    command = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host,
               shlex.join(["/usr/bin/python3", "-c", REMOTE])]
    result = subprocess.run(command, input=json.dumps(payload), capture_output=True, text=True, timeout=60)
    lines = [line[len("TOOLS_DEPLOY="):] for line in result.stdout.splitlines() if line.startswith("TOOLS_DEPLOY=")]
    if result.returncode or len(lines) != 1:
        raise RuntimeError(host + ": " + result.stderr[-1500:])
    return json.loads(lines[0])


def entry(path):
    data = path.read_bytes()
    return dict(data=base64.b64encode(data).decode(), sha=hashlib.sha256(data).hexdigest(),
                mode=path.stat().st_mode & 0o777)


def main(argv):
    check = argv[:1] == ["--check"]
    hosts = argv[1:] if check else argv
    if not hosts or any(h not in HOSTS for h in hosts):
        raise SystemExit("usage: deploy-tools.py [--check] " + " ".join(HOSTS))
    files = {name: entry(ROOT / name) for name in FILES}
    differ = 0
    for host in hosts:
        before = request(host, dict(op="inventory", files=list(files)))
        if check:
            for name, row in files.items():
                same = before[name] == row["sha"]
                differ += not same
                print("%s %s %s" % (host, name, "equal" if same else "differs"), flush=True)
            continue
        result = request(host, dict(op="install", files=files, before=before))
        if any(result["hashes"][name] != row["sha"] for name, row in files.items()):
            raise RuntimeError("post-install verification failed: " + host)
        print("%s: verified %d files; backup %s" % (host, len(files), result["backup"]), flush=True)
    return 1 if differ else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
