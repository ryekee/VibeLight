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

    /// Used when a config file omits the `notifications` block. `enabled` is the
    /// authoritative gate (consumers must check it first); `triggerStates` carries
    /// the default set so the UI/`enabled` flip lands on sensible triggers without
    /// re-deriving them.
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
