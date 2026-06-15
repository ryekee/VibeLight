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
