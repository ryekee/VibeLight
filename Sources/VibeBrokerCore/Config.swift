import Foundation

public enum Effect: String, Codable, Sendable {
    case solid
    case breathe
    case blink
    case blinkThenSolid = "blink_then_solid"
}

public struct ColorConfig: Codable, Sendable, Equatable {
    public let rgb: [Int]            // [r, g, b], 0-255
    public let brightness: Int       // 0-255
    public let effect: Effect

    public init(rgb: [Int], brightness: Int, effect: Effect) {
        self.rgb = rgb
        self.brightness = brightness
        self.effect = effect
    }
}

public struct BrokerConfig: Codable, Sendable {
    public let port: UInt16

    public init(port: UInt16) {
        self.port = port
    }
}

public struct HAConfig: Codable, Sendable {
    public let url: URL
    public let token: String
    public let lightEntity: String

    public init(url: URL, token: String, lightEntity: String) {
        self.url = url
        self.token = token
        self.lightEntity = lightEntity
    }
}

public struct BehaviorConfig: Codable, Sendable {
    public let sessionTtlSeconds: TimeInterval
    public let errorAutoClearSeconds: TimeInterval
    public let doneBlinkSeconds: TimeInterval
    public let waitingInputBlinkSeconds: TimeInterval
    public let debounceMillis: Int

    public init(
        sessionTtlSeconds: TimeInterval,
        errorAutoClearSeconds: TimeInterval,
        doneBlinkSeconds: TimeInterval,
        waitingInputBlinkSeconds: TimeInterval,
        debounceMillis: Int
    ) {
        self.sessionTtlSeconds = sessionTtlSeconds
        self.errorAutoClearSeconds = errorAutoClearSeconds
        self.doneBlinkSeconds = doneBlinkSeconds
        self.waitingInputBlinkSeconds = waitingInputBlinkSeconds
        self.debounceMillis = debounceMillis
    }
}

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

    private struct Raw: Codable {
        let broker: BrokerConfig
        let homeAssistant: HAConfig
        let behavior: BehaviorConfig
        let colors: [String: ColorConfig]
        let notifications: NotificationConfig?
    }

    public static func parse(_ data: Data) throws -> Config {
        let raw = try JSONDecoder().decode(Raw.self, from: data)

        var byState: [State: ColorConfig] = [:]
        for state in State.allCases {
            guard let color = raw.colors[state.serializedName] else {
                throw ParseError.missingColor(state.serializedName)
            }
            byState[state] = color
        }

        return Config(
            broker: raw.broker,
            homeAssistant: raw.homeAssistant,
            behavior: raw.behavior,
            colors: byState,
            notifications: raw.notifications ?? .disabled
        )
    }

    public enum ParseError: Error, Equatable {
        case missingColor(String)
    }

    public static func loadFromDisk(_ url: URL) throws -> Config {
        try parse(try Data(contentsOf: url))
    }
}
