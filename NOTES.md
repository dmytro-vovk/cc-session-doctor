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
