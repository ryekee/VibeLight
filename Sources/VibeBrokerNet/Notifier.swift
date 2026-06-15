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
