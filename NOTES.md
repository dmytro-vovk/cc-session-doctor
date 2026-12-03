# Notes

## Observed, not fixed

- Sources/SessionMonitorCore/Transcript.swift:133 — any line containing `<task-notification>` with a matching `<task-id>` closes the task, including quoted text in tool output (Codex P2, 2026-12-03). Needs the exact random id; same rule as reference/bg_tasks.py. Fix: only trust queue-operation entries and user entries with `origin.kind == task-notification`.
- Sources/SessionMonitorCore/Transcript.swift:161 — background tasks started inside subagent transcripts are not tracked (Codex P2, 2026-12-03).
- Sources/SessionMonitorCore/Leftovers.swift — secret-like ignored-file check flags build-output test fixtures and package files (e.g. Go stdlib `testdata/*.pem`, names containing "secret" in node_modules); 17 of 55 real worktrees blocked by it. Errs safe on purpose (a node_modules exclusion hid real `.env` files, Codex P2). Tune with a content-aware or allowlist rule.
- A task that finished while its session was busy shows `running` until the session takes in the completion notice (notification is written to the transcript on delivery).
- Full 14-day scan: 3 GB in ~9.5 s wall, ~58 s CPU (JSON parse of assistant lines). Incremental byte-offset reads not done yet.
- Sources/MonitorUI/Store.swift — the 30 s live scan re-reads whole live transcripts (2.8 s wall with the large atlas session). Incremental byte-offset reads would make it cheap; then the interval can drop.
- Menu bar panel after the ScrollView height fix (Views.swift) not yet seen on screen: the screen locked before the check.
