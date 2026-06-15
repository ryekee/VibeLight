import XCTest
@testable import VibeBrokerNet
@testable import VibeBrokerCore

/// Records every event it is asked to deliver. Thread-safe.
final class SpyNotifier: Notifier, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [NotificationEvent] = []
    var events: [NotificationEvent] {
        lock.lock(); defer { lock.unlock() }
        return _events
    }
    func notify(_ event: NotificationEvent) async {
        lock.lock(); defer { lock.unlock() }
        _events.append(event)
    }
}

final class NoopNotifierTests: XCTestCase {
    func testNoopNotifierDoesNothing() async {
        let n = NoopNotifier()
        await n.notify(NotificationEvent(state: .done, cwd: "/p", sessionId: "s1", message: nil))
        // No crash, no state — the test simply asserts the protocol compiles and runs.
    }

    func testSpyNotifierRecords() async {
        let spy = SpyNotifier()
        await spy.notify(NotificationEvent(state: .needsAuth, cwd: "/p", sessionId: "s1", message: "x"))
        XCTAssertEqual(spy.events.count, 1)
        XCTAssertEqual(spy.events.first?.state, .needsAuth)
    }
}
