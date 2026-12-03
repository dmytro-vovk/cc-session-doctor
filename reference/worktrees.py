#!/usr/bin/env python3
"""Reference: inventory Claude worktrees and orphaned transcript folders. READ-ONLY.

Throwaway analysis script from the 3 Dec 2026 research, not production code.
It never deletes anything.

Per worktree under <PROJECTS_DIR>/*/.claude/worktrees/* (and one nested level,
e.g. atlas/atlas/.claude/worktrees): branch, dirty/untracked count, upstream,
whether HEAD is contained in any branch, ignored files (look for .env / keys),
size, age.

"Safe to remove" as used in the research = clean status, HEAD contained in at
least one branch, no unpushed commits, no live session with that cwd, and no
.env/secret-like ignored files. Merged-into-main must be computed against the
remote, not assumed.

Orphaned transcripts: ~/.claude/projects/<encoded-cwd> folders whose transcript
"cwd" no longer exists. Decide by the cwd recorded in the transcript, not by
decoding the folder name (the encoding replaces every non-alphanumeric with '-'
and is lossy).

Usage: CLAUDE_DIR=~/.claude PROJECTS_DIR=~/Projects python3 worktrees.py
"""
import glob
import json
import os
import re
import subprocess
import time

CLAUDE_DIR = os.path.expanduser(os.environ.get("CLAUDE_DIR", "~/.claude"))
PROJECTS_DIR = os.path.expanduser(os.environ.get("PROJECTS_DIR", "~/Projects"))
SECRETISH = re.compile(r"(^|/)\.env|secret|\.pem$|\.key$|credentials", re.I)


def git(wt, *args):
    r = subprocess.run(["git", "-C", wt, *args], capture_output=True, text=True, timeout=90)
    return r.stdout.strip() if r.returncode == 0 else ""


def worktrees():
    for pat in ("*/.claude/worktrees/*", "*/*/.claude/worktrees/*"):
        for d in glob.glob(os.path.join(PROJECTS_DIR, pat)):
            if os.path.isdir(d) and os.path.exists(os.path.join(d, ".git")):
                yield d


def live_cwds():
    out = set()
    for f in glob.glob(os.path.join(CLAUDE_DIR, "sessions", "*.json")):
        try:
            out.add(json.load(open(f))["cwd"])
        except Exception:
            pass
    return out


def main():
    live = live_cwds()
    now = time.time()
    rows = []
    for d in worktrees():
        status = git(d, "status", "--porcelain", "-unormal").splitlines()
        ignored = [l[3:] for l in git(d, "status", "--porcelain", "--ignored=matching", "-unormal").splitlines()
                   if l.startswith("!!")]
        branch = git(d, "rev-parse", "--abbrev-ref", "HEAD")
        upstream = git(d, "rev-parse", "--abbrev-ref", "@{u}")
        ahead = git(d, "rev-list", "--count", "@{u}..HEAD") if upstream else ""
        head = git(d, "rev-parse", "HEAD")
        contained = [b for b in git(d, "branch", "-a", "--contains", head).splitlines()
                     if "no branch" not in b and "detached" not in b]
        size_mb = int(subprocess.run(["du", "-sk", d], capture_output=True, text=True).stdout.split()[0]) // 1024
        age_d = int((now - os.lstat(d).st_mtime) / 86400)
        secretish = [x for x in ignored if SECRETISH.search(x)]
        safe = (not status and contained and (not upstream or ahead == "0")
                and d not in live and not secretish)
        rows.append((safe, size_mb, d.replace(PROJECTS_DIR + "/", ""), branch, len(status),
                     upstream or "-", ahead, len(contained), age_d, secretish))
    for r in sorted(rows, key=lambda r: (not r[0], -r[1])):
        safe, mb, path, br, dirty, up, ahead, cont, age, sec = r
        print(f"{'SAFE ' if safe else 'CHECK'} {mb:5d}MB {age:4d}d dirty={dirty:<3} up={up} ahead={ahead or '-'} "
              f"on_branches={cont} branch={br} {path} {('secret-like ignored: ' + str(sec)) if sec else ''}")

    gone, undetermined, exists = [], 0, 0
    for proj in glob.glob(os.path.join(CLAUDE_DIR, "projects", "*-claude-worktrees-*")):
        cwd = None
        for f in glob.glob(os.path.join(proj, "*.jsonl"))[:3]:
            for line in open(f, errors="ignore"):
                m = re.search(r'"cwd":"([^"]+)"', line)
                if m:
                    cwd = m.group(1)
                    break
            if cwd:
                break
        if not cwd:
            undetermined += 1
        elif os.path.isdir(cwd):
            exists += 1
        else:
            gone.append(proj)
    size = sum(int(subprocess.run(["du", "-sk", p], capture_output=True, text=True).stdout.split()[0]) for p in gone)
    print(f"\nworktree transcript folders: worktree exists {exists}, gone {len(gone)} ({size//1024} MB), undetermined {undetermined}")


if __name__ == "__main__":
    main()
