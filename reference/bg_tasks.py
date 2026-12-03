#!/usr/bin/env python3
"""Reference: pair background tasks with their completion, measure durations.

Throwaway analysis script from the 3 Dec 2026 research, not production code.
Verified on Claude Code 2.1.150-2.1.334 transcripts (3,232 tasks in 14 days,
all accounted for).

How a background task appears in a transcript (~/.claude/projects/<proj>/<session>.jsonl):
  start : an entry whose toolUseResult has "backgroundTaskId" (Bash with
          run_in_background: true). Since ~2.1.300 toolUseResult also has
          backgroundOutputPath (the task's output file) and timedOutAfterMs.
  end   : a later entry containing <task-notification> ... <task-id>ID</task-id>
          ... <status>completed|failed|killed|stopped</status>. The same
          notification is repeated in several entry types (queue-operation,
          attachment, user, api-request-blob); dedupe by task id.
  kill  : a KillShell / TaskStop tool_use naming the id. Sends NO notification,
          so treat it as a close too. (An earlier draft of the research
          wrongly counted these as "stuck".)
  open  : none of the above. Stuck is decided by AGE + output growth, not by
          the missing notification alone.

Usage: CLAUDE_DIR=~/.claude DAYS=14 python3 bg_tasks.py
"""
import glob
import json
import os
import re
import time
from datetime import datetime

CLAUDE_DIR = os.path.expanduser(os.environ.get("CLAUDE_DIR", "~/.claude"))
DAYS = float(os.environ.get("DAYS", "14"))
KILL_RE = re.compile(r'"(?:KillShell|TaskStop|KillBash)"[^}]*?"(?:shell_id|task_id|bash_id)":"([^"]+)"')
TASK_RE = re.compile(r"<task-id>([^<\\]+)</task-id>")
TS_RE = re.compile(r'"timestamp":"([^"]+)"')


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def live_sessions():
    out = set()
    for f in glob.glob(os.path.join(CLAUDE_DIR, "sessions", "*.json")):
        try:
            out.add(json.load(open(f))["sessionId"])
        except Exception:
            pass
    return out


def main():
    now = time.time()
    cut = now - DAYS * 86400
    live = live_sessions()
    durations = {"notified": [], "killed": []}
    open_tasks = []
    for f in glob.glob(os.path.join(CLAUDE_DIR, "projects", "*", "*.jsonl")):
        if os.stat(f).st_mtime < cut:
            continue
        sid = os.path.basename(f)[:-6]
        start, last = {}, None
        for line in open(f, errors="ignore"):
            m = TS_RE.search(line)
            if m:
                try:
                    last = ts(m.group(1))
                except ValueError:
                    pass
            if "backgroundTaskId" in line:
                try:
                    d = json.loads(line)
                    tr = d.get("toolUseResult") or {}
                    tid = tr.get("backgroundTaskId") if isinstance(tr, dict) else None
                    if tid:
                        start[tid] = (last, tr.get("backgroundOutputPath"))
                except json.JSONDecodeError:
                    pass
            for tid in KILL_RE.findall(line):
                if tid in start and last:
                    durations["killed"].append(last - start.pop(tid)[0])
            for tid in TASK_RE.findall(line):
                if tid in start and last:
                    durations["notified"].append(last - start.pop(tid)[0])
        for tid, (t, out) in start.items():
            open_tasks.append((sid in live, now - t if t else None, sid, tid, out))

    for k, v in durations.items():
        v.sort()
        if not v:
            continue
        n = len(v)
        print(f"{k}: n={n} median={v[n//2]/60:.1f}m p90={v[int(n*.9)]/60:.1f}m "
              f"max={v[-1]/3600:.1f}h >30m={sum(x > 1800 for x in v)} >2h={sum(x > 7200 for x in v)}")
    print(f"open: {len(open_tasks)}")
    for is_live, age, sid, tid, out in sorted(open_tasks, key=lambda x: -(x[1] or 0)):
        grow = ""
        if out and os.path.exists(out):
            grow = f" output last written {int(now - os.stat(out).st_mtime)}s ago"
        print(f"  {'LIVE' if is_live else 'ended'} session {sid[:8]} task {tid} age {int((age or 0)/60)}m{grow}")


if __name__ == "__main__":
    main()
