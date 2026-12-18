import AppKit
import Combine
import Foundation

protocol AudioRelayControlling: AnyObject, Sendable {
    func scan() throws -> AutomaticRelayDiscovery
    func start(source: AudioSource, onFailure: @escaping @Sendable (Error) -> Void) throws -> RelayDiscovery
    @discardableResult func stop() -> Error?
    func metrics() -> RelayMetrics
    func healthFailure() -> Error?
}

extension AudioRelayCoordinator: AudioRelayControlling {}

@MainActor
final class RelayViewModel: ObservableObject {
    enum Phase: Equatable { case waiting, starting, playing, stopping, quitting }
    struct Message: Equatable {
        enum Kind { case info, warning, error }
        let kind: Kind
        let text: String
    }
    private struct Route: Equatable {
        let source: AudioSource
        let output: OutputDeviceInfo
    }

    @Published private(set) var phase = Phase.waiting
    @Published private(set) var selectedSource: AudioSource?
    @Published private(set) var output: OutputDeviceInfo?
    @Published private(set) var message: Message?
    @Published private(set) var meterLevel: CGFloat = 0

    private let coordinator: any AudioRelayControlling
    private let queue = DispatchQueue(label: "local.SpatialBridge.route", qos: .userInitiated)
    private let uptime: () -> TimeInterval
    private var monitorTimer: DispatchSourceTimer?
    private var scanID: UUID?
    private var sessionID: UUID?
    private var activeRoute: Route?
    private var retryRoute: Route?
    private var retryDelay: TimeInterval = 0
    private var retryAfter: TimeInterval = 0
    private var startedAt: TimeInterval = 0
    private var sleeping = false
    private var terminationCompletions: [() -> Void] = []
    private(set) var isReadyToTerminate = false

    init(coordinator: any AudioRelayControlling = AudioRelayCoordinator(),
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.coordinator = coordinator
        self.uptime = uptime
    }

    deinit {
        monitorTimer?.cancel()
        let coordinator = coordinator
        queue.async { _ = coordinator.stop() }
    }

    var isRefreshing: Bool { scanID != nil }
    var isRelaying: Bool { phase == .playing }
    var isBusy: Bool { phase == .starting || phase == .stopping || phase == .quitting }
    var sourceDetail: String { selectedSource?.name ?? "Ожидаю звук от приложения" }
    var outputDetail: String { output?.name ?? "Ожидаю аудиовыход" }
    var outputSymbolName: String { output?.isLikelySpatialAudioHeadphones == true ? "headphones" : "speaker.wave.2" }
    var statusText: String {
        switch phase {
        case .starting: return "Подключаю источник…"
        case .playing: return "Перенаправление работает"
        case .stopping: return "Освобождаю аудиовыход…"
        case .quitting: return "Завершаю работу…"
        case .waiting:
            if message?.kind == .error { return "Ожидаю восстановления" }
            return "Автоматический режим включён"
        }
    }
    var menuBarStatusText: String { "Spatial Bridge · " + statusText }
    var menuBarSymbolName: String {
        if isRelaying { return "waveform.circle.fill" }
        if message?.kind == .error { return "exclamationmark.circle" }
        return "waveform.circle"
    }
    private var canMonitor: Bool {
        monitorTimer != nil && !sleeping && !isBusy && !isReadyToTerminate
    }

    func beginMonitoring() {
        guard monitorTimer == nil, phase != .quitting else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(800), repeating: .milliseconds(800), leeway: .milliseconds(80))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        monitorTimer = timer
        timer.resume()
        refresh()
    }

    func refresh() {
        guard canMonitor, scanID == nil else { return }
        let id = UUID()
        scanID = id
        let playing = isRelaying
        let selectedSession = sessionID
        let coordinator = coordinator
        queue.async { [weak self] in
            let health = playing ? coordinator.healthFailure() : nil
            let result = Result { try coordinator.scan() }
            let metrics = playing ? coordinator.metrics() : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanID == id else { return }
                self.scanID = nil
                guard self.canMonitor, self.sessionID == selectedSession else { return }
                switch result {
                case .success(let found):
                    self.reconcile(found, health: health)
                case .failure(let error):
                    self.message = Message(kind: .error, text: error.localizedDescription)
                    if self.isRelaying, health != nil { self.stopRoute() }
                }
                if let metrics, self.isRelaying {
                    let peak = metrics.peakLevel.isFinite ? max(0, min(1, metrics.peakLevel)) : 0
                    self.meterLevel = CGFloat(pow(peak, 0.45))
                }
            }
        }
    }

    private func reconcile(_ found: AutomaticRelayDiscovery, health: Error?) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleURL?.resolvingSymlinksInPath().path
        let choice = AutomaticSourceSelector.select(activeSources: found.sources, currentSource: selectedSource,
                                                    frontmostBundlePath: front)
        let source: AudioSource?
        switch choice {
        case .selected(let candidate): source = candidate.source
        case .idle: source = nil
        }
        if selectedSource != source { selectedSource = source }
        if output != found.outputDevice { output = found.outputDevice }
        guard let source, let output = found.outputDevice else {
            resetRetry()
            if message != nil { message = nil }
            if isRelaying { stopRoute() }
            return
        }
        let route = Route(source: source, output: output)
        if isRelaying {
            guard let activeRoute else { return }
            if activeRoute.source != source || activeRoute.output.id != output.id || activeRoute.output.uid != output.uid {
                resetRetry()
                stopRoute()
            } else if let health {
                if case RelayError.sourceProcessChanged = health { resetRetry() }
                else { recordFailure(health, for: activeRoute) }
                stopRoute()
            } else if uptime() - startedAt >= 10 {
                resetRetry()
            }
            return
        }
        if retryRoute != route { resetRetry() }
        guard uptime() >= retryAfter else { return }
        startRoute(route)
    }

    private func startRoute(_ route: Route) {
        let id = UUID()
        sessionID = id
        phase = .starting
        message = nil
        let coordinator = coordinator
        queue.async { [weak self] in
            let result: Result<RelayDiscovery, Error>
            do {
                let resultRoute = try coordinator.start(source: route.source) { [weak self] error in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.sessionID == id else { return }
                        // The coordinator releases a failed renderer before this callback.
                        self.finishFailure(error, route: route)
                    }
                }
                result = .success(resultRoute)
            } catch {
                result = .failure(coordinator.stop() ?? error)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionID == id else { return }
                switch result {
                case .success(let actual):
                    self.activeRoute = Route(source: route.source, output: actual.outputDevice ?? route.output)
                    self.output = self.activeRoute?.output
                    self.startedAt = self.uptime()
                    self.phase = .playing
                case .failure(let error):
                    self.finishFailure(error, route: route)
                }
            }
        }
    }

    private func finishFailure(_ error: Error, route: Route) {
        sessionID = nil
        scanID = nil
        activeRoute = nil
        meterLevel = 0
        recordFailure(error, for: route)
        phase = .waiting
    }

    private func recordFailure(_ error: Error, for route: Route) {
        retryDelay = retryRoute == route ? min(max(1, retryDelay * 2), 30) : 1
        retryRoute = route
        retryAfter = uptime() + retryDelay
        let detail = error.localizedDescription
        let denied = ["permission", "denied", "not permitted", "'perm'", "560492391"].contains {
            detail.localizedCaseInsensitiveContains($0)
        }
        let hint = denied
            ? " Разрешите доступ к записи системного аудио в настройках конфиденциальности macOS."
            : ""
        message = Message(kind: .error, text: detail + hint + " Следующая попытка — автоматически.")
    }

    private func resetRetry() {
        retryRoute = nil
        retryDelay = 0
        retryAfter = 0
    }

    private func stopRoute() {
        scanID = nil
        sessionID = nil
        activeRoute = nil
        phase = .stopping
        meterLevel = 0
        let coordinator = coordinator
        queue.async { [weak self] in
            let error = coordinator.stop()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.phase == .stopping else { return }
                self.phase = .waiting
                if let error { self.message = Message(kind: .error, text: error.localizedDescription) }
                self.refresh()
            }
        }
    }

    func stopForSleep() {
        sleeping = true
        scanID = nil
        if phase == .starting || isRelaying { stopRoute() }
    }
    func resumeAfterWake() {
        sleeping = false
        resetRetry()
        refresh()
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        if isReadyToTerminate { completion(); return }
        terminationCompletions.append(completion)
        guard phase != .quitting else { return }
        phase = .quitting
        monitorTimer?.cancel()
        monitorTimer = nil
        sessionID = nil
        scanID = nil
        activeRoute = nil
        let coordinator = coordinator
        queue.async { [weak self] in
            _ = coordinator.stop()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isReadyToTerminate = true
                let callbacks = self.terminationCompletions
                self.terminationCompletions.removeAll()
                callbacks.forEach { $0() }
            }
        }
    }
}
