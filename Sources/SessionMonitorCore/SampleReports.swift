import Foundation

/// Fixed reports for tests and snapshots. Names and paths are made up; no real data.
public enum SampleReports {
    /// One session waiting, one stuck task, flagged live and past sessions, leftovers.
    public static func attention(now: Double) -> Report { make(now: now, quiet: false) }
    /// Same machine, nothing needing action (no waiting session, no stuck task).
    public static func clear(now: Double) -> Report { make(now: now, quiet: true) }

    static func make(now: Double, quiet: Bool) -> Report {
        func live(_ pid: Int32, _ id: String, _ name: String, _ cwd: String, _ status: String, age: Double,
                  waitingFor: String? = nil, context: Int, flags: [HealthFlag] = [], tasks: Int = 0) -> LiveSessionReport {
            LiveSessionReport(pid: pid, sessionId: id, name: name, cwd: cwd, entrypoint: "cli", status: status,
                              waitingFor: waitingFor, statusAgeSeconds: age, startedAt: now - 100_000, version: "2.1.334",
                              transcriptFound: true, lastActivity: now - age, activeSeconds: 9_000,
                              maxContextTokens: context, compactions: flags.contains { $0.kind == "compaction_churn" } ? 23 : 0,
                              openBackgroundTasks: tasks, flags: flags,
                              transcriptPath: "/Users/me/.claude/projects/\(id).jsonl")
        }
        let bloat = HealthFlag(kind: "context_bloat", detail: "max context 966K")
        let churn = HealthFlag(kind: "compaction_churn", detail: "23 compactions")
        let recache = HealthFlag(kind: "cache_rebuild", detail: "1 request re-cached > 200K, max 208K")
        let stuckFlag = HealthFlag(kind: "stuck_task", detail: "1 stuck background task")
        var lives = [
            live(101, "s-atlas", "Atlas", "/Users/me/Projects/atlas", "busy", age: 30, context: 966_000,
                 flags: [bloat, churn] + (quiet ? [] : [stuckFlag]), tasks: quiet ? 1 : 2),
            live(102, "s-audit", "Recent sessions audit", "/Users/me/Projects/shop/.claude/worktrees/search-filters",
                 "idle", age: 74_000, context: 208_000, flags: [recache]),
            live(103, "s-docs", "Numbers formatting", "/Users/me/Projects/shop/.claude/worktrees/numbers",
                 "idle", age: 17_000, context: 120_000),
        ]
        lives.append(quiet
            ? live(104, "s-box", "Checkout flow", "/Users/me/Projects/shop", "idle", age: 300, context: 90_000)
            : live(104, "s-box", "Checkout flow", "/Users/me/Projects/shop", "waiting", age: 240,
                   waitingFor: "permission prompt", context: 90_000))
        let needs = lives.filter { $0.status != "busy" }.map {
            NeedsYouItem(pid: $0.pid, sessionId: $0.sessionId, name: $0.name, cwd: $0.cwd,
                         reason: $0.waitingFor ?? ($0.status ?? "idle"), status: $0.status ?? "idle",
                         waitSeconds: $0.statusAgeSeconds)
        }.sorted { ($0.status == "waiting" ? 0 : 1, -($0.waitSeconds ?? 0)) < ($1.status == "waiting" ? 0 : 1, -($1.waitSeconds ?? 0)) }
        var tasks = [
            TaskReport(id: "b7", sessionId: "s-atlas", sessionName: "Atlas", cwd: "/Users/me/Projects/atlas", tool: "Bash",
                       label: "npm run dev", startedAt: now - 900, ageSeconds: 900, state: .running,
                       outputPath: "/tmp/tasks/b7.output", outputBytes: 4_096, outputIdleSeconds: 5),
        ]
        if !quiet {
            tasks.insert(TaskReport(id: "b2", sessionId: "s-atlas", sessionName: "Atlas", cwd: "/Users/me/Projects/atlas",
                                    tool: "Bash", label: "make e2e", startedAt: now - 4_300, ageSeconds: 4_300,
                                    state: .stuck, outputPath: "/tmp/tasks/b2.output", outputBytes: 81_920,
                                    outputIdleSeconds: 2_520), at: 0)
        }
        func past(_ id: String, _ cwd: String, ago: Double, _ flags: [HealthFlag]) -> SessionHealth {
            // Counts match the flags' details, so a snapshot's detail pane agrees with its flag column.
            let long = flags.contains { $0.kind == "long_session" }, heavy = flags.contains { $0.kind == "subagent_heavy" }
            return SessionHealth(sessionId: id, cwd: cwd, live: false, lastActivity: now - ago, activeSeconds: long ? 72_000 : 40_000,
                          tokens: TokenTotals(input: 1_000, cacheRead: 90_000_000, cacheCreation: 4_000_000, output: 300_000),
                          maxContextTokens: 646_000, compactions: flags.contains { $0.kind == "compaction_churn" } ? 23 : 0,
                          subagentCount: heavy ? 118 : 18, flags: flags,
                          transcriptPath: "/Users/me/.claude/projects/\(id).jsonl")
        }
        var health = lives.filter { !$0.flags.isEmpty }.map {
            SessionHealth(sessionId: $0.sessionId, cwd: $0.cwd, live: true, lastActivity: $0.lastActivity,
                          activeSeconds: $0.activeSeconds ?? 0, tokens: TokenTotals(input: 500, cacheRead: 40_000_000, output: 200_000),
                          maxContextTokens: $0.maxContextTokens ?? 0, compactions: $0.compactions ?? 0,
                          subagentCount: 4, flags: $0.flags, transcriptPath: $0.transcriptPath)
        }
        health += [
            past("s-mobile", "/Users/me/Projects/mobile/.claude/worktrees/onboarding", ago: 107_000, [churn]),
            past("s-perf", "/Users/me/Projects/shop/.claude/worktrees/perf", ago: 170_000,
                 [HealthFlag(kind: "long_session", detail: "20.0 h active"), churn]),
            past("s-demo", "/Users/me/Projects/blog/.claude/worktrees/demo-login", ago: 190_000,
                 [HealthFlag(kind: "subagent_heavy", detail: "118 subagents, 140M tokens")]),
        ]
        func wt(_ repo: String, _ name: String, size: Int64, age: Int, blockers: [String] = [],
                secrets: [String] = [], ahead: Int? = 0, dirty: Int = 0, live: Bool = false) -> WorktreeReport {
            WorktreeReport(path: "/Users/me/Projects/\(repo)/.claude/worktrees/\(name)", repo: repo, branch: "claude/\(name)",
                           headOnBranch: true, dirtyCount: dirty, upstream: "origin/claude/\(name)", ahead: ahead,
                           ignoredCount: secrets.count + 2, secretLikeIgnored: secrets, sizeBytes: size, ageDays: age,
                           liveSession: live, blockers: blockers)
        }
        let worktrees = [
            wt("admin", "gentle-hopper", size: 541_000_000, age: 39),
            wt("mail", "pricing-page", size: 219_000_000, age: 50),
            wt("shop", "numbers", size: 498_000_000, age: 2, blockers: ["live_session"], live: true),
            wt("shop", "search-filters", size: 310_000_000, age: 1, blockers: ["live_session"], live: true),
            wt("shop", "price-rounding", size: 180_000_000, age: 20),
            wt("mail", "eager-noether", size: 261_000_000, age: 49, blockers: ["unpushed_commits"], ahead: 3),
            wt("blog", "demo-login", size: 222_000_000, age: 31, blockers: ["secret_like_ignored_files"],
               secrets: [".env"]),
        ]
        func folder(_ name: String, cwd: String?, _ state: CwdState, size: Int64, sessions: Int) -> TranscriptFolder {
            TranscriptFolder(name: name, path: "/Users/me/.claude/projects/\(name)", cwd: cwd, cwdState: state,
                             isWorktree: cwd?.contains("/.claude/worktrees/") ?? false, sessionCount: sessions,
                             sizeBytes: size, lastModified: now - 3_000_000)
        }
        let folders = [
            folder("-Users-me-Projects-old-api", cwd: "/Users/me/Projects/old-api", .gone, size: 1_200_000_000, sessions: 31),
            folder("-Users-me-Projects-shop--claude-worktrees-gone", cwd: "/Users/me/Projects/shop/.claude/worktrees/gone",
                   .gone, size: 300_000_000, sessions: 4),
            folder("-Users-me-tmp-x", cwd: nil, .undetermined, size: 2_000_000, sessions: 1),
        ]
        let leftovers = Leftovers(worktrees: worktrees, worktreeBytes: worktrees.reduce(0) { $0 + ($1.sizeBytes ?? 0) },
                                  safeWorktreeBytes: worktrees.filter(\.safeToRemove).reduce(0) { $0 + ($1.sizeBytes ?? 0) },
                                  transcriptFolders: folders,
                                  goneFolderBytes: folders.filter { $0.cwdState == .gone }.reduce(0) { $0 + $1.sizeBytes })
        return Report(generatedAt: ISOTime.format(now), claudeDir: "/Users/me/.claude", windowDays: 14,
                      thresholds: Thresholds(), live: lives, staleSessionFiles: [], needsYou: needs,
                      backgroundTasks: tasks, health: health, leftovers: leftovers,
                      stats: ScanStats(transcriptsScanned: 733, bytesScanned: 5_554_948_575, bytesRead: 0, scanErrors: 0,
                                       openTasksInEndedSessions: 1, durationMs: 57))
    }
}

/// A fixed inventory matching `SampleReports.attention` (same made-up paths).
public enum SampleProjects {
    /// The sample shop project's README, for snapshots of the Projects view.
    public static let readme = Readme(fileName: "README.md", text: """
        # shop

        The storefront: catalogue, cart and checkout, with VAT rules per country.

        ## Run it

        ```
        make dev    # run locally
        make test   # unit tests
        make e2e    # browser tests
        ```

        ## Layout

        - `catalogue/` products, prices and search filters
        - `checkout/` cart, payment and order emails
        - `tax/` VAT rates and rounding per country

        Prices are stored in minor units; see `tax/ROUNDING.md` before changing how totals are rounded.
        """, truncated: false)

    public static func inventory(now: Double) -> ProjectInventory {
        let shop = "/Users/me/Projects/shop", atlas = "/Users/me/Projects/atlas"
        let full = SampleReports.attention(now: now)
        let wts = full.leftovers?.worktrees ?? []
        func session(_ id: String, _ cwd: String, _ mb: Int64, _ ago: Double, title: String? = nil, wt: String? = nil) -> ProjectSession {
            ProjectSession(id: id, title: title, cwd: cwd, paths: ["/Users/me/.claude/projects/x/\(id).jsonl"],
                           bytes: mb << 20, subagentCount: 2, lastActivity: now - ago, inWindow: true, worktree: wt, flags: [])
        }
        func branch(_ n: String, merged: Bool, noOwn: Bool = false, def: Bool = false, out: String? = nil, notIn: Int? = nil,
                    upstream: Bool = false) -> BranchInfo {
            BranchInfo(name: n, tip: "0000000", upstream: upstream ? "refs/remotes/origin/\(n)" : nil, upstreamExists: upstream,
                       merged: merged, noOwnCommits: noOwn, notInDefault: notIn, checkedOutAt: out, isDefaultLocal: def,
                       lastCommitAt: now - 86_400 * 3)
        }
        let shopProject = Project(
            id: "repo:\(shop)", kind: .repo, name: "shop", path: shop,
            sessions: [session("s-audit", shop + "/.claude/worktrees/search-filters", 84, 74_000, title: "Recent sessions audit", wt: shop + "/.claude/worktrees/search-filters"),
                       session("s-docs", shop + "/.claude/worktrees/numbers", 40, 17_000, title: "Numbers formatting", wt: shop + "/.claude/worktrees/numbers"),
                       session("s-box", shop, 20, 240, title: "Checkout flow"),
                       session("s-old1", shop, 212, 86_400 * 12, title: "CSV export"),
                       session("s-old2", shop, 31, 86_400 * 3)],
            worktrees: wts.filter { $0.path.hasPrefix(shop + "/") },
            branches: [branch("main", merged: true, def: true, out: shop), branch("old-export", merged: true),
                       branch("develop", merged: true, upstream: true), branch("fresh", merged: true, noOwn: true),
                       branch("vat-rates", merged: false, notIn: 4),
                       // The worktrees' own branches, so their rows show real merge state.
                       branch("claude/search-filters", merged: false, out: shop + "/.claude/worktrees/search-filters", notIn: 3),
                       branch("claude/numbers", merged: false, out: shop + "/.claude/worktrees/numbers", notIn: 1),
                       branch("claude/price-rounding", merged: true, out: shop + "/.claude/worktrees/price-rounding")],
            folders: [FolderInventory(name: "-Users-me-Projects-shop--claude-worktrees-tax-fix", path: "/Users/me/.claude/projects/-Users-me-Projects-shop--claude-worktrees-tax-fix",
                                      sessions: [FolderSession(id: "s-tax", path: "/Users/me/.claude/projects/t/s-tax.jsonl", cwd: shop + "/.claude/worktrees/tax-fix",
                                                               cwdState: .gone, bytes: 96 << 20, lastModified: now - 86_400 * 20)],
                                      hasMemory: false, sizeBytes: 96 << 20)],
            leftovers: [SessionLeftover(kind: .fileHistory, sessionId: "s-old1", path: "/Users/me/.claude/file-history/s-old1", bytes: 61 << 20, lastModified: now - 86_400 * 12),
                        SessionLeftover(kind: .taskOutput, sessionId: "s-old1", path: "/private/tmp/claude-501/x/s-old1/tasks", bytes: 1 << 20, lastModified: now - 86_400 * 12),
                        SessionLeftover(kind: .sessionEnv, sessionId: "s-old2", path: "/Users/me/.claude/session-env/s-old2", bytes: 0, lastModified: now - 86_400 * 3)],
            defaultName: "main")
        let atlasProject = Project(id: "repo:\(atlas)", kind: .repo, name: "atlas", path: atlas,
                                  sessions: [session("s-atlas", atlas, 120, 30, title: "Atlas")],
                                  worktrees: wts.filter { $0.path.hasPrefix(atlas + "/") },
                                  branches: [branch("main", merged: true, def: true, out: atlas)], defaultName: "main")
        let gone = Project(id: "gone:/Users/me/Projects/old-prototype", kind: .gone, name: "old-prototype",
                           path: "/Users/me/Projects/old-prototype",
                           sessions: [session("s-proto", "/Users/me/Projects/old-prototype", 410, 86_400 * 40)],
                           folders: [FolderInventory(name: "-Users-me-Projects-old-prototype", path: "/Users/me/.claude/projects/-Users-me-Projects-old-prototype",
                                                     sessions: [FolderSession(id: "s-proto", path: "/Users/me/.claude/projects/p/s-proto.jsonl",
                                                                              cwd: "/Users/me/Projects/old-prototype", cwdState: .gone,
                                                                              bytes: 410 << 20, lastModified: now - 86_400 * 40)],
                                                     hasMemory: true, sizeBytes: 410 << 20)])
        let noRepo = Project(id: "norepo", kind: .noRepo, name: "No repo", path: nil) // the builder always adds it
        return ProjectInventory(projects: [atlasProject, gone, shopProject, noRepo], generatedAt: now)
    }
}
