import XCTest
@testable import VibeBrokerNet
@testable import VibeBrokerCore

final class EventRouterNotifyTests: XCTestCase {

    /// Build a config with notifications enabled and debounce off so renders are synchronous.
    private func enabledConfig(triggers: Set<State> = [.waitingInput, .needsAuth, .done]) -> Config {
        let base = BrokerEmulatedDriverSolidTests().makeConfigForBreathe()
        return Config(
            broker: base.broker,
            homeAssistant: base.homeAssistant,
            behavior: BehaviorConfig(
                sessionTtlSeconds: base.behavior.sessionTtlSeconds,
                errorAutoClearSeconds: base.behavior.errorAutoClearSeconds,
                doneBlinkSeconds: base.behavior.doneBlinkSeconds,
                waitingInputBlinkSeconds: base.behavior.waitingInputBlinkSeconds,
                debounceMillis: 0
            ),
            colors: base.colors,
            notifications: NotificationConfig(
                enabled: true,
                serverURL: URL(string: "https://api.day.app")!,
                deviceKey: "k",
                triggerStates: triggers
            )
        )
    }

    private func post(_ router: EventRouter, hook: String, body: String) async {
        let req = HTTPRequest(method: "POST", path: "/event",
                              query: ["hook": hook], headers: [:], body: Data(body.utf8))
        _ = await router.handle(req)
    }

    func testNotifiesOnTransitionIntoDone() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await post(router, hook: "UserPromptSubmit", body: #"{"session_id":"s1","cwd":"/Users/me/proj"}"#)
        await post(router, hook: "Stop", body: #"{"session_id":"s1","cwd":"/Users/me/proj"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.events.map(\.state), [.done])
        XCTAssertEqual(spy.events.first?.cwd, "/Users/me/proj")
    }

    func testNotifiesOnWaitingAndNeedsAuth() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await post(router, hook: "Notification", body: #"{"session_id":"s1","message":"waiting for your input"}"#)
        await post(router, hook: "Notification", body: #"{"session_id":"s2","message":"permission to run"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        let states = Set(spy.events.map(\.state))
        XCTAssertEqual(states, [.waitingInput, .needsAuth])
    }

    func testDoesNotNotifyForNonTriggerStates() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await post(router, hook: "UserPromptSubmit", body: #"{"session_id":"s1"}"#)
        await post(router, hook: "PreCompact", body: #"{"session_id":"s1"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(spy.events.isEmpty)
    }

    func testDoesNotNotifyWhenPaused() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await router.setPaused(true)
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(spy.events.isEmpty)
    }

    func testDoesNotNotifyOnRepeatedSameState() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await post(router, hook: "Notification", body: #"{"session_id":"s1","message":"waiting"}"#)
        await post(router, hook: "Notification", body: #"{"session_id":"s1","message":"waiting again"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.events.count, 1)
    }

    func testDoneWorkingDoneNotifiesTwice() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)
        await post(router, hook: "UserPromptSubmit", body: #"{"session_id":"s1"}"#)
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.events.map(\.state), [.done, .done])
    }

    func testDoesNotNotifyWhenDisabled() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let cfg = BrokerEmulatedDriverSolidTests().makeConfigForBreathe()
        let router = EventRouter(store: store, driver: SpyDriver(), config: cfg, notifier: spy)
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(spy.events.isEmpty)
    }

    func testRespectsCustomTriggerSubset() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(triggers: [.done]), notifier: spy)
        await post(router, hook: "Notification", body: #"{"session_id":"s1","message":"waiting"}"#)
        await post(router, hook: "Stop", body: #"{"session_id":"s2"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.events.map(\.state), [.done])
    }
}
