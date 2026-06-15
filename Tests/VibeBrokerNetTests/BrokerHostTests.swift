import XCTest
@testable import VibeBrokerNet
@testable import VibeBrokerCore

final class BrokerHostTests: XCTestCase {
    private func makeConfig(port: UInt16 = 0) -> Config {
        let base = BrokerEmulatedDriverSolidTests().makeConfigForBreathe()
        return Config(
            broker: BrokerConfig(port: port),
            homeAssistant: base.homeAssistant,
            behavior: base.behavior,
            colors: base.colors
        )
    }

    func testHostStartsAndExposesBoundPort() async throws {
        let host = BrokerHost(config: makeConfig())
        try await host.start()
        defer { Task { await host.stop() } }

        let port = await host.boundPort()
        XCTAssertGreaterThan(port, 0)
    }

    func testHostHealthEndpointWorks() async throws {
        let host = BrokerHost(config: makeConfig())
        try await host.start()
        defer { Task { await host.stop() } }

        let port = await host.boundPort()
        let (_, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/health")!)
        XCTAssertEqual((response as! HTTPURLResponse).statusCode, 200)
    }

    func testHostObserverFiresOnHookEvent() async throws {
        let host = BrokerHost(config: makeConfig())
        let received = ObserverRecorder()
        await host.setObserver { s in await received.append(s) }
        try await host.start()
        defer { Task { await host.stop() } }

        let port = await host.boundPort()
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/event?hook=UserPromptSubmit")!)
        req.httpMethod = "POST"
        req.httpBody = Data(#"{"session_id":"abc"}"#.utf8)
        _ = try await URLSession.shared.data(for: req)
        try? await Task.sleep(nanoseconds: 200_000_000)

        let observed = await received.snapshot()
        XCTAssertEqual(observed, [.working])
    }

    func testHostPauseTogglesDriver() async throws {
        let host = BrokerHost(config: makeConfig())
        try await host.start()
        defer { Task { await host.stop() } }

        await host.setPaused(true)
        let pausedTrue = await host.isPaused()
        XCTAssertTrue(pausedTrue)
        await host.setPaused(false)
        let pausedFalse = await host.isPaused()
        XCTAssertFalse(pausedFalse)
    }
}

final class BrokerHostDriverModeTests: XCTestCase {
    private func makeConfig(port: UInt16 = 0) -> Config {
        let base = BrokerEmulatedDriverSolidTests().makeConfigForBreathe()
        return Config(
            broker: BrokerConfig(port: port),
            homeAssistant: base.homeAssistant,
            behavior: base.behavior, colors: base.colors
        )
    }

    func testCanSwitchToScenePackMode() async throws {
        let host = BrokerHost(config: makeConfig())
        try await host.start()
        defer { Task { await host.stop() } }

        await host.setDriverMode(.scenePack)
        let mode1 = await host.driverMode()
        XCTAssertEqual(mode1, .scenePack)

        await host.setDriverMode(.brokerEmulated)
        let mode2 = await host.driverMode()
        XCTAssertEqual(mode2, .brokerEmulated)
    }

    func testReloadReplacesConfig() async throws {
        let host = BrokerHost(config: makeConfig(port: 0))
        try await host.start()
        defer { Task { await host.stop() } }

        let newCfg = makeConfig(port: 0)
        await host.reload(config: newCfg)
        let snapshot = await host.sessionSnapshot()
        XCTAssertTrue(snapshot.isEmpty)
    }
}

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
