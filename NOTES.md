# Notes

## Observed, not fixed

- Sources/SessionMonitorCore/Transcript.swift:133 — any line containing `<task-notification>` with a matching `<task-id>` closes the task, including quoted text in tool output (Codex P2, 2026-12-03). Needs the exact random id; same rule as reference/bg_tasks.py. Fix: only trust queue-operation entries and user entries with `origin.kind == task-notification`.
- Sources/SessionMonitorCore/Transcript.swift:161 — background tasks started inside subagent transcripts are not tracked (Codex P2, 2026-12-03).
- Sources/SessionMonitorCore/Leftovers.swift — secret-like ignored-file check flags build-output test fixtures and package files (e.g. Go stdlib `testdata/*.pem`, names containing "secret" in node_modules); 17 of 55 real worktrees blocked by it. Errs safe on purpose (a node_modules exclusion hid real `.env` files, Codex P2). Tune with a content-aware or allowlist rule.
- A task that finished while its session was busy shows `running` until the session takes in the completion notice (notification is written to the transcript on delivery).
- Sources/SessionMonitorCore/Transcript.swift — TranscriptCache assumes transcripts are append-only: a file rewritten in place to the same or a larger size (same inode) is not detected (needs same inode and a size no smaller than before). Smaller or replaced files are rescanned.
- Sources/SessionMonitorCore/Transcript.swift — cache file is ~35 MB, save ~1.2 s, load ~0.7 s; most of it is per-message usage ids kept for dedupe. Streamed updates of one message id are adjacent, so a bounded id window (with running totals) would shrink it a lot. App footprint after loading the cache is ~230 MB vs ~130-160 MB without.
- Sources/SessionMonitorCore/Transcript.swift — TranscriptCache.save: a process killed mid-save leaves a `.transcripts-v1.plist.<UUID>.tmp` (~35 MB) that nothing removes.
- Sources/MonitorUI/Store.swift — the quit save runs synchronously on the main thread (~1.2 s) even when nothing changed since the last full-scan save.
- Sources/SessionMonitorCore/Transcript.swift — `UInt64(st.st_dev)` in Incremental.advance traps if st_dev is negative (dev_t is Int32).
- ccsm --cache and the app write the same cache file; last writer wins (atomic, no corruption).
- Sources/SessionMonitorCore/Scanner.swift — cache prune roots are the given projects path and its realpath; a claude dir given in a third form (e.g. /System/Volumes/Data/...) or deleted behind a symlink prunes nothing (keeps entries, never drops others).
- Sources/ccsm/main.swift — entries from `ccsm --cache --claude-dir <dir>` for a dir never scanned again stay in the shared cache file indefinitely.
- Tests/SessionMonitorCoreTests/PersistenceTests.swift:206 — RetainBoundaryTests checks only the surviving count, not which entry survived.
- Sources/MonitorUI/Model.swift:97 — `Fmt.tokens` has no unit above M (1_234_000_000 → "1234.0M"); cosmetic.
- Sources/MonitorUI/Summaries.swift:22,42, Attention.swift (flagged) — health counts don't dedupe by session id like `Rows.health`; unreachable with real reports (Scanner and `Merge.combine` keep health unique per id), only synthetic ones.
- Sources/MonitorUI/Model.swift:82 — `Fmt.duration` returns "?" for nil while new columns use "–".
- Sources/SessionMonitorCore/Assessment.swift:59 — context_bloat detail prints "1200K" where the Context column prints "1.2M".
- Sources/SessionMonitorCore/Time.swift:57 — `ISOTime.format` truncates to whole seconds, so `Fmt.elapsed` can read up to 1s high.
- Sources/SessionMonitorCore/LiveSession.swift:35-38 — pid read from the JSON payload, not the `<pid>.json` filename; duplicate pids possible in `Report.live`.
- Sources/SessionMonitorCore/Scanner.swift:196 — backgroundTasks ordered stuck, unknown, running (window table re-sorts to stuck, running, unknown).
- Sources/MonitorUI/Store.swift:64-67 — `saveForQuit()` writes the cache synchronously on the main thread at termination.
- Sources/MonitorUI/Attention.swift:88 — waiting row subtitle uses `Fmt.path(n.cwd)` without the health-cwd fallback the Sessions table now has.
- Sources/MonitorUI/Attention.swift:107 — flagged item id `f:<sessionId>` is not pid-qualified (health is unique per id, so no duplicate today).
- Sources/SessionMonitorCore/SampleReports.swift:107 — `openTasksInEndedSessions: 1` with no session-ended task in the sample.
- docs/superpowers/specs/2026-12-03-popover-and-window-design.md:212 — spec names `Attention.items(report, prefs, limit:)`; code is `Attention.list(_:prefs:now:limit:)`.
- Sources/SessionMonitorCore/SampleReports.swift:16,21 — s-atlas `compactions: 3` while its compaction_churn detail says "23 compactions".
- Sources/SessionMonitorCore/Scanner.swift:191,193 — task ageSeconds/outputIdleSeconds not clamped when startedAt or mtime is in the future.
- Sources/MonitorUI/Rows.swift:185 — `Resume.command` "-" check is grapheme-based; "-" + combining mark passes (quoted; claude gets an arg starting with 0x2D, can't spell a real option). Fix: `sessionId.utf8.first == UInt8(ascii: "-")`.
- Sources/MonitorUI/Rows.swift:158-159 — live cwd "" and health cwd "" → folder "" instead of "?" (Fmt.path maps only nil to "?"; same at Rows.swift:349 and Scanner.swift:189).
- Sources/MonitorUI/Rows.swift:189 — `Resume.command` has no `--` before the cwd; a cwd of "-" runs `cd '-'` (previous dir).

## Handoff

Popover and window plan (docs/superpowers/plans/2026-12-03-popover-and-window.md):
- Phase A (Tasks 1-6, model) is done and merged to main at 894228a. Core 40 + UI 49 tests. Reviewed by Fable, Codex and Gemini through 894228a; logs and verdicts in ~/.claude/review-log/2026-12/ (20261203T2100*–2106*).
- Deviations from the plan text, already in the code: `Fmt.tokens` rounds half-up; waiting item id is `w:<pid>/<sessionId>`; `Attention.list` clamps `limit` to >= 1; `Resume.command` quotes non-`[A-Za-z0-9._-]` ids and returns nil for empty or "-"-prefixed ids; `Rows.sessions` falls back to the health entry's cwd when the live cwd is nil or empty; `HealthRow` omits an empty Flags fact and clamps last activity; sample reports have `startedAt` now-100_000 and consistent task counts; the scanner test compares `realpath`.
- Next: Phase B, Tasks 7-11, in a fresh session. Branch from main, write `.claude-scope` (contents in the plan's Global Constraints), run subagent-driven development from Task 7. Task 11 runs all three reviewers on main..branch (the old range 67a038e..HEAD in the plan is out of date: use the Phase B branch base).
