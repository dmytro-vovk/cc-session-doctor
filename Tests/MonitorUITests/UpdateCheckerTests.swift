import Foundation
import AppKit
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct AppVersionTests {
    @Test func parsesTagWithAndWithoutPrefix() {
        #expect(AppVersion("v0.18.7") == AppVersion(major: 0, minor: 18, patch: 7))
        #expect(AppVersion("0.18.7") == AppVersion(major: 0, minor: 18, patch: 7))
        #expect(AppVersion("V1.2.3") == AppVersion(major: 1, minor: 2, patch: 3))
    }

    @Test func missingComponentsAreZero() {
        #expect(AppVersion("1.2") == AppVersion(major: 1, minor: 2, patch: 0))
        #expect(AppVersion("v2") == AppVersion(major: 2, minor: 0, patch: 0))
    }

    @Test func rejectsGarbage() {
        #expect(AppVersion("") == nil)
        #expect(AppVersion("v") == nil)
        #expect(AppVersion("latest") == nil)
        #expect(AppVersion("1.x.3") == nil)
        #expect(AppVersion("1.2.3.4") == nil)
        #expect(AppVersion("1..3") == nil)
        #expect(AppVersion("-1.2.3") == nil)
    }

    @Test func comparesNumericallyNotLexically() {
        #expect(AppVersion("0.9.0")! < AppVersion("0.10.0")!)
        #expect(AppVersion("0.18.7")! < AppVersion("0.18.10")!)
        #expect(AppVersion("0.18.7")! < AppVersion("0.19.0")!)
        #expect(AppVersion("0.99.99")! < AppVersion("1.0.0")!)
        #expect(!(AppVersion("0.18.7")! < AppVersion("v0.18.7")!))
    }

    @Test func preReleaseSortsBelowItsRelease() {
        #expect(AppVersion("1.0.0-beta.1")! < AppVersion("1.0.0")!)
        #expect(AppVersion("0.9.9")! < AppVersion("1.0.0-rc1")!)
        #expect(AppVersion("1.0.0+build.5") == AppVersion("1.0.0"))
    }
}

@Suite struct LatestReleaseTests {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    @Test func parsesTheTag() throws {
        let r = try #require(LatestRelease.parse(json("""
        {"tag_name":"v0.19.0","html_url":"https://github.com/dmytro-vovk/cc-session-doctor/releases/tag/v0.19.0",
         "draft":false,"prerelease":false,
         "assets":[
           {"name":"CCSessionDoctor-v0.19.0.dmg","browser_download_url":"https://github.com/x/y/releases/download/v0.19.0/CCSessionDoctor-v0.19.0.dmg"}
         ]}
        """)))
        #expect(r.tag == "v0.19.0")
        #expect(r.version == AppVersion(major: 0, minor: 19, patch: 0))
    }

    @Test func rejectsDraftPrereleaseAndBadTag() {
        #expect(LatestRelease.parse(json("""
        {"tag_name":"v1.0.0","html_url":"https://github.com/a/b/releases/tag/v1.0.0","draft":true}
        """)) == nil)
        #expect(LatestRelease.parse(json("""
        {"tag_name":"v1.0.0","html_url":"https://github.com/a/b/releases/tag/v1.0.0","prerelease":true}
        """)) == nil)
        #expect(LatestRelease.parse(json("""
        {"tag_name":"nightly","html_url":"https://github.com/a/b/releases/tag/nightly"}
        """)) == nil)
        #expect(LatestRelease.parse(json(#"{"message":"Not Found"}"#)) == nil)
        #expect(LatestRelease.parse(json("not json")) == nil)
    }

    /// No URL in the response is used, so none can disqualify (or steer) it:
    /// the app's links all open the constant `AppLinks.website`.
    @Test func urlsInTheResponseAreIgnored() throws {
        let r = try #require(LatestRelease.parse(json("""
        {"tag_name":"v1.0.0","html_url":"https://evil.example/releases/tag/v1.0.0",
         "assets":[{"name":"x.dmg","browser_download_url":"https://evil.example/x.dmg"}]}
        """)))
        #expect(r == LatestRelease(tag: "v1.0.0", version: AppVersion(major: 1, minor: 0, patch: 0)))
        #expect(LatestRelease.parse(json(#"{"tag_name":"v1.0.0"}"#)) != nil)
    }
}

@Suite struct GitHubReleaseResponseTests {
    private let ok = Data("""
    {"tag_name":"v0.19.0","html_url":"https://github.com/a/b/releases/tag/v0.19.0"}
    """.utf8)

    @Test func success() {
        guard case .release(let r) = GitHubReleaseClient.classify(status: 200, headers: [:], body: ok, now: 0) else {
            Issue.record("expected release")
            return
        }
        #expect(r.tag == "v0.19.0")
    }

    @Test func unparseable200IsFailure() {
        #expect(GitHubReleaseClient.classify(status: 200, headers: [:], body: Data("{}".utf8), now: 0) == .failure)
    }

    @Test func retryAfterHeaderWins() {
        #expect(GitHubReleaseClient.classify(status: 429, headers: ["Retry-After": "120"], body: Data(), now: 0) == .rateLimited(retryAfter: 120))
    }

    @Test func primaryLimitUsesResetEpoch() {
        let headers = ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1000"]
        #expect(GitHubReleaseClient.classify(status: 403, headers: headers, body: Data(), now: 400) == .rateLimited(retryAfter: 600))
    }

    @Test func headerNamesAreCaseInsensitive() {
        let headers = ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1000"]
        #expect(GitHubReleaseClient.classify(status: 403, headers: headers, body: Data(), now: 400) == .rateLimited(retryAfter: 600))
    }

    @Test func rateLimitWithoutHintHasNilRetry() {
        #expect(GitHubReleaseClient.classify(status: 429, headers: [:], body: Data(), now: 0) == .rateLimited(retryAfter: nil))
    }

    /// A 403 with quota left is not a rate limit (e.g. blocked), just a failure.
    @Test func plain403IsFailure() {
        #expect(GitHubReleaseClient.classify(status: 403, headers: ["x-ratelimit-remaining": "42"], body: Data(), now: 0) == .failure)
    }

    @Test func serverErrorAndNotFoundAreFailures() {
        #expect(GitHubReleaseClient.classify(status: 500, headers: [:], body: ok, now: 0) == .failure)
        #expect(GitHubReleaseClient.classify(status: 404, headers: [:], body: ok, now: 0) == .failure)
    }
}

@MainActor @Suite final class UpdateCheckerTests {
    @MainActor final class StubClient: UpdateCheckClient {
        var queue: [UpdateFetchResult] = []
        var calls = 0
        /// Runs while the request is "in flight".
        var onFetch: (() -> Void)?
        /// Awaited while the request is "in flight".
        var whileFetching: (() async -> Void)?
        func fetchLatest() async -> UpdateFetchResult {
            calls += 1
            onFetch?()
            if let w = whileFetching { whileFetching = nil; await w() }
            return queue.isEmpty ? .failure : queue.removeFirst()
        }
    }

    private let defaults: UserDefaults
    private let suiteName: String
    private var now: Int64 = 1_000_000

    init() {
        suiteName = "cc-session-doctor.UpdateCheckerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    private func release(_ tag: String) -> LatestRelease {
        LatestRelease(tag: tag, version: AppVersion(tag)!)
    }

    final class SpyNotifier: UpdateNotifying {
        var posted: [String] = []
        /// What the system would answer: false = refused, unanswered or failed.
        var succeeds = true
        func notify(_ release: LatestRelease) async -> Bool {
            posted.append(release.tag)
            return succeeds
        }
    }

    private func makeChecker(
        current: String?, client: StubClient, notifier: UpdateNotifying? = nil,
        sleep: @escaping (TimeInterval) async throws -> Void = { _ in }
    ) -> UpdateChecker {
        UpdateChecker(client: client, currentVersion: current, defaults: defaults, notifier: notifier,
                      clock: { [unowned self] in self.now }, sleep: sleep)
    }

    // MARK: delays

    @Test func delayAfterSuccessIsDaily() {
        #expect(UpdateChecker.delay(after: .release(release("v1.0.0")), failures: 0) == 24 * 3600)
    }

    @Test func failureBackoffDoublesAndCaps() {
        #expect(UpdateChecker.delay(after: .failure, failures: 1) == 30 * 60)
        #expect(UpdateChecker.delay(after: .failure, failures: 2) == 60 * 60)
        #expect(UpdateChecker.delay(after: .failure, failures: 3) == 2 * 3600)
        #expect(UpdateChecker.delay(after: .failure, failures: 10) == 24 * 3600)
        #expect(UpdateChecker.delay(after: .failure, failures: 500) == 24 * 3600, "no overflow")
    }

    @Test func rateLimitHonoursRetryAfterWithinBounds() {
        #expect(UpdateChecker.delay(after: .rateLimited(retryAfter: 2 * 3600), failures: 1) == 2 * 3600)
        #expect(UpdateChecker.delay(after: .rateLimited(retryAfter: 5), failures: 1) == 15 * 60, "never re-asks sooner than the floor")
        #expect(UpdateChecker.delay(after: .rateLimited(retryAfter: 9 * 24 * 3600), failures: 1) == 24 * 3600)
        #expect(UpdateChecker.delay(after: .rateLimited(retryAfter: nil), failures: 1) == 3600)
    }

    // MARK: ticks

    @Test func newerReleaseIsPublished() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.available?.tag == "v0.19.0")
        #expect(c.nextDelay == 24 * 3600)
        #expect(c.lastCheckedAt == now)
    }

    @Test func sameOrOlderReleaseIsNotPublished() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7")), .release(release("v0.18.6"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.available == nil)
        await c.tickForTest()
        #expect(c.available == nil)
    }

    /// Once the user installs the update, a later check that finds the
    /// running version is current clears the row.
    @Test func laterCurrentAnswerClearsAvailable() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .release(release("v0.18.7"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.available != nil)
        await c.tickForTest()
        #expect(c.available == nil)
    }

    @Test func failureKeepsPreviousAnswerAndBacksOff() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .failure, .failure, .release(release("v0.19.0"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        await c.tickForTest()
        #expect(c.available?.tag == "v0.19.0", "a failed check doesn't flap the row")
        #expect(c.consecutiveFailures == 1)
        #expect(c.nextDelay == 30 * 60)
        await c.tickForTest()
        #expect(c.nextDelay == 60 * 60)
        await c.tickForTest()
        #expect(c.consecutiveFailures == 0, "success resets the backoff")
        #expect(c.nextDelay == 24 * 3600)
    }

    @Test func rateLimitSchedulesRetryAfter() async {
        let client = StubClient()
        client.queue = [.rateLimited(retryAfter: 5400)]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.nextDelay == 5400)
    }

    /// Builds without a real version (Xcode runs report 0.0.0) never
    /// call GitHub: every release would look newer.
    @Test func devBuildNeverChecks() async {
        for current in [nil, "0.0.0", "garbage"] {
            let client = StubClient()
            client.queue = [.release(release("v9.0.0"))]
            let c = makeChecker(current: current, client: client)
            await c.tickForTest()
            #expect(client.calls == 0, "current=\(current ?? "nil")")
            #expect(c.available == nil)
        }
    }

    // MARK: setting

    @Test func enabledDefaultsToOnAndPersists() {
        let c = makeChecker(current: "0.18.7", client: StubClient())
        #expect(c.enabled)
        c.enabled = false
        #expect(!(makeChecker(current: "0.18.7", client: StubClient()).enabled))
    }

    @Test func disabledSkipsNetworkAndClearsRow() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .release(release("v0.19.0"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.available != nil)
        c.enabled = false
        #expect(c.available == nil)
        await c.tickForTest()
        #expect(client.calls == 1)
    }

    // MARK: due-ness (wake from sleep)

    @Test func isDueOnlyAfterScheduledDelay() async {
        let client = StubClient()
        client.queue = [.failure]
        let c = makeChecker(current: "0.18.7", client: client)
        #expect(c.isDue, "never checked")
        await c.tickForTest()
        now += 30 * 60 - 1
        #expect(!c.isDue)
        now += 1
        #expect(c.isDue)
    }

    // MARK: review follow-ups

    @Test func disablingMidFetchDropsTheAnswer() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let c = makeChecker(current: "0.18.7", client: client)
        client.onFetch = { c.enabled = false }
        await c.tickForTest()
        #expect(client.calls == 1)
        #expect(c.available == nil)
        #expect(c.lastCheckedAt == nil)
    }

    @Test func devBuildCannotCheck() {
        #expect(!(makeChecker(current: "0.0.0", client: StubClient()).canCheck))
        #expect(makeChecker(current: "0.18.7", client: StubClient()).canCheck)
    }

    /// "Check now" must not defeat GitHub's Retry-After.
    @Test func checkNowWaitsOutARateLimit() async {
        let client = StubClient()
        client.queue = [.rateLimited(retryAfter: 1800)]
        let c = makeChecker(current: "0.18.7", client: client)
        #expect(c.canCheckNow)
        await c.tickForTest()
        #expect(!c.canCheckNow)
        now += 1800
        #expect(c.canCheckNow)
    }

    @Test func checkNowAllowedAfterPlainFailure() async {
        let client = StubClient()
        client.queue = [.failure]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.canCheckNow)
    }

    @Test func checkNowDisabledWhenOff() {
        let c = makeChecker(current: "0.18.7", client: StubClient())
        c.enabled = false
        #expect(!c.canCheckNow)
    }

    // MARK: notification

    @Test func newerReleasePostsNotificationOnce() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        await c.tickForTest()
        let posted = spy.posted
        #expect(posted == ["v0.19.0"], "one notification per release, not one per daily check")
    }

    /// A relaunch still on the old version must not repeat the notification
    /// for a release it already announced.
    @Test func announcedReleaseIsNotRepeatedAfterRelaunch() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .release(release("v0.19.0"))]
        let spy = SpyNotifier()
        await makeChecker(current: "0.18.7", client: client, notifier: spy).tickForTest()
        await makeChecker(current: "0.18.7", client: client, notifier: spy).tickForTest()
        let posted = spy.posted
        #expect(posted == ["v0.19.0"])
    }

    @Test func eachNewerReleaseIsAnnounced() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .release(release("v0.19.1"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        await c.tickForTest()
        let posted = spy.posted
        #expect(posted == ["v0.19.0", "v0.19.1"])
    }

    @Test func currentOrFailedCheckDoesNotNotify() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7")), .failure, .rateLimited(retryAfter: nil)]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        await c.tickForTest()
        await c.tickForTest()
        let posted = spy.posted
        #expect(posted == [])
    }

    /// A notification that never reached the system (permission prompt
    /// unanswered or refused, post failed) has not announced the release:
    /// the next check tries again, and stops once one goes through.
    @Test func announcementThatWasNotPostedIsRetried() async {
        let spy = SpyNotifier()
        spy.succeeds = false
        let client = StubClient()
        client.queue = Array(repeating: .release(release("v0.19.0")), count: 3)
        let checker = makeChecker(current: "0.18.0", client: client, notifier: spy)
        await checker.tickForTest()
        #expect(defaults.string(forKey: UpdateChecker.notifiedTagKey) == nil)
        spy.succeeds = true
        await checker.tickForTest()
        await checker.tickForTest()
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
        #expect(defaults.string(forKey: UpdateChecker.notifiedTagKey) == "v0.19.0")
    }

    /// Without a notifier nothing was announced, so nothing is recorded.
    @Test func noNotifierRecordsNoAnnouncement() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let checker = makeChecker(current: "0.18.0", client: client)
        await checker.tickForTest()
        #expect(defaults.string(forKey: UpdateChecker.notifiedTagKey) == nil)
    }

    // MARK: unlock delay

    /// A banner posted the instant the screen unlocks lands on a desktop
    /// that is still coming up. The unlock is acted on a minute later.
    @Test func unlockRemindsOnlyAfterTheDelay() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        var waits: [TimeInterval] = []
        var postedWhenTheWaitBegan = -1
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy, sleep: {
            waits.append($0)
            postedWhenTheWaitBegan = spy.posted.count
        })
        await c.tickForTest()                       // announced by the timer
        c.start()
        defer { c.stop() }
        c.screenUnlocked()
        await c.unlockSettledForTest()
        #expect(waits == [60])
        #expect(postedWhenTheWaitBegan == 1, "nothing is posted before the wait")
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
    }

    /// Locked again inside the minute: nobody is there to see it, and the
    /// day's reminder must be left for the next unlock.
    @Test func lockingAgainWithinTheDelayCancelsTheReminder() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        var waits = 0
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy, sleep: { _ in
            waits += 1
            if waits == 1 { try await Task.sleep(nanoseconds: 30_000_000_000) }
        })
        await c.tickForTest()
        c.start()
        defer { c.stop() }
        c.screenUnlocked()
        c.screenLocked()
        await c.unlockSettledForTest()
        #expect(spy.posted == ["v0.19.0"], "cancelled: no reminder")

        c.screenUnlocked()
        await c.unlockSettledForTest()
        #expect(spy.posted == ["v0.19.0", "v0.19.0"], "the next unlock still reminds today")
    }

    /// Two unlocks inside the minute are one sit-down, not two.
    @Test func aSecondUnlockRestartsTheWait() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        var waits = 0
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy, sleep: { _ in
            waits += 1
            if waits == 1 { try await Task.sleep(nanoseconds: 30_000_000_000) }
        })
        await c.tickForTest()
        c.start()
        defer { c.stop() }
        c.screenUnlocked()
        while waits == 0 { await Task.yield() }     // the first wait has begun
        c.screenUnlocked()
        await c.unlockSettledForTest()
        #expect(waits == 2)
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
    }

    @Test func stoppingCancelsAPendingUnlock() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy, sleep: { _ in
            try await Task.sleep(nanoseconds: 30_000_000_000)
        })
        await c.tickForTest()
        c.start()
        c.screenUnlocked()
        c.stop()
        await c.unlockSettledForTest()
        #expect(spy.posted == ["v0.19.0"])
    }

    /// A check that announces the release while the unlock wait is running
    /// has already shown it to the user who just came back: the wait must
    /// not follow it with a second banner, and the day's reminder is used.
    @Test func anAnnouncementDuringTheWaitIsTheReminder() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        var waiting: CheckedContinuation<Void, Never>?
        var gated = true
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy, sleep: { _ in
            if gated { await withCheckedContinuation { waiting = $0 } }
        })
        c.start()
        defer { c.stop() }
        c.screenUnlocked()
        while waiting == nil { await Task.yield() }
        now += 30
        await c.tickForTest()                       // the launch timer announces
        #expect(spy.posted == ["v0.19.0"])
        waiting?.resume()
        await c.unlockSettledForTest()
        #expect(spy.posted == ["v0.19.0"], "no second banner half a minute later")

        gated = false
        now += 600
        c.screenUnlocked()
        await c.unlockSettledForTest()
        #expect(spy.posted == ["v0.19.0"], "and it counted as today's reminder")
    }

    /// An announcement made before the unlock (overnight, screen locked)
    /// does not count: the unlock still reminds.
    @Test func anAnnouncementBeforeTheUnlockStillGetsAReminder() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()                       // same second as the unlock
        c.start()
        defer { c.stop() }
        c.screenUnlocked()
        await c.unlockSettledForTest()
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
    }


    // MARK: screen unlock

    /// Unlocking after the last check went stale asks GitHub again and
    /// announces a newer release right then, while the user is looking.
    @Test func unlockRechecksWhenStaleAndAnnounces() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7")), .release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        now += Int64(UpdateChecker.unlockRecheck)
        await c.handleUnlockForTest()
        #expect(client.calls == 2)
        #expect(spy.posted == ["v0.19.0"])
    }

    @Test func unlockSoonAfterACheckDoesNotHitGitHub() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        now += Int64(UpdateChecker.unlockRecheck) - 1
        await c.handleUnlockForTest()
        #expect(client.calls == 1)
    }

    /// Before the first (launch) check has run, unlock leaves it to the timer.
    @Test func unlockBeforeFirstCheckDoesNothing() async {
        let client = StubClient()
        let c = makeChecker(current: "0.18.7", client: client)
        await c.handleUnlockForTest()
        #expect(client.calls == 0)
    }

    /// Still behind: the first unlock of each day reminds again, even though
    /// the release was announced already (maybe while the screen was locked).
    @Test func unlockRemindsOncePerDayWhileBehind() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()                       // announced by the timer
        await c.handleUnlockForTest()               // same day: first unlock reminds
        await c.handleUnlockForTest()               // same day again: quiet
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
        client.queue = [.release(release("v0.19.0"))]
        now += 24 * 3600
        await c.handleUnlockForTest()               // next day: stale, rechecks, reminds
        #expect(spy.posted == ["v0.19.0", "v0.19.0", "v0.19.0"])
    }

    @Test func unlockWhenCurrentNeverNotifies() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        await c.handleUnlockForTest()
        #expect(spy.posted == [])
    }

    @Test func unlockWhenOffDoesNothing() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        c.enabled = false
        now += 24 * 3600
        await c.handleUnlockForTest()
        #expect(client.calls == 1)
        #expect(spy.posted == ["v0.19.0"])
    }

    /// A reminder that never reached the system does not use up the day.
    @Test func failedReminderIsRetriedOnNextUnlock() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        spy.succeeds = false
        await c.handleUnlockForTest()
        spy.succeeds = true
        await c.handleUnlockForTest()
        await c.handleUnlockForTest()
        #expect(spy.posted.count == 3)
    }

    // MARK: version status (dropdown icon)

    @Test func statusUnknownBeforeAnyCheck() {
        #expect(makeChecker(current: "0.18.7", client: StubClient()).status == .unknown)
    }

    @Test func statusCurrentAfterSuccessfulCheck() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.status == .current)
    }

    @Test func statusOutdatedWhenNewerExists() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        #expect(c.status == .outdated)
    }

    @Test func statusCheckingWhileInFlight() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7"))]
        let c = makeChecker(current: "0.18.7", client: client)
        var seen: UpdateChecker.Status?
        client.onFetch = { seen = c.status }
        await c.tickForTest()
        #expect(seen == .checking)
    }

    /// A failed check keeps the last known answer rather than guessing.
    @Test func statusKeepsLastAnswerAfterFailure() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7")), .failure]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        await c.tickForTest()
        #expect(c.status == .current)
    }

    @Test func statusUnknownWhenOffOrDevBuild() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7"))]
        let c = makeChecker(current: "0.18.7", client: client)
        await c.tickForTest()
        c.enabled = false
        #expect(c.status == .unknown)
        #expect(makeChecker(current: "0.0.0", client: StubClient()).status == .unknown)
    }

    /// The morning case: wake starts a check, the unlock lands while it is
    /// in flight. The reminder must follow that check, not be dropped.
    @Test func unlockDuringInFlightCheckRemindsAfterIt() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .release(release("v0.19.0"))]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()                       // announced
        var askedGitHub: Bool?
        client.whileFetching = { askedGitHub = await c.handleUnlock() }
        await c.tickForTest()                       // unlock arrives mid-fetch
        #expect(askedGitHub == false)
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
    }

    /// Network not up yet right after unlock: the recheck fails, but the
    /// release found earlier is still waiting, so remind anyway.
    @Test func failedUnlockRecheckStillReminds() async {
        let client = StubClient()
        client.queue = [.release(release("v0.19.0")), .failure]
        let spy = SpyNotifier()
        let c = makeChecker(current: "0.18.7", client: client, notifier: spy)
        await c.tickForTest()
        now += 24 * 3600
        await c.handleUnlockForTest()
        #expect(client.calls == 2)
        #expect(spy.posted == ["v0.19.0", "v0.19.0"])
    }

    // MARK: popover text

    @Test func rowAppearsOnlyWhenAReleaseIsAvailable() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7")), .release(release("v0.19.0"))]
        let c = makeChecker(current: "0.18.7", client: client)
        #expect(c.rowTitle == nil, "never checked")
        await c.tickForTest()
        #expect(c.rowTitle == nil, "current")
        await c.tickForTest()
        #expect(c.rowTitle == "Update available: v0.19.0")
        c.enabled = false
        #expect(c.rowTitle == nil, "off hides it")
    }

    @Test func statusTextFollowsTheLastCheck() async {
        let client = StubClient()
        client.queue = [.release(release("v0.18.7")), .release(release("v0.19.0")), .failure, .rateLimited(retryAfter: nil)]
        let c = makeChecker(current: "0.18.7", client: client)
        #expect(c.statusText == nil, "nothing to say before a check")
        var during: String?
        client.onFetch = { during = c.statusText }
        await c.tickForTest()
        #expect(during == "Checking…")
        #expect(c.statusText == "Up to date")
        client.onFetch = nil
        await c.tickForTest()
        #expect(c.statusText == "Update available: v0.19.0")
        await c.tickForTest()
        #expect(c.statusText == "Last check failed")
        await c.tickForTest()
        #expect(c.statusText == "Rate-limited")
        #expect(makeChecker(current: "0.0.0", client: StubClient()).statusText == "Off for development builds")
        c.enabled = false
        #expect(c.statusText == nil)
    }

    @Test func everyLinkIsTheConstantSite() {
        #expect(AppLinks.website.absoluteString == "https://ccsessiondoctor.app")
    }

    @Test func theKeysAreNamespaced() {
        #expect(UpdateChecker.enabledKey.hasPrefix("cc-session-doctor."))
        #expect(UpdateChecker.notifiedTagKey.hasPrefix("cc-session-doctor."))
        #expect(UpdateChecker.remindedDayKey.hasPrefix("cc-session-doctor."))
        #expect(GitHubReleaseClient.defaultURL().absoluteString.hasSuffix("/repos/dmytro-vovk/cc-session-doctor/releases/latest")
                || ProcessInfo.processInfo.environment["CCSD_RELEASES_URL"] != nil)
    }
}

/// The popover renders with and without a checker; without one (snapshots) it is the old popover.
@MainActor @Suite(.serialized) struct PopoverUpdateRenderTests {
    @Test func theRowAddsHeightOnlyWhenAReleaseIsAvailable() async throws {
        @MainActor final class Stub: UpdateCheckClient {
            func fetchLatest() async -> UpdateFetchResult {
                .release(LatestRelease(tag: "v9.0.0", version: AppVersion(major: 9, minor: 0, patch: 0)))
            }
        }
        let suite = "cc-session-doctor.PopoverUpdateRenderTests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let checker = UpdateChecker(client: Stub(), currentVersion: "0.1.0", defaults: UserDefaults(suiteName: suite)!)
        let store = isolatedStore()
        store.show(SampleReports.clear(now: 1_796_400_000))
        func height(_ updates: UpdateChecker?) throws -> Int {
            let png = try #require(Snapshot.png(PopoverView(store: store, updates: updates), width: 320))
            return try #require(NSBitmapImageRep(data: png)).pixelsHigh
        }
        let without = try height(nil)
        let idle = try height(checker)
        #expect(idle == without, "no release known: same popover")
        await checker.tickForTest()
        #expect(checker.rowTitle == "Update available: v9.0.0")
        #expect(try height(checker) > without, "the row shows")
    }
}

/// Review fixes (2026-12-12): no wiring outside a bundle, no idle timer, rate-limit waits survive a
/// toggle, redirects refused.
@MainActor @Suite final class UpdateCheckerGuardTests {
    @MainActor final class Stub: UpdateCheckClient {
        var queue: [UpdateFetchResult] = []
        func fetchLatest() async -> UpdateFetchResult { queue.isEmpty ? .failure : queue.removeFirst() }
    }

    private let suiteName = "cc-session-doctor.UpdateCheckerGuardTests-\(UUID().uuidString)"
    private var now: Int64 = 1_000_000
    deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    private func checker(_ current: String?, _ client: Stub = Stub()) -> UpdateChecker {
        UpdateChecker(client: client, currentVersion: current, defaults: UserDefaults(suiteName: suiteName)!,
                      clock: { [unowned self] in self.now }, sleep: { _ in })
    }

    /// `UNUserNotificationCenter.current()` throws in a process without a bundle (`swift run`).
    @Test func nothingIsWiredOutsideAnAppBundle() {
        let w = UpdateWiring(checker: checker("0.1.0"))
        #expect(!w.start(inAppBundle: false))
    }

    /// A build without a version never checks, so it must not keep a 30-second timer firing either.
    @Test func aBuildThatCannotCheckSchedulesNoTimer() {
        let c = checker(nil)
        c.start()
        #expect(c.scheduledDelay == nil)
        c.enabled = false
        c.enabled = true
        #expect(c.scheduledDelay == nil)
        c.stop()
    }

    @Test func aVersionedBuildSchedulesTheLaunchCheck() {
        let c = checker("0.1.0")
        c.start()
        #expect(c.scheduledDelay == UpdateChecker.launchDelay)
        c.stop()
        #expect(c.scheduledDelay == nil)
    }

    /// Turning checks off and on inside GitHub's retry wait must not ask again sooner.
    @Test func reEnablingWaitsOutARateLimit() async {
        let client = Stub()
        client.queue = [.rateLimited(retryAfter: 7200)]
        let c = checker("0.1.0", client)
        c.start()
        await c.tickForTest()
        now += 600
        c.enabled = false
        c.enabled = true
        #expect(c.scheduledDelay == 6600)
        c.stop()
    }

    /// A clock set back after the rate-limited check must not stretch the wait past GitHub's hint.
    @Test func aClockSetBackDoesNotStretchARateLimitWait() async {
        let client = Stub()
        client.queue = [.rateLimited(retryAfter: 7200)]
        let c = checker("0.1.0", client)
        c.start()
        await c.tickForTest()
        now -= 5000
        c.enabled = false
        c.enabled = true
        #expect(c.scheduledDelay == 7200)
        c.stop()
    }

    @Test func redirectsAreRefused() async {
        let task = URLSession(configuration: .ephemeral).dataTask(with: URL(string: "https://example.invalid/")!)
        let redirect = HTTPURLResponse(url: URL(string: "https://example.invalid/")!, statusCode: 301, httpVersion: nil,
                                       headerFields: ["Location": "https://example.invalid/other"])!
        let followed: URLRequest? = await withCheckedContinuation { done in
            GitHubReleaseClient.NoRedirects().urlSession(.shared, task: task, willPerformHTTPRedirection: redirect,
                                                         newRequest: URLRequest(url: URL(string: "https://example.invalid/other")!)) {
                done.resume(returning: $0)
            }
        }
        #expect(followed == nil)
    }
}
