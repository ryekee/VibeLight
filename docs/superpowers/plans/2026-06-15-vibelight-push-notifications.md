# Bark Push Notifications Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add optional per-session push notifications via [Bark](https://github.com/Finb/Bark) that fire when a Claude Code session enters `WAITING_INPUT`, `NEEDS_AUTH`, or `DONE`, alongside the existing light signal.

**Architecture:** A `Notifier` protocol (parallel to `LightDriver`) lives in `VibeBrokerNet`; `EventRouter` does per-session edge detection and calls the notifier on transitions into trigger states. `BarkNotifier` POSTs JSON to `<serverURL>/<deviceKey>` with smart defaults (group-by-project, `timeSensitive` for needs-you states, per-state sounds). Config lives in `VibeBrokerCore` (`NotificationConfig`); the app exposes a `NotificationsPage` settings page and stores the device key in a file (`PushKeyStore`, mirroring `TokenStore`).

**Tech Stack:** Swift 5.9, Swift Package Manager, XCTest, `URLSession`, SwiftUI (menu-bar app).

**Backward-compatibility contract (read first):** Many existing call sites build `Config(...)` and `EventRouter(...)` without the new parameters. Every new initializer parameter introduced here MUST be defaulted so existing call sites keep compiling. This is enforced by running the full `swift test` suite after each task.

**Verification conventions (from the existing codebase):**
- `VibeBrokerCore` and `VibeBrokerNet` are unit-tested (`VibeBrokerCoreTests`, `VibeBrokerNetTests`).
- The `vibelight-app` executable target is NOT test-importable. App-layer code (Tasks 6–8) is verified by `swift build` + a manual smoke check, exactly as the existing `SettingsStore`/`ConfigBuilder`/UI code is.
- Network HTTP is tested with the existing `MockURLProtocol` (defined in `Tests/VibeBrokerNetTests/HAClientTests.swift`, same target — reuse it, do not redefine).

---

## File Structure

**Created:**
- `Sources/VibeBrokerCore/NotificationConfig.swift` — push config value type + parsing.
- `Sources/VibeBrokerNet/Notifier.swift` — `Notifier` protocol, `NotificationEvent`, `NoopNotifier`.
- `Sources/VibeBrokerNet/BarkNotifier.swift` — Bark HTTP implementation + `sendTest()` + request building.
- `Sources/vibelight-app/Settings/PushKeyStore.swift` — file-backed device-key store.
- `Sources/vibelight-app/SettingsWindow/NotificationsPage.swift` — settings UI.
- `Tests/VibeBrokerNetTests/NotifierTestSupport.swift` — `SpyNotifier` test double.
- `Tests/VibeBrokerNetTests/BarkNotifierTests.swift` — Bark request/body/sendTest tests.
- `Tests/VibeBrokerNetTests/EventRouterNotifyTests.swift` — edge-detection notify matrix.

**Modified:**
- `Sources/VibeBrokerCore/Config.swift` — add `notifications` field + parse.
- `Sources/VibeBrokerNet/EventRouter.swift` — hold a `Notifier`, edge-detect, `setNotifier`.
- `Sources/VibeBrokerNet/BrokerHost.swift` — construct/reload notifier; `makeNotifier` factory.
- `Sources/vibelight-app/Settings/SettingsStore.swift` — push toggle/URL/trigger fields + device key.
- `Sources/vibelight-app/Settings/ConfigBuilder.swift` — wire `notifications` into `Config` + JSON.
- `Sources/vibelight-app/SettingsWindow/SettingsDestination.swift` — register `.notifications`.
- `Sources/vibelight-app/SettingsWindow/SettingsWindow.swift` — route to `NotificationsPage`.
- `Tests/VibeBrokerCoreTests/ConfigTests.swift` — notifications parse (present + absent).
- `Tests/VibeBrokerNetTests/BrokerHostTests.swift` — `makeNotifier` factory test.
- `Resources/config.example.json` — document the `notifications` block.
- `README.md` — document the feature.

---

## Task 1: `NotificationConfig` + `Config` integration (Core)

**Files:**
- Create: `Sources/VibeBrokerCore/NotificationConfig.swift`
- Modify: `Sources/VibeBrokerCore/Config.swift`
- Test: `Tests/VibeBrokerCoreTests/ConfigTests.swift`

- [ ] **Step 1: Write the failing tests**

Add these two tests to `Tests/VibeBrokerCoreTests/ConfigTests.swift` (inside the `ConfigTests` class):

```swift
    func testParseNotificationsBlock() throws {
        let json = #"""
        {
          "broker": { "port": 17345 },
          "homeAssistant": {
            "url": "http://homeassistant.local:8123",
            "token": "abc123",
            "lightEntity": "light.desk_strip"
          },
          "behavior": {
            "sessionTtlSeconds": 300, "errorAutoClearSeconds": 5,
            "doneBlinkSeconds": 2, "waitingInputBlinkSeconds": 3, "debounceMillis": 100
          },
          "colors": {
            "idle":         { "rgb": [80, 30, 120], "brightness": 80,  "effect": "solid" },
            "working":      { "rgb": [40, 120, 255], "brightness": 200, "effect": "breathe" },
            "compacting":   { "rgb": [240, 220, 60], "brightness": 200, "effect": "breathe" },
            "waiting_input":{ "rgb": [255, 140, 30], "brightness": 220, "effect": "blink_then_solid" },
            "needs_auth":   { "rgb": [255, 30, 30], "brightness": 230, "effect": "solid" },
            "error":        { "rgb": [255, 30, 30], "brightness": 230, "effect": "blink" },
            "done":         { "rgb": [80, 30, 120], "brightness": 200, "effect": "blink" }
          },
          "notifications": {
            "enabled": true,
            "serverURL": "https://api.day.app",
            "deviceKey": "DEVICEKEY",
            "triggerStates": ["waiting_input", "needs_auth", "done"]
          }
        }
        """#
        let cfg = try Config.parse(Data(json.utf8))
        XCTAssertTrue(cfg.notifications.enabled)
        XCTAssertEqual(cfg.notifications.serverURL.absoluteString, "https://api.day.app")
        XCTAssertEqual(cfg.notifications.deviceKey, "DEVICEKEY")
        XCTAssertEqual(cfg.notifications.triggerStates, [.waitingInput, .needsAuth, .done])
    }

    func testMissingNotificationsDefaultsToDisabled() throws {
        let cfg = try Config.parse(Data(validJSON.utf8))
        XCTAssertFalse(cfg.notifications.enabled)
        XCTAssertEqual(cfg.notifications.deviceKey, "")
        XCTAssertEqual(cfg.notifications.triggerStates, [.waitingInput, .needsAuth, .done])
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ConfigTests`
Expected: compile failure — `Config` has no member `notifications`.

- [ ] **Step 3: Create `NotificationConfig`**

Create `Sources/VibeBrokerCore/NotificationConfig.swift`:

```swift
import Foundation

/// Optional push-notification config. Encodes `triggerStates` as an array of
/// `State.serializedName` strings so the JSON matches the `colors` block's
/// naming convention (e.g. "waiting_input", not "waitingInput").
public struct NotificationConfig: Sendable, Equatable {
    public let enabled: Bool
    public let serverURL: URL
    public let deviceKey: String
    public let triggerStates: Set<State>

    public init(enabled: Bool, serverURL: URL, deviceKey: String, triggerStates: Set<State>) {
        self.enabled = enabled
        self.serverURL = serverURL
        self.deviceKey = deviceKey
        self.triggerStates = triggerStates
    }

    /// Used when a config file omits the `notifications` block.
    public static let disabled = NotificationConfig(
        enabled: false,
        serverURL: URL(string: "https://api.day.app")!,
        deviceKey: "",
        triggerStates: [.waitingInput, .needsAuth, .done]
    )
}

extension NotificationConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case enabled, serverURL, deviceKey, triggerStates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        serverURL = try c.decode(URL.self, forKey: .serverURL)
        deviceKey = try c.decode(String.self, forKey: .deviceKey)
        let names = try c.decode([String].self, forKey: .triggerStates)
        triggerStates = Set(names.compactMap { name in
            State.allCases.first { $0.serializedName == name }
        })
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(serverURL, forKey: .serverURL)
        try c.encode(deviceKey, forKey: .deviceKey)
        try c.encode(triggerStates.map { $0.serializedName }.sorted(), forKey: .triggerStates)
    }
}
```

- [ ] **Step 4: Integrate into `Config`**

In `Sources/VibeBrokerCore/Config.swift`, add the stored property + defaulted init param. Replace the `Config` struct's stored properties and `init` (lines 64–80) with:

```swift
public struct Config: Sendable {
    public let broker: BrokerConfig
    public let homeAssistant: HAConfig
    public let behavior: BehaviorConfig
    public let colors: [State: ColorConfig]
    public let notifications: NotificationConfig

    public init(
        broker: BrokerConfig,
        homeAssistant: HAConfig,
        behavior: BehaviorConfig,
        colors: [State: ColorConfig],
        notifications: NotificationConfig = .disabled
    ) {
        self.broker = broker
        self.homeAssistant = homeAssistant
        self.behavior = behavior
        self.colors = colors
        self.notifications = notifications
    }
```

In the same file, add `notifications` to the private `Raw` struct (after `let colors: [String: ColorConfig]`):

```swift
        let notifications: NotificationConfig?
```

And in `parse(_:)`, change the `return Config(...)` to pass it through:

```swift
        return Config(
            broker: raw.broker,
            homeAssistant: raw.homeAssistant,
            behavior: raw.behavior,
            colors: byState,
            notifications: raw.notifications ?? .disabled
        )
```

- [ ] **Step 5: Run tests to verify they pass**

Run: `swift test --filter ConfigTests`
Expected: PASS (all `ConfigTests` green, including the two new ones).

- [ ] **Step 6: Run the full suite (backward-compat gate)**

Run: `swift test`
Expected: PASS. The defaulted `notifications` param means every existing `Config(...)` call site still compiles.

- [ ] **Step 7: Commit**

```bash
git add Sources/VibeBrokerCore/NotificationConfig.swift Sources/VibeBrokerCore/Config.swift Tests/VibeBrokerCoreTests/ConfigTests.swift
git commit -m "feat(core): NotificationConfig + Config.notifications with backward-compat default"
```

---

## Task 2: `Notifier` protocol, `NotificationEvent`, `NoopNotifier` (Net)

**Files:**
- Create: `Sources/VibeBrokerNet/Notifier.swift`
- Create: `Tests/VibeBrokerNetTests/NotifierTestSupport.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/VibeBrokerNetTests/NotifierTestSupport.swift` (this file holds the `SpyNotifier` test double reused by later tasks, plus a sanity test):

```swift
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter NoopNotifierTests`
Expected: compile failure — `Notifier`, `NotificationEvent`, `NoopNotifier` are undefined.

- [ ] **Step 3: Create the types**

Create `Sources/VibeBrokerNet/Notifier.swift`:

```swift
import Foundation
import VibeBrokerCore

/// The minimal info needed to deliver a push for a single session transition.
public struct NotificationEvent: Sendable, Equatable {
    public let state: State
    public let cwd: String?
    public let sessionId: String
    public let message: String?

    public init(state: State, cwd: String?, sessionId: String, message: String?) {
        self.state = state
        self.cwd = cwd
        self.sessionId = sessionId
        self.message = message
    }
}

/// Delivers push notifications. Parallel to `LightDriver`. Implementations must
/// never throw or block the caller — delivery is best-effort.
public protocol Notifier: Sendable {
    func notify(_ event: NotificationEvent) async
}

/// No-op implementation used when push is disabled or unconfigured.
public struct NoopNotifier: Notifier {
    public init() {}
    public func notify(_ event: NotificationEvent) async {}
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter NoopNotifierTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/VibeBrokerNet/Notifier.swift Tests/VibeBrokerNetTests/NotifierTestSupport.swift
git commit -m "feat(net): Notifier protocol, NotificationEvent, NoopNotifier"
```

---

## Task 3: `EventRouter` edge-detection notify (Net)

**Files:**
- Modify: `Sources/VibeBrokerNet/EventRouter.swift`
- Test: `Tests/VibeBrokerNetTests/EventRouterNotifyTests.swift`

This task adds per-session edge detection: when a session transitions *into* a trigger state, fire the notifier (unless paused or disabled).

- [ ] **Step 1: Write the failing tests**

Create `Tests/VibeBrokerNetTests/EventRouterNotifyTests.swift`:

```swift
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
        // working -> done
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
        await post(router, hook: "UserPromptSubmit", body: #"{"session_id":"s1"}"#)   // working
        await post(router, hook: "PreCompact", body: #"{"session_id":"s1"}"#)         // compacting
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(spy.events.isEmpty)
    }

    func testDoesNotNotifyWhenPaused() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        await router.setPaused(true)
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)   // -> done
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(spy.events.isEmpty)
    }

    func testDoesNotNotifyOnRepeatedSameState() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(), notifier: spy)
        // Two waiting notifications in a row — only the first is an edge.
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
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)            // done
        await post(router, hook: "UserPromptSubmit", body: #"{"session_id":"s1"}"#) // working
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)            // done again
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.events.map(\.state), [.done, .done])
    }

    func testDoesNotNotifyWhenDisabled() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        // makeConfigForBreathe leaves notifications == .disabled
        let cfg = BrokerEmulatedDriverSolidTests().makeConfigForBreathe()
        let router = EventRouter(store: store, driver: SpyDriver(), config: cfg, notifier: spy)
        await post(router, hook: "Stop", body: #"{"session_id":"s1"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(spy.events.isEmpty)
    }

    func testRespectsCustomTriggerSubset() async throws {
        let store = SessionStore(ttlSeconds: 300)
        let spy = SpyNotifier()
        // Only DONE triggers; waiting should be ignored.
        let router = EventRouter(store: store, driver: SpyDriver(),
                                 config: enabledConfig(triggers: [.done]), notifier: spy)
        await post(router, hook: "Notification", body: #"{"session_id":"s1","message":"waiting"}"#)
        await post(router, hook: "Stop", body: #"{"session_id":"s2"}"#)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.events.map(\.state), [.done])
    }
}
```

(`SpyDriver` already exists in `EventRouterTests.swift` in the same target; reuse it.)

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter EventRouterNotifyTests`
Expected: compile failure — `EventRouter.init` has no `notifier:` parameter.

- [ ] **Step 3: Add the notifier to `EventRouter`**

In `Sources/VibeBrokerNet/EventRouter.swift`:

(a) Add a stored property next to `private var driver` (after line 6):

```swift
    private var notifier: any Notifier
```

(b) Replace the initializer (lines 39–43) with one that accepts a defaulted notifier (default keeps existing call sites compiling):

```swift
    public init(store: SessionStore, driver: any LightDriver, config: Config,
                notifier: any Notifier = NoopNotifier()) {
        self.store = store
        self.driver = driver
        self.config = config
        self.notifier = notifier
    }
```

(c) Add a setter next to `setDriver` (after line 33):

```swift
    public func setNotifier(_ newNotifier: any Notifier) {
        notifier = newNotifier
    }
```

- [ ] **Step 4: Add edge detection in `handleEvent`**

In `Sources/VibeBrokerNet/EventRouter.swift`, replace the body of `handleEvent` (lines 62–84) with the version below. The changes: capture `before` state, then call `maybeNotify` after the post-handle snapshot.

```swift
    private func handleEvent(_ request: HTTPRequest) async -> HTTPResponse {
        guard let hookName = request.query["hook"] else {
            return HTTPResponse(status: 400, body: Data("missing hook".utf8))
        }
        do {
            let event = try HookEvent.parse(hookName: hookName, body: request.body)

            let before = await store.snapshot()[event.sessionId]?.state
            await store.handle(event)

            errorClearTasks[event.sessionId]?.cancel()
            errorClearTasks.removeValue(forKey: event.sessionId)

            await renderEffective()

            let snapshot = await store.snapshot()
            if let record = snapshot[event.sessionId] {
                maybeNotify(record: record, previous: before, message: event.notificationMessage)
                if record.state == .error {
                    scheduleErrorClear(sessionId: event.sessionId)
                }
            }

            return HTTPResponse(status: 204, body: Data())
        } catch {
            return HTTPResponse(status: 400, body: Data("\(error)".utf8))
        }
    }

    /// Fire a push when a session crosses *into* a configured trigger state.
    /// Pause silences push; "away" is not wired to `paused`, so push still fires when away.
    private func maybeNotify(record: SessionRecord, previous: State?, message: String?) {
        guard config.notifications.enabled,
              record.state != previous,
              config.notifications.triggerStates.contains(record.state),
              !paused else { return }
        let event = NotificationEvent(
            state: record.state, cwd: record.cwd,
            sessionId: record.id, message: message
        )
        let notifier = self.notifier
        Task { await notifier.notify(event) }
    }
```

- [ ] **Step 5: Run tests to verify they pass**

Run: `swift test --filter EventRouterNotifyTests`
Expected: PASS (all 8 tests).

- [ ] **Step 6: Run the full suite (backward-compat gate)**

Run: `swift test`
Expected: PASS. Existing `EventRouter(store:driver:config:)` call sites still compile via the defaulted `notifier`.

- [ ] **Step 7: Commit**

```bash
git add Sources/VibeBrokerNet/EventRouter.swift Tests/VibeBrokerNetTests/EventRouterNotifyTests.swift
git commit -m "feat(net): per-session edge-detection push in EventRouter"
```

---

## Task 4: `BarkNotifier` + `sendTest()` (Net)

**Files:**
- Create: `Sources/VibeBrokerNet/BarkNotifier.swift`
- Test: `Tests/VibeBrokerNetTests/BarkNotifierTests.swift`

- [ ] **Step 1: Write the failing tests**

Create `Tests/VibeBrokerNetTests/BarkNotifierTests.swift`. The request/body builders are pure static functions tested directly; `sendTest()` is tested via the existing `MockURLProtocol`.

```swift
import XCTest
@testable import VibeBrokerNet
@testable import VibeBrokerCore

final class BarkNotifierTests: XCTestCase {

    private func cfg(server: String = "https://api.day.app", key: String = "KEY123") -> NotificationConfig {
        NotificationConfig(enabled: true, serverURL: URL(string: server)!,
                           deviceKey: key, triggerStates: [.waitingInput, .needsAuth, .done])
    }

    func testBuildRequestPostsToKeyEndpoint() throws {
        let event = NotificationEvent(state: .done, cwd: "/Users/me/proj", sessionId: "s1", message: nil)
        let req = try XCTUnwrap(BarkNotifier.buildRequest(config: cfg(), event: event))
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.absoluteString, "https://api.day.app/KEY123")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testBuildRequestNilWhenKeyEmpty() {
        let event = NotificationEvent(state: .done, cwd: "/p", sessionId: "s1", message: nil)
        XCTAssertNil(BarkNotifier.buildRequest(config: cfg(key: ""), event: event))
    }

    func testSelfHostedServerURLPreservesPath() throws {
        let event = NotificationEvent(state: .done, cwd: "/p", sessionId: "s1", message: nil)
        let req = try XCTUnwrap(BarkNotifier.buildRequest(config: cfg(server: "https://push.example.com/bark"), event: event))
        XCTAssertEqual(req.url?.absoluteString, "https://push.example.com/bark/KEY123")
    }

    func testBodyWaitingInputIsTimeSensitiveWithBell() {
        let event = NotificationEvent(state: .waitingInput, cwd: "/Users/me/proj", sessionId: "s1", message: nil)
        let body = BarkNotifier.body(for: event)
        XCTAssertEqual(body["title"] as? String, "⏳ Claude 在等你")
        XCTAssertEqual(body["level"] as? String, "timeSensitive")
        XCTAssertEqual(body["sound"] as? String, "bell")
        XCTAssertEqual(body["group"] as? String, "proj")
    }

    func testBodyNeedsAuthIsTimeSensitiveWithAlarm() {
        let event = NotificationEvent(state: .needsAuth, cwd: "/Users/me/proj", sessionId: "s1", message: nil)
        let body = BarkNotifier.body(for: event)
        XCTAssertEqual(body["title"] as? String, "🔐 需要你授权")
        XCTAssertEqual(body["level"] as? String, "timeSensitive")
        XCTAssertEqual(body["sound"] as? String, "alarm")
    }

    func testBodyDoneIsActiveWithNoSound() {
        let event = NotificationEvent(state: .done, cwd: "/Users/me/proj", sessionId: "s1", message: nil)
        let body = BarkNotifier.body(for: event)
        XCTAssertEqual(body["title"] as? String, "✅ Claude 跑完了")
        XCTAssertEqual(body["level"] as? String, "active")
        XCTAssertNil(body["sound"])
    }

    func testBodyIncludesProjectAndMessage() {
        let event = NotificationEvent(state: .waitingInput, cwd: "/Users/me/proj", sessionId: "s1", message: "需要你确认")
        let body = BarkNotifier.body(for: event)
        XCTAssertEqual(body["body"] as? String, "proj: 需要你确认")
    }

    func testBodyTruncatesLongMessage() {
        let long = String(repeating: "x", count: 150)
        let event = NotificationEvent(state: .done, cwd: "/p", sessionId: "s1", message: long)
        let text = (BarkNotifier.body(for: event)["body"] as? String) ?? ""
        XCTAssertTrue(text.hasSuffix("…"))
        XCTAssertLessThanOrEqual(text.count, "p: ".count + 101)
    }

    func testProjectLabelFallsBackToSessionWhenNoCwd() {
        let event = NotificationEvent(state: .done, cwd: nil, sessionId: "abcdef1234567890", message: nil)
        let body = BarkNotifier.body(for: event)
        XCTAssertEqual(body["group"] as? String, "session abcdef12")
    }

    func testSendTestSucceedsOn200() async throws {
        MockURLProtocol.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        let session = URLSession(configuration: ephemeralMockConfig())
        let notifier = BarkNotifier(config: cfg(), session: session)
        let result = await notifier.sendTest()
        if case .failure(let e) = result { XCTFail("expected success, got \(e)") }
    }

    func testSendTestFailsOn500() async throws {
        MockURLProtocol.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        let session = URLSession(configuration: ephemeralMockConfig())
        let notifier = BarkNotifier(config: cfg(), session: session)
        let result = await notifier.sendTest()
        guard case .failure(.server(500)) = result else {
            return XCTFail("expected .server(500), got \(result)")
        }
    }

    private func ephemeralMockConfig() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [MockURLProtocol.self]
        return c
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter BarkNotifierTests`
Expected: compile failure — `BarkNotifier` is undefined.

- [ ] **Step 3: Implement `BarkNotifier`**

Create `Sources/VibeBrokerNet/BarkNotifier.swift`:

```swift
import Foundation
import VibeBrokerCore

/// Delivers push notifications via a Bark server (`<serverURL>/<deviceKey>`).
/// Best-effort: `notify` swallows every error so it can never block or fail the
/// caller. `sendTest()` surfaces a Result so Settings can show a ✓/✗.
public final class BarkNotifier: Notifier, @unchecked Sendable {
    private let config: NotificationConfig
    private let session: URLSession

    public init(config: NotificationConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    public func notify(_ event: NotificationEvent) async {
        guard let request = Self.buildRequest(config: config, event: event) else { return }
        _ = try? await session.data(for: request)   // fire-and-forget; swallow all failures
    }

    public func sendTest() async -> Result<Void, BarkError> {
        let probe = NotificationEvent(state: .done, cwd: "VibeLight",
                                      sessionId: "test", message: "Test notification from VibeLight")
        guard let request = Self.buildRequest(config: config, event: probe) else {
            return .failure(.invalidConfig)
        }
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.transport) }
            guard (200..<300).contains(http.statusCode) else { return .failure(.server(http.statusCode)) }
            return .success(())
        } catch {
            return .failure(.transport)
        }
    }

    public enum BarkError: Error, Equatable {
        case invalidConfig
        case transport
        case server(Int)
    }

    // MARK: - Pure builders (testable without network)

    static func buildRequest(config: NotificationConfig, event: NotificationEvent) -> URLRequest? {
        let key = config.deviceKey.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        var request = URLRequest(url: config.serverURL.appendingPathComponent(key))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 5.0
        guard let data = try? JSONSerialization.data(withJSONObject: body(for: event)) else { return nil }
        request.httpBody = data
        return request
    }

    static func body(for event: NotificationEvent) -> [String: Any] {
        let project = projectLabel(cwd: event.cwd, sessionId: event.sessionId)
        var payload: [String: Any] = [
            "title": title(for: event.state),
            "body": bodyText(project: project, message: event.message),
            "group": project,
            "level": level(for: event.state),
        ]
        if let sound = sound(for: event.state) { payload["sound"] = sound }
        return payload
    }

    static func title(for state: State) -> String {
        switch state {
        case .waitingInput: return "⏳ Claude 在等你"
        case .needsAuth:    return "🔐 需要你授权"
        case .done:         return "✅ Claude 跑完了"
        default:            return "VibeLight"
        }
    }

    static func level(for state: State) -> String {
        switch state {
        case .waitingInput, .needsAuth: return "timeSensitive"
        default:                        return "active"
        }
    }

    static func sound(for state: State) -> String? {
        switch state {
        case .waitingInput: return "bell"
        case .needsAuth:    return "alarm"
        default:            return nil
        }
    }

    static func bodyText(project: String, message: String?) -> String {
        guard let message, !message.isEmpty else { return project }
        let trimmed = message.count > 100 ? String(message.prefix(100)) + "…" : message
        return "\(project): \(trimmed)"
    }

    static func projectLabel(cwd: String?, sessionId: String) -> String {
        if let cwd, !cwd.isEmpty {
            let name = (cwd as NSString).lastPathComponent
            return name.isEmpty ? cwd : name
        }
        return "session \(sessionId.prefix(8))"
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter BarkNotifierTests`
Expected: PASS (all builder + sendTest tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/VibeBrokerNet/BarkNotifier.swift Tests/VibeBrokerNetTests/BarkNotifierTests.swift
git commit -m "feat(net): BarkNotifier with smart-default payload + sendTest"
```

---

## Task 5: Wire notifier into `BrokerHost` (Net)

**Files:**
- Modify: `Sources/VibeBrokerNet/BrokerHost.swift`
- Test: `Tests/VibeBrokerNetTests/BrokerHostTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `Tests/VibeBrokerNetTests/BrokerHostTests.swift` (inside the first `BrokerHostTests`-style class; if unsure, add a new class at end of file):

```swift
final class BrokerHostNotifierTests: XCTestCase {
    private func baseConfig() -> Config {
        Config(
            broker: BrokerConfig(port: 0),
            homeAssistant: HAConfig(url: URL(string: "http://h:8123")!, token: "t", lightEntity: "light.x"),
            behavior: BehaviorConfig(sessionTtlSeconds: 300, errorAutoClearSeconds: 5,
                                     doneBlinkSeconds: 2, waitingInputBlinkSeconds: 3, debounceMillis: 0),
            colors: [
                .idle:         ColorConfig(rgb: [80, 30, 120],  brightness: 80,  effect: .solid),
                .working:      ColorConfig(rgb: [40, 120, 255], brightness: 200, effect: .breathe),
                .compacting:   ColorConfig(rgb: [240, 220, 60], brightness: 200, effect: .breathe),
                .waitingInput: ColorConfig(rgb: [255, 140, 30], brightness: 220, effect: .blinkThenSolid),
                .needsAuth:    ColorConfig(rgb: [255, 30, 30],  brightness: 230, effect: .solid),
                .error:        ColorConfig(rgb: [255, 30, 30],  brightness: 230, effect: .blink),
                .done:         ColorConfig(rgb: [80, 30, 120],  brightness: 200, effect: .blink),
            ]
        )
    }

    func testMakeNotifierReturnsNoopWhenDisabled() {
        let n = BrokerHost.makeNotifier(config: baseConfig())   // notifications == .disabled
        XCTAssertTrue(n is NoopNotifier)
    }

    func testMakeNotifierReturnsNoopWhenEnabledButKeyEmpty() {
        let base = baseConfig()
        let cfg = Config(broker: base.broker, homeAssistant: base.homeAssistant,
                         behavior: base.behavior, colors: base.colors,
                         notifications: NotificationConfig(enabled: true,
                            serverURL: URL(string: "https://api.day.app")!, deviceKey: "  ",
                            triggerStates: [.done]))
        XCTAssertTrue(BrokerHost.makeNotifier(config: cfg) is NoopNotifier)
    }

    func testMakeNotifierReturnsBarkWhenEnabledWithKey() {
        let base = baseConfig()
        let cfg = Config(broker: base.broker, homeAssistant: base.homeAssistant,
                         behavior: base.behavior, colors: base.colors,
                         notifications: NotificationConfig(enabled: true,
                            serverURL: URL(string: "https://api.day.app")!, deviceKey: "abc",
                            triggerStates: [.done]))
        XCTAssertTrue(BrokerHost.makeNotifier(config: cfg) is BarkNotifier)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter BrokerHostNotifierTests`
Expected: compile failure — `BrokerHost.makeNotifier` is undefined.

- [ ] **Step 3: Add the factory + wire it in**

In `Sources/VibeBrokerNet/BrokerHost.swift`:

(a) Add a stored property after `private var driver: any LightDriver` (line 13):

```swift
    private var notifier: any Notifier
```

(b) Add the factory as a static method (place it just above `public init`):

```swift
    static func makeNotifier(config: Config) -> any Notifier {
        let n = config.notifications
        guard n.enabled, !n.deviceKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            return NoopNotifier()
        }
        return BarkNotifier(config: n)
    }
```

(c) In `init` (lines 20–34), construct the notifier and pass it to the router. Replace the body with:

```swift
    public init(config: Config) {
        self.config = config
        self.store = SessionStore(ttlSeconds: config.behavior.sessionTtlSeconds)
        self.haClient = HAClient(
            baseURL: config.homeAssistant.url,
            token: config.homeAssistant.token
        )
        let initial = BrokerEmulatedDriver(client: haClient, config: config)
        self.driver = initial
        let initialNotifier = Self.makeNotifier(config: config)
        self.notifier = initialNotifier
        self.router = EventRouter(store: store, driver: initial, config: config, notifier: initialNotifier)
        let router = self.router
        self.listener = HTTPListener(port: config.broker.port) { request in
            await router.handle(request)
        }
    }
```

(d) In `reload(config:)` (lines 123–134), rebuild and set the notifier. Add after `await router.setDriver(driver)`:

```swift
        let newNotifier = Self.makeNotifier(config: newConfig)
        notifier = newNotifier
        await router.setNotifier(newNotifier)
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter BrokerHostNotifierTests`
Expected: PASS.

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: PASS (81 existing tests + all new tests).

- [ ] **Step 6: Commit**

```bash
git add Sources/VibeBrokerNet/BrokerHost.swift Tests/VibeBrokerNetTests/BrokerHostTests.swift
git commit -m "feat(net): construct/reload Notifier in BrokerHost"
```

---

## Task 6: `PushKeyStore` file-backed device key (app)

**Files:**
- Create: `Sources/vibelight-app/Settings/PushKeyStore.swift`

The app target isn't unit-tested; verify by build. `PushKeyStore` mirrors `TokenStore` (file at `~/.config/vibelight/bark_key`, mode 0600), minus the Keychain migration (there's no legacy key to migrate).

- [ ] **Step 1: Create `PushKeyStore`**

Create `Sources/vibelight-app/Settings/PushKeyStore.swift`:

```swift
import Foundation

/// File-backed store for the Bark device key, at `~/.config/vibelight/bark_key`
/// (mode 0600), next to `config.json` and `ha_token`. Mirrors `TokenStore`.
enum PushKeyStore {
    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/vibelight/bark_key")
    }

    static func get() -> String? {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func set(_ value: String?) {
        let url = fileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        guard let value, !value.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try value.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Best-effort: a write failure leaves the prior value in place.
        }
    }
}
```

- [ ] **Step 2: Verify it builds**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 3: Commit**

```bash
git add Sources/vibelight-app/Settings/PushKeyStore.swift
git commit -m "feat(app): PushKeyStore file-backed Bark device key"
```

---

## Task 7: `SettingsStore` fields + `ConfigBuilder` wiring + config example (app)

**Files:**
- Modify: `Sources/vibelight-app/Settings/SettingsStore.swift`
- Modify: `Sources/vibelight-app/Settings/ConfigBuilder.swift`
- Modify: `Resources/config.example.json`
- Test: `Tests/VibeBrokerNetTests/ConfigBuilderTests.swift` (round-trip incl. notifications)

- [ ] **Step 1: Write the failing round-trip test**

Add to `Tests/VibeBrokerNetTests/ConfigBuilderTests.swift` (inside the `ConfigBuilderTests` class). This mirrors the existing JSON-shape replication and asserts `Config.parse` accepts a `notifications` block produced the way `writeConfigJSON` will produce it:

```swift
    func testNotificationsRoundTripsThroughConfigJSON() throws {
        let raw: [String: Any] = [
            "broker": ["port": 17345],
            "homeAssistant": ["url": "http://h:8123", "token": "tk", "lightEntity": "light.x"],
            "behavior": [
                "sessionTtlSeconds": 300, "errorAutoClearSeconds": 5,
                "doneBlinkSeconds": 2, "waitingInputBlinkSeconds": 3, "debounceMillis": 100,
            ],
            "colors": [
                "idle":         ["rgb": [80, 30, 120],  "brightness": 80,  "effect": "solid"],
                "working":      ["rgb": [40, 120, 255], "brightness": 200, "effect": "breathe"],
                "compacting":   ["rgb": [240, 220, 60], "brightness": 200, "effect": "breathe"],
                "waiting_input":["rgb": [255, 140, 30], "brightness": 220, "effect": "blink_then_solid"],
                "needs_auth":   ["rgb": [255, 30, 30],  "brightness": 230, "effect": "solid"],
                "error":        ["rgb": [255, 30, 30],  "brightness": 230, "effect": "blink"],
                "done":         ["rgb": [80, 30, 120],  "brightness": 200, "effect": "blink"],
            ],
            "notifications": [
                "enabled": true,
                "serverURL": "https://api.day.app",
                "deviceKey": "DK",
                "triggerStates": ["done", "needs_auth"],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let cfg = try Config.parse(data)
        XCTAssertTrue(cfg.notifications.enabled)
        XCTAssertEqual(cfg.notifications.deviceKey, "DK")
        XCTAssertEqual(cfg.notifications.triggerStates, [.done, .needsAuth])
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ConfigBuilderTests`

Expected: FAIL — currently `Config.parse` ignores `notifications`? No: after Task 1 it parses it. This test should actually PASS already if Task 1 is done. Run it; if it PASSES, that confirms parse support — proceed to the build wiring below (the test still guards regressions). If it FAILS, Task 1 is incomplete — fix Task 1 first.

> Note: this test exercises Core parsing (already implemented in Task 1). It is included here so the ConfigBuilder JSON shape is pinned next to the code that writes it. The real work of Task 7 is the app wiring in Steps 3–5, which the app target compiles but does not unit-test.

- [ ] **Step 3: Add fields to `SettingsStore`**

In `Sources/vibelight-app/Settings/SettingsStore.swift`:

(a) Add published properties after `notifyOnHAError` (line 30):

```swift
    @Published var pushEnabled: Bool {
        didSet { defaults.set(pushEnabled, forKey: Keys.pushEnabled.rawValue); fire() }
    }
    @Published var barkServerURL: String {
        didSet { defaults.set(barkServerURL, forKey: Keys.barkServerURL.rawValue); fire() }
    }
    @Published var notifyWaitingInput: Bool {
        didSet { defaults.set(notifyWaitingInput, forKey: Keys.notifyWaitingInput.rawValue); fire() }
    }
    @Published var notifyNeedsAuth: Bool {
        didSet { defaults.set(notifyNeedsAuth, forKey: Keys.notifyNeedsAuth.rawValue); fire() }
    }
    @Published var notifyDone: Bool {
        didSet { defaults.set(notifyDone, forKey: Keys.notifyDone.rawValue); fire() }
    }
```

(b) Add the device-key accessor next to `haToken` (after line 49):

```swift
    var barkDeviceKey: String? {
        get { PushKeyStore.get() }
        set { PushKeyStore.set(newValue); fire() }
    }

    /// The set of states the user wants push for, derived from the three toggles.
    var pushTriggerStates: Set<VibeBrokerCore.State> {
        var s: Set<VibeBrokerCore.State> = []
        if notifyWaitingInput { s.insert(.waitingInput) }
        if notifyNeedsAuth { s.insert(.needsAuth) }
        if notifyDone { s.insert(.done) }
        return s
    }
```

(c) Initialize them in `init` (after the `notifyOnHAError` init line, line 77):

```swift
        self.pushEnabled = defaults.object(forKey: Keys.pushEnabled.rawValue) as? Bool ?? false
        self.barkServerURL = defaults.string(forKey: Keys.barkServerURL.rawValue) ?? "https://api.day.app"
        self.notifyWaitingInput = defaults.object(forKey: Keys.notifyWaitingInput.rawValue) as? Bool ?? true
        self.notifyNeedsAuth = defaults.object(forKey: Keys.notifyNeedsAuth.rawValue) as? Bool ?? true
        self.notifyDone = defaults.object(forKey: Keys.notifyDone.rawValue) as? Bool ?? true
```

(d) Reset them in `resetAll()` (after the `launchAtLogin = true; notifyOnHAError = true; ...` line, line 125). Also clear the key:

```swift
        pushEnabled = false; barkServerURL = "https://api.day.app"
        notifyWaitingInput = true; notifyNeedsAuth = true; notifyDone = true
        PushKeyStore.set(nil)
```

(e) Add the new keys to the `Keys` enum (after `case homeSSIDHint`, line 140):

```swift
        case pushEnabled        = "pushEnabled"
        case barkServerURL      = "barkServerURL"
        case notifyWaitingInput = "notifyWaitingInput"
        case notifyNeedsAuth    = "notifyNeedsAuth"
        case notifyDone         = "notifyDone"
```

- [ ] **Step 4: Wire `notifications` into `ConfigBuilder`**

In `Sources/vibelight-app/Settings/ConfigBuilder.swift`:

(a) In `build(from:)`, replace the `return Config(...)` (lines 21–32) with one that includes `notifications`:

```swift
        let notifications = NotificationConfig(
            enabled: settings.pushEnabled,
            serverURL: URL(string: settings.barkServerURL) ?? URL(string: "https://api.day.app")!,
            deviceKey: settings.barkDeviceKey ?? "",
            triggerStates: settings.pushTriggerStates
        )

        return Config(
            broker: BrokerConfig(port: UInt16(settings.brokerPort)),
            homeAssistant: HAConfig(url: url, token: token, lightEntity: settings.haLightEntity),
            behavior: BehaviorConfig(
                sessionTtlSeconds: 300,
                errorAutoClearSeconds: 5,
                doneBlinkSeconds: 2,
                waitingInputBlinkSeconds: 3,
                debounceMillis: 100
            ),
            colors: settings.colors,
            notifications: notifications
        )
```

(b) In `writeConfigJSON(_:)`, add a `notifications` block before `let data = ...` (after the `raw["colors"] = colorsOut` line, line 67):

```swift
        raw["notifications"] = [
            "enabled": settings.pushEnabled,
            "serverURL": settings.barkServerURL,
            "deviceKey": settings.barkDeviceKey ?? "",
            "triggerStates": settings.pushTriggerStates.map { $0.serializedName }.sorted(),
        ]
```

- [ ] **Step 5: Document the block in `config.example.json`**

In `Resources/config.example.json`, add a `notifications` block after the `colors` object (add a comma after the closing `}` of `colors`):

```json
  "notifications": {
    "enabled": false,
    "serverURL": "https://api.day.app",
    "deviceKey": "",
    "triggerStates": ["waiting_input", "needs_auth", "done"]
  }
```

- [ ] **Step 6: Build + run tests + manual config-write smoke**

Run: `swift build && swift test`
Expected: build succeeds; all tests PASS.

Manual smoke (verifies the CLI config the app writes still parses):
```bash
.build/debug/vibelight-broker --config Resources/config.example.json &
sleep 1
curl -s http://127.0.0.1:17345/health
kill %1
```
Expected: `{"ok":true}` (the broker accepted the config containing the `notifications` block).

- [ ] **Step 7: Commit**

```bash
git add Sources/vibelight-app/Settings/SettingsStore.swift Sources/vibelight-app/Settings/ConfigBuilder.swift Resources/config.example.json Tests/VibeBrokerNetTests/ConfigBuilderTests.swift
git commit -m "feat(app): push settings in SettingsStore + ConfigBuilder + config example"
```

---

## Task 8: `NotificationsPage` settings UI (app)

**Files:**
- Create: `Sources/vibelight-app/SettingsWindow/NotificationsPage.swift`
- Modify: `Sources/vibelight-app/SettingsWindow/SettingsDestination.swift`
- Modify: `Sources/vibelight-app/SettingsWindow/SettingsWindow.swift`

- [ ] **Step 1: Create `NotificationsPage`**

Create `Sources/vibelight-app/SettingsWindow/NotificationsPage.swift`. The device-key field uses the local-`@State` + `onAppear`/`onChange` pattern from `IntegrationsPage`. The test button calls `BarkNotifier.sendTest()` with a config built from the current fields.

```swift
import SwiftUI
import VibeBrokerCore
import VibeBrokerNet

struct NotificationsPage: View {
    @ObservedObject var viewModel: AppViewModel
    @SwiftUI.State private var deviceKey: String = ""
    @SwiftUI.State private var testStatus: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(title: "Push notifications (Bark)")
            SettingsBox {
                SettingsRow(
                    "Enable push",
                    description: "Send a phone push when a session needs you or finishes. Optional — off by default."
                ) {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.pushEnabled },
                        set: { viewModel.settings.pushEnabled = $0 }
                    )).labelsHidden()
                }
                Divider().padding(.horizontal, 12)
                SettingsRow(
                    "Bark server URL",
                    description: "The public server, or your self-hosted Bark URL."
                ) {
                    TextField("https://api.day.app", text: Binding(
                        get: { viewModel.settings.barkServerURL },
                        set: { viewModel.settings.barkServerURL = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                }
                Divider().padding(.horizontal, 12)
                SettingsRow(
                    "Device key",
                    description: "From the Bark iOS app. Stored on disk (~/.config/vibelight/bark_key)."
                ) {
                    SecureField("…", text: $deviceKey)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .onAppear { deviceKey = viewModel.settings.barkDeviceKey ?? "" }
                        .onChange(of: deviceKey) { newValue in viewModel.settings.barkDeviceKey = newValue }
                }
                Divider().padding(.horizontal, 12)
                SettingsRow(
                    "Send test notification",
                    description: testStatus.isEmpty
                        ? "Verify your server URL and device key."
                        : testStatus
                ) {
                    Button("Test") { Task { await sendTest() } }
                }
            }

            SettingsSectionHeader(title: "Notify me when")
            SettingsBox {
                SettingsRow("Agent is waiting on you", description: "WAITING_INPUT") {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.notifyWaitingInput },
                        set: { viewModel.settings.notifyWaitingInput = $0 }
                    )).labelsHidden()
                }
                Divider().padding(.horizontal, 12)
                SettingsRow("Permission requested", description: "NEEDS_AUTH") {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.notifyNeedsAuth },
                        set: { viewModel.settings.notifyNeedsAuth = $0 }
                    )).labelsHidden()
                }
                Divider().padding(.horizontal, 12)
                SettingsRow("Turn finished", description: "DONE") {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.notifyDone },
                        set: { viewModel.settings.notifyDone = $0 }
                    )).labelsHidden()
                }
            }

            Text("Pause silences push too. Push still fires when you're away from home. Get the Bark app from the App Store.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sendTest() async {
        let key = (viewModel.settings.barkDeviceKey ?? "").trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, let url = URL(string: viewModel.settings.barkServerURL) else {
            testStatus = "✗ Server URL or device key missing"; return
        }
        let cfg = NotificationConfig(enabled: true, serverURL: url, deviceKey: key,
                                     triggerStates: viewModel.settings.pushTriggerStates)
        let notifier = BarkNotifier(config: cfg)
        switch await notifier.sendTest() {
        case .success:
            testStatus = "✓ Sent — check your phone"
        case .failure(.server(let code)):
            testStatus = "✗ Server returned \(code)"
        case .failure(.invalidConfig):
            testStatus = "✗ Invalid server URL or key"
        case .failure(.transport):
            testStatus = "✗ Could not reach the Bark server"
        }
    }
}
```

- [ ] **Step 2: Register the destination**

In `Sources/vibelight-app/SettingsWindow/SettingsDestination.swift`:

(a) Add the case after `case integrations` (line 5):

```swift
    case notifications
```

(b) Add to `label` (after the `.integrations` line):

```swift
        case .notifications: return "Notifications"
```

(c) Add to `systemImage`:

```swift
        case .notifications: return "bell.badge"
```

(d) Add to `tint`:

```swift
        case .notifications: return .red
```

(e) Add to `group` — put it in the unlabeled top group with general/integrations. Change the first `group` case to include it:

```swift
        case .general, .integrations, .notifications, .lightEffects, .network: return nil
```

- [ ] **Step 3: Route to the page**

In `Sources/vibelight-app/SettingsWindow/SettingsWindow.swift`, add a case to `pageContent(for:)` (after the `.integrations` case, line 70):

```swift
        case .notifications: NotificationsPage(viewModel: viewModel)
```

- [ ] **Step 4: Build**

Run: `swift build`
Expected: build succeeds (the `switch` in `pageContent` is now exhaustive with the new case).

- [ ] **Step 5: Manual smoke test**

```bash
./scripts/bundle.sh && open build/VibeLight.app
```
Verify in Settings → **Notifications**:
1. The page renders with the toggle, server URL, device key field, test button, three "Notify me when" toggles, and the footnote.
2. Enabling push, entering your Bark server URL + device key, and clicking **Test** shows "✓ Sent — check your phone" and a push arrives on the phone.
3. Toggling push off / on persists across app relaunch.
4. With push enabled, triggering a real `Stop` (finish a Claude turn) produces one "✅ Claude 跑完了" push grouped under the project folder name.

- [ ] **Step 6: Commit**

```bash
git add Sources/vibelight-app/SettingsWindow/NotificationsPage.swift Sources/vibelight-app/SettingsWindow/SettingsDestination.swift Sources/vibelight-app/SettingsWindow/SettingsWindow.swift
git commit -m "feat(app): Notifications settings page"
```

---

## Task 9: Documentation

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Document the feature in `README.md`**

(a) In the "Other niceties" list (around line 49–56), add a bullet:

```markdown
- **Push notifications (optional)** — beyond the lamp, VibeLight can push to your phone via [Bark](https://github.com/Finb/Bark) when a session needs you (`WAITING_INPUT`/`NEEDS_AUTH`) or finishes (`DONE`). Per-session, grouped by project, off by default. Configure in Settings → Notifications. Pause silences push too; push still fires when you're away from home (it's APNs, not your LAN).
```

(b) In the Settings list (around line 102–109), add a row after **Integrations**:

```markdown
  - **Notifications** — enable Bark push, server URL + device key, a "send test" button, and per-state toggles (waiting / needs-auth / done).
```

(c) In "Open tasks → Stretch", add:

```markdown
- [ ] **Push: tap-to-jump** — set the Bark `url` so tapping a push deep-links back to the originating terminal (depends on terminal pane jump-back).
- [ ] **Push: other channels** — abstract `Notifier` to add ntfy / Pushover / native macOS notifications.
- [ ] **Push: global rate-limit** — optional cap so many simultaneous `DONE`s don't produce a burst of pushes.
```

- [ ] **Step 2: Verify the build is still green**

Run: `swift build && swift test`
Expected: build succeeds; all tests PASS.

- [ ] **Step 3: Commit**

```bash
git add README.md
git commit -m "docs(readme): document Bark push notifications"
```

---

## Self-Review

**1. Spec coverage** — every spec section maps to a task:
- §2.1 trigger states (WAITING_INPUT/NEEDS_AUTH/DONE) → Task 3 tests + Task 4 title/level/sound mapping.
- §2.2 per-session granularity + project label → Task 3 (`maybeNotify` uses `record.cwd`/`record.id`) + Task 4 `projectLabel`.
- §2.3 edge-trigger + dedup → Task 3 (`record.state != previous`) + tests `testDoesNotNotifyOnRepeatedSameState`, `testDoneWorkingDoneNotifiesTwice`.
- §2.4 Pause silences / away doesn't → Task 3 `!paused` guard + `testDoesNotNotifyWhenPaused`.
- §3.1 NotificationConfig + Config + backward-compat → Task 1.
- §3.2 Notifier/NotificationEvent/NoopNotifier/BarkNotifier/EventRouter/BrokerHost → Tasks 2–5.
- §3.3 PushKeyStore/SettingsStore/ConfigBuilder/NotificationsPage/SettingsDestination → Tasks 6–8.
- §4 data flow → Task 3 Steps 3–4.
- §5 Bark mapping → Task 4.
- §6 error handling (fire-and-forget, swallow, sendTest, Noop/enabled gate) → Task 3 `Task{}`, Task 4 `try?`, Task 5 factory.
- §7 settings UI → Task 8.
- §8 testing → Tasks 1–5 test steps.
- §9 docs + config example → Task 7 Step 5, Task 9.

**2. Placeholder scan** — no "TBD"/"add error handling"/"write tests for the above". Every code step has complete code; every command has expected output.

**3. Type consistency** — names checked across tasks: `NotificationConfig(enabled:serverURL:deviceKey:triggerStates:)`, `NotificationConfig.disabled`, `NotificationEvent(state:cwd:sessionId:message:)`, `Notifier.notify(_:)`, `NoopNotifier()`, `BarkNotifier(config:session:)`, `BarkNotifier.buildRequest(config:event:)`, `BarkNotifier.body(for:)`, `BarkNotifier.BarkError.{invalidConfig,transport,server}`, `EventRouter.init(store:driver:config:notifier:)`, `EventRouter.setNotifier(_:)`, `BrokerHost.makeNotifier(config:)`, `SettingsStore.{pushEnabled,barkServerURL,notifyWaitingInput,notifyNeedsAuth,notifyDone,barkDeviceKey,pushTriggerStates}`, `PushKeyStore.{get,set}`. All consistent.

Backward-compat double-checked: `Config.init` gains `notifications = .disabled` (default); `EventRouter.init` gains `notifier = NoopNotifier()` (default). No existing call site breaks.
