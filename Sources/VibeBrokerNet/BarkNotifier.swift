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
