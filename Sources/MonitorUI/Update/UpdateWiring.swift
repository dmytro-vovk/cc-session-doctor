import AppKit
import Foundation

/// Owns the one `UpdateChecker` of the running app and hooks it to the system
/// (notification delegate, wake, screen lock). Nothing here runs until
/// `start()`, which only the real app launch calls: never `--snapshot`, `ccsd`
/// or tests, which may still build the checker's inert shell by touching
/// `shared`.
@MainActor
public final class UpdateWiring {
    public static let shared = UpdateWiring()

    public let checker: UpdateChecker
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var started = false

    init(checker: UpdateChecker? = nil) {
        let version = UpdateChecker.bundleVersion
        self.checker = checker ?? UpdateChecker(
            client: GitHubReleaseClient(userAgent: "CCSessionDoctor/\(version ?? "0")"),
            currentVersion: version,
            notifier: UpdateNotifier.shared
        )
    }

    /// False, touching nothing, outside a `.app` bundle (`swift run`): the notification center
    /// throws there.
    @discardableResult
    public func start(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> Bool {
        guard bundleIdentifier != nil else { return false }
        guard !started else { return true }
        started = true
        UpdateNotifier.shared.install()
        let checker = checker
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor () -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in act() }
            }
            observers.append((center, token))
        }
        // A timer may have slept through its deadline.
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { checker.checkIfDue() }
        // The user sits down: recheck, and remind once a day while a release waits.
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) {
            checker.screenUnlocked()
        }
        // Locked again before the unlock was acted on: drop it.
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) {
            checker.screenLocked()
        }
        checker.start()
        return true
    }
}
