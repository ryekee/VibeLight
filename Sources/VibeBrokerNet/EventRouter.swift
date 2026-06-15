import Foundation
import VibeBrokerCore

public actor EventRouter {
    private let store: SessionStore
    private var driver: any LightDriver
    private var config: Config
    private var notifier: any Notifier

    private var errorClearTasks: [String: Task<Void, Never>] = [:]
    private var debounceTask: Task<Void, Never>?
    private var paused: Bool = false

    public typealias EffectiveStateObserver = @Sendable (State) async -> Void

    private var observer: EffectiveStateObserver?

    public func setObserver(_ observer: @escaping EffectiveStateObserver) {
        self.observer = observer
    }

    public func setPaused(_ paused: Bool) async {
        let wasResumed = self.paused && !paused
        self.paused = paused
        if wasResumed {
            await actuallyRender()
        }
    }

    public func isPaused() -> Bool { paused }

    public func setDriver(_ newDriver: any LightDriver) {
        driver = newDriver
    }

    public func setNotifier(_ newNotifier: any Notifier) {
        notifier = newNotifier
    }

    public func setConfig(_ newConfig: Config) {
        config = newConfig
    }

    public init(store: SessionStore, driver: any LightDriver, config: Config,
                notifier: any Notifier = NoopNotifier()) {
        self.store = store
        self.driver = driver
        self.config = config
        self.notifier = notifier
    }

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        switch (request.method, request.path) {
        case ("POST", "/event"):
            return await handleEvent(request)
        case ("GET", "/state"):
            return await handleState()
        case ("POST", "/test"):
            return await handleTest(request)
        case ("POST", "/reload"):
            return HTTPResponse(status: 204, body: Data())
        case ("GET", "/health"):
            return HTTPResponse(status: 200, body: Data("{\"ok\":true}".utf8))
        default:
            return HTTPResponse(status: 404, body: Data())
        }
    }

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

    private func scheduleErrorClear(sessionId: String) {
        let secs = max(0.0, config.behavior.errorAutoClearSeconds)
        let nanos = UInt64(secs * 1_000_000_000)
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            await self.clearErrorIfStillError(sessionId: sessionId)
        }
        errorClearTasks[sessionId] = task
    }

    private func clearErrorIfStillError(sessionId: String) async {
        let snapshot = await store.snapshot()
        guard snapshot[sessionId]?.state == .error else { return }
        await store.setState(.idle, for: sessionId)
        errorClearTasks.removeValue(forKey: sessionId)
        await renderEffective()
    }

    private func renderEffective() async {
        debounceTask?.cancel()
        let ms = max(0, config.behavior.debounceMillis)
        if ms == 0 {
            await actuallyRender()
        } else {
            debounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.actuallyRender()
            }
        }
    }

    private func actuallyRender() async {
        let snapshot = await store.snapshot()
        let effective = Arbiter.compute(snapshot)
        if !paused {
            await driver.render(effective)
        }
        if let observer { await observer(effective) }
    }

    private func handleState() async -> HTTPResponse {
        let snapshot = await store.snapshot()
        let effective = Arbiter.compute(snapshot)
        let body: [String: Any] = [
            "effective": effective.serializedName,
            "sessions": snapshot.mapValues { rec -> [String: Any] in
                ["state": rec.state.serializedName,
                 "since": rec.since.timeIntervalSince1970,
                 "cwd": rec.cwd as Any]
            },
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        return HTTPResponse(status: 200, body: data)
    }

    private func handleTest(_ request: HTTPRequest) async -> HTTPResponse {
        guard let stateName = request.query["state"],
              let state = State.allCases.first(where: { $0.serializedName == stateName }) else {
            return HTTPResponse(status: 400, body: Data("invalid state".utf8))
        }
        await driver.render(state)
        return HTTPResponse(status: 204, body: Data())
    }
}
