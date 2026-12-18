import AppKit
import Darwin
import Foundation

private final class ProbeFailureCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func record(_ error: Error) { lock.withLock { messages.append(error.localizedDescription) } }
    var first: String? { lock.withLock { messages.first } }
}

/// The live monitor is allowed to see only this run's private tone generator.
private final class ProbeRelay: AudioRelayControlling, @unchecked Sendable {
    let source: AudioSource
    let audio: AudioRelayCoordinator
    private let hardware = AudioHardwareClient()
    init(source: AudioSource, audio: AudioRelayCoordinator) {
        self.source = source
        self.audio = audio
    }
    func scan() throws -> AutomaticRelayDiscovery {
        let matches = try hardware.discoverActiveSources(includingInternalTestSources: true).filter {
            $0.source.id == source.id && $0.source.bundlePath == source.bundlePath
        }
        return AutomaticRelayDiscovery(sources: matches, outputDevice: try hardware.defaultOutputDevice())
    }
    func start(source: AudioSource, onFailure: @escaping @Sendable (Error) -> Void) throws -> RelayDiscovery {
        guard source.id == self.source.id, source.bundlePath == self.source.bundlePath else { throw RelayError.sourceNotRunning }
        return try audio.start(source: source, onFailure: onFailure)
    }
    func stop() -> Error? { audio.stop() }
    func healthFailure() -> Error? { audio.healthFailure() }
    func metrics() -> RelayMetrics { audio.metrics() }
}

enum AudioPathCheck {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func execute(appURL: URL) -> String {
        let started = Date()
        let bundledHelperURL = appURL.appendingPathComponent("Contents/Helpers/Spatial Bridge Audio Probe.app")
        // A standalone copy also exercises the real outer-.app ownership
        // resolver. A helper nested inside our own bundle belongs to this app
        // and is deliberately excluded from ordinary source discovery.
        let temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .resolvingSymlinksInPath()
            .appendingPathComponent("SpatialBridge-" + UUID().uuidString, isDirectory: true)
        let helperURL = temporaryRoot.appendingPathComponent("AudioProbe.app", isDirectory: true)
        let executable = helperURL.appendingPathComponent("Contents/MacOS/SpatialBridgeAudioProbe")
        let outputURL = appURL.deletingLastPathComponent().appendingPathComponent("SpatialBridge-TestReport.json")
        let textURL = outputURL.deletingPathExtension().appendingPathExtension("txt")
        let source = AudioSource(id: "local.SpatialBridge.AudioProbe", name: "Audio Probe", bundlePath: helperURL.path)
        let hardware = AudioHardwareClient()
        let coordinator = AudioRelayCoordinator()
        var failures = ProbeFailureCollector()
        var process: Process?
        var helperStarted = Date.distantPast
        var cycleResults: [[String: Any]] = []
        var discoveryResults: [[String: Any]] = []
        var automaticCycles: [[String: Any]] = []
        var notes: [String] = []
        var passed = false
        var failureMessage: String?

        func stopHelper() {
            guard let current = process else { return }
            if current.isRunning {
                current.terminate()
                let deadline = Date().addingTimeInterval(0.7)
                while current.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
                if current.isRunning { _ = Darwin.kill(current.processIdentifier, SIGKILL) }
            }
            current.waitUntilExit()
            process = nil
        }

        func launchHelper() throws {
            stopHelper()
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw Failure(message: "В сборке отсутствует исполняемый тестовый генератор: \(executable.lastPathComponent).")
            }
            let newProcess = Process()
            newProcess.executableURL = executable
            // Output is intentionally discarded; this helper contains no user data.
            newProcess.standardOutput = FileHandle.nullDevice
            newProcess.standardError = FileHandle.nullDevice
            try newProcess.run()
            process = newProcess
            helperStarted = Date()
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                guard newProcess.isRunning else {
                    throw Failure(message: "Тестовый генератор завершился до появления аудиопотока (код \(newProcess.terminationStatus)).")
                }
                let processes = try hardware.sourceProcesses(for: source)
                if processes.contains(where: { $0.pid == newProcess.processIdentifier && $0.isRunningOutput }) {
                    let discovered = try hardware.discoverActiveSources(includingInternalTestSources: true)
                    if let owned = discovered.first(where: {
                        $0.processes.contains(where: { $0.pid == newProcess.processIdentifier })
                    }) {
                        let ordinary = try hardware.discoverActiveSources()
                        let hiddenByDefault = !ordinary.contains(where: {
                            $0.processes.contains(where: { $0.pid == newProcess.processIdentifier })
                        })
                        let correctGrouping = owned.source.id == source.id &&
                            owned.source.bundlePath == source.bundlePath
                        let selectedCorrectly: Bool
                        if case .selected(let selected) = AutomaticSourceSelector.select(activeSources: [owned]) {
                            selectedCorrectly = selected.source == owned.source && selected.processes == owned.processes
                        } else {
                            selectedCorrectly = false
                        }
                        let assertions = ["ownPIDDiscovered": true,
                                          "correctStandaloneApplicationGrouping": correctGrouping,
                                          "internalFixtureHiddenByDefault": hiddenByDefault,
                                          "automaticSelectorChoseOwnedCandidate": selectedCorrectly]
                        discoveryResults.append([
                            "pid": newProcess.processIdentifier,
                            "detectedBundleIdentifier": owned.source.id,
                            "detectedBundlePath": owned.source.bundlePath ?? "",
                            "assertions": assertions,
                            "passed": assertions.values.allSatisfy { $0 }
                        ])
                        guard assertions.values.allSatisfy({ $0 }) else {
                            throw Failure(message: "Не пройдена проверка автоматического обнаружения, группировки или выбора тестового источника.")
                        }
                        return
                    }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            throw Failure(message: "За 3 секунды не обнаружен активный тестовый источник в автоматическом списке аудиопотоков.")
        }

        do {
            try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: bundledHelperURL, to: helperURL)
            try launchHelper()
            for cycle in 1...2 {
                // The fixture is strictly time-bounded. A first privacy dialog
                // can consume its lifetime before the capture call returns.
                if process?.isRunning != true || Date().timeIntervalSince(helperStarted) > 7 {
                    notes.append("Ограниченный генератор перезапущен перед циклом \(cycle).")
                    try launchHelper()
                }
                var didRestartForPermission = false
                while true {
                    do {
                        let attemptFailures = ProbeFailureCollector()
                        _ = try coordinator.start(source: source) { error in attemptFailures.record(error) }
                        failures = attemptFailures
                        if process?.isRunning != true {
                            throw Failure(message: "Срок работы генератора истёк во время запуска перехвата.")
                        }
                        break
                    } catch {
                        let cleanup = coordinator.stop()
                        if let cleanup { throw cleanup }
                        if !didRestartForPermission && process?.isRunning != true {
                            didRestartForPermission = true
                            notes.append("Генератор завершился во время первого запуска; повторяю цикл \(cycle) после запроса доступа.")
                            try launchHelper()
                            continue
                        }
                        throw error
                    }
                }

                let cycleStarted = Date()
                var samples: [[String: Any]] = []
                var maxPeak = 0.0
                var maxCallbacks = 0.0
                var maxFrames = 0.0
                var maxEnqueued = 0.0
                var maxDropped = 0.0
                var maxMismatches = 0.0
                var observedOverflowMetric = false
                var observedFormatMetric = false
                var firstPlaybackTime: Double?
                var greatestPlaybackTime: Double?
                var observedRendering = false
                while Date().timeIntervalSince(cycleStarted) < 4 {
                    if let failure = failures.first { throw Failure(message: failure) }
                    guard process?.isRunning == true else {
                        throw Failure(message: "Тестовый генератор завершился до конца цикла \(cycle).")
                    }
                    let snapshot = coordinator.diagnosticReport()
                    samples.append(jsonSafe(snapshot) as? [String: Any] ?? [:])
                    maxPeak = max(maxPeak, number(snapshot["peakLevel"]) ?? 0)
                    maxCallbacks = max(maxCallbacks, number(snapshot["callbacks"]) ?? 0)
                    maxFrames = max(maxFrames, number(snapshot["capturedFrames"]) ?? 0)
                    maxEnqueued = max(maxEnqueued, number(snapshot["enqueuedFrames"]) ?? 0)
                    maxDropped = max(maxDropped, number(snapshot["droppedFrames"]) ?? 0)
                    maxMismatches = max(maxMismatches, number(snapshot["formatMismatches"]) ?? 0)
                    observedOverflowMetric = observedOverflowMetric || number(snapshot["droppedFrames"]) != nil
                    observedFormatMetric = observedFormatMetric || number(snapshot["formatMismatches"]) != nil
                    let status = snapshot["rendererStatus"] as? String
                    if status == "rendering" || number(snapshot["rendererStatus"]) == 1 { observedRendering = true }
                    if let rate = number(snapshot["playbackRate"]), abs(rate - 1) < 0.001,
                       let time = number(snapshot["playbackTime"]), time >= 0 {
                        if firstPlaybackTime == nil { firstPlaybackTime = time }
                        greatestPlaybackTime = max(greatestPlaybackTime ?? time, time)
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
                if let failure = failures.first { throw Failure(message: failure) }
                let stopError = coordinator.stop()
                let afterStop = coordinator.diagnosticReport()
                let repeatedStopError = coordinator.stop()
                let cleanupPassed = stopError == nil && repeatedStopError == nil &&
                    (afterStop["active"] as? Bool) == false &&
                    number(afterStop["tapID"]) == 0 && number(afterStop["aggregateID"]) == 0
                let advance = (greatestPlaybackTime ?? 0) - (firstPlaybackTime ?? 0)
                let assertions: [String: Bool] = [
                    "callbacksReceived": maxCallbacks > 0,
                    "framesCaptured": maxFrames > 0,
                    "nonzeroSignal": maxPeak > 0.0000001,
                    "rendererRendering": observedRendering,
                    "framesEnqueued": maxEnqueued > 0,
                    "playbackClockAdvanced": advance > 0.05,
                    "noRingOverflow": observedOverflowMetric && maxDropped == 0,
                    "noFormatMismatch": observedFormatMetric && maxMismatches == 0,
                    "cleanupAndRepeatedStop": cleanupPassed
                ]
                let cyclePassed = assertions.values.allSatisfy { $0 }
                cycleResults.append([
                    "cycle": cycle, "passed": cyclePassed, "assertions": assertions,
                    "maxPeak": maxPeak, "maxCallbacks": maxCallbacks,
                    "maxCapturedFrames": maxFrames, "maxEnqueuedFrames": maxEnqueued,
                    "playbackAdvanceSeconds": advance,
                    "afterStop": jsonSafe(afterStop), "samples": samples
                ])
                if let stopError { throw stopError }
                if let repeatedStopError { throw repeatedStopError }
                if !cyclePassed {
                    let names = assertions.filter { !$0.value }.map(\.key).sorted().joined(separator: ", ")
                    throw Failure(message: "Цикл \(cycle) не прошёл проверки: \(names).")
                }
            }
            stopHelper()
            let scoped = ProbeRelay(source: source, audio: coordinator)
            let monitor = DispatchQueue.main.sync { MainActor.assumeIsolated {
                let model = RelayViewModel(coordinator: scoped)
                model.beginMonitoring()
                return model
            }}
            defer {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { monitor.prepareForTermination { done.signal() } }
                done.wait()
            }
            for cycle in 1...2 {
                try launchHelper()
                let active = try waitForSnapshot(coordinator, reason: "Автозапуск не подхватил тестовый источник.") {
                    ($0["active"] as? Bool) == true && (number($0["enqueuedFrames"]) ?? 0) > 0 &&
                        (number($0["peakLevel"]) ?? 0) > 0 && ($0["rendererStatus"] as? String) == "rendering"
                }
                stopHelper()
                let idle = try waitForSnapshot(coordinator, reason: "После завершения источника маршрут остался занят.") {
                    ($0["active"] as? Bool) == false && number($0["tapID"]) == 0 && number($0["aggregateID"]) == 0
                }
                automaticCycles.append(["cycle": cycle, "capturedFrames": active["capturedFrames"] ?? 0,
                                        "enqueuedFrames": active["enqueuedFrames"] ?? 0, "peakLevel": active["peakLevel"] ?? 0,
                                        "rendererStatus": active["rendererStatus"] ?? "", "afterSourceExit": jsonSafe(idle)])
            }
            passed = cycleResults.count == 2 && automaticCycles.count == 2
        } catch {
            failureMessage = error.localizedDescription
        }

        // Always release the exact owned test route and terminate the bounded
        // stimulus, including startup, permission and assertion failure paths.
        if let error = coordinator.stop() {
            passed = false
            failureMessage = [failureMessage, error.localizedDescription].compactMap { $0 }.joined(separator: "; ")
        }
        stopHelper()
        do {
            if FileManager.default.fileExists(atPath: temporaryRoot.path) {
                try FileManager.default.removeItem(at: temporaryRoot)
            }
        } catch {
            passed = false
            let detail = "Не удалось удалить временный генератор: \(error.localizedDescription)"
            failureMessage = [failureMessage, detail].compactMap { $0 }.joined(separator: "; ")
        }
        let finalSnapshot = coordinator.diagnosticReport()
        let presentation = DispatchQueue.main.sync { MainActor.assumeIsolated {
            ["menuBarOnly": NSApplication.shared.activationPolicy() == .accessory,
             "visibleContentWindows": NSApplication.shared.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.count] as [String: Any]
        }}
        var result: [String: Any] = [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "presentationAtCompletion": presentation, "automaticLifecycle": automaticCycles, "test": "SpatialBridge-owned-audio-path", "startedAt": ISO8601DateFormatter().string(from: started),
            "durationSeconds": Date().timeIntervalSince(started), "passed": passed,
            "stimulus": ["bundleIdentifier": source.id, "gain": 0.01, "maximumSingleRunSeconds": 12],
            "cycles": cycleResults, "automaticDiscovery": discoveryResults,
            "temporaryFixtureRemoved": !FileManager.default.fileExists(atPath: temporaryRoot.path),
            "notes": notes, "finalState": jsonSafe(finalSnapshot),
            "scope": "Owned synthetic PCM capture and playback; no user music was captured.",
            "spatialEffectVerified": false,
            "limitation": "This test cannot measure the perceived spatial effect or physical head tracking."
        ]
        if let failureMessage { result["error"] = failureMessage }
        let summary = passed
            ? "Аудиотракт проверен: автоматическое обнаружение и выбор источника, 2 цикла захвата и воспроизведения, 2 автоматических подключения и освобождения после исчезновения источника, ненулевой сигнал, движение часов рендерера и полное освобождение маршрута. Ошибок не обнаружено."
            : "Проверка аудиотракта не пройдена: \(failureMessage ?? "нет достаточных подтверждений")."
        var text = summary + "\n\nФизический эффект пространственного звучания и движение головы этим тестом не измеряются."
        if !notes.isEmpty { text += "\n\n" + notes.joined(separator: "\n") }
        do {
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: outputURL, options: .atomic)
            text += "\n\nОтчёт: \(outputURL.path)"
            try Data(text.utf8).write(to: textURL, options: .atomic)
        } catch {
            text += "\n\nНе удалось сохранить отчёт: \(error.localizedDescription)"
        }
        return text
    }

    private static func waitForSnapshot(_ audio: AudioRelayCoordinator, reason: String,
                                        until condition: ([String: Any]) -> Bool) throws -> [String: Any] {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        repeat {
            let snapshot = audio.diagnosticReport()
            if condition(snapshot) { return snapshot }
            Thread.sleep(forTimeInterval: 0.05)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw Failure(message: reason)
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        let result = number.doubleValue
        return result.isFinite ? result : nil
    }

    private static func jsonSafe(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] { return dictionary.mapValues { jsonSafe($0) } }
        if let array = value as? [Any] { return array.map { jsonSafe($0) } }
        if let number = value as? NSNumber { return number.doubleValue.isFinite ? number : NSNull() }
        if value is String || value is NSNull { return value }
        return String(describing: value)
    }
}
