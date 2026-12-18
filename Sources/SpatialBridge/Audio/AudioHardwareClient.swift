import CaptureBridge
import AppKit
import CoreAudio
import Foundation

struct AudioProcessInfo: Equatable, Identifiable, Sendable {
    let id: AudioObjectID
    let pid: pid_t
    let bundleIdentifier: String
    let applicationName: String
    let isRunningOutput: Bool
}

struct OutputDeviceInfo: Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let sampleRate: Double

    var isLikelySpatialAudioHeadphones: Bool {
        let normalized = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return normalized.contains("airpods") ||
            normalized.contains("beats fit pro") ||
            normalized.contains("beats studio pro")
    }
}

final class AudioHardwareClient {
    private let systemObject = AudioObjectID(kAudioObjectSystemObject)

    /// Discover actual output clients, rather than presenting a list of installed
    /// applications. Helpers are grouped using their executable's outer bundle.
    func discoverActiveSources(includingInternalTestSources: Bool = false) throws -> [DetectedAudioSource] {
        var grouped: [String: (source: AudioSource, processes: [AudioProcessInfo])] = [:]
        var resolvedSources: [String: AudioSource] = [:]
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownBundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let applications = NSWorkspace.shared.runningApplications

        for objectID in try processObjectIDs() where objectID != kAudioObjectUnknown {
            guard (try? readBool(objectID, selector: kAudioProcessPropertyIsRunningOutput)) == true,
                  let pid = try? readPID(objectID), pid > 0, pid != getpid() else { continue }
            let application = NSRunningApplication(processIdentifier: pid)
            let processBundleID = (try? readString(objectID, selector: kAudioProcessPropertyBundleID))
                ?? application?.bundleIdentifier ?? ""
            let executablePath = SRProcessExecutablePath(pid) ?? application?.executableURL?.path
            let bundleURL = executablePath.flatMap(AudioSourceResolver.outerApplicationBundleURL)
                ?? application?.bundleURL.flatMap { url in
                    AudioSourceResolver.outerApplicationBundleURL(forExecutablePath: url.path)
                }
            let source: AudioSource
            let groupKey: String
            if let bundleURL {
                let path = bundleURL.resolvingSymlinksInPath().path
                groupKey = path
                if let cached = resolvedSources[path] {
                    source = cached
                } else {
                    guard let bundle = Bundle(url: bundleURL),
                          bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else {
                        continue
                    }
                    let rootID = bundle.bundleIdentifier ?? "application:" + path
                    let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                        ?? bundleURL.deletingPathExtension().lastPathComponent
                    source = AudioSource(id: rootID, name: name, bundlePath: path)
                    resolvedSources[path] = source
                }
            } else {
                // Path lookup can fail while a process is starting. Only use a
                // unique known owning app; never infer ownership from its name.
                let owners = applications.compactMap { app -> AudioSource? in
                    guard app.processIdentifier != getpid(), let id = app.bundleIdentifier,
                          let url = app.bundleURL,
                          processBundleID == id || processBundleID.hasPrefix(id + ".") else { return nil }
                    let path = url.resolvingSymlinksInPath().path
                    guard AudioSourceResolver.outerApplicationBundleURL(forExecutablePath: path)?.path == path else {
                        return nil
                    }
                    return AudioSource(id: id, name: app.localizedName ?? id, bundlePath: path)
                }
                let uniqueOwners = Dictionary(grouping: owners, by: { $0.bundlePath ?? $0.id })
                guard uniqueOwners.count == 1, let owner = uniqueOwners.values.first?.first else { continue }
                source = owner
                groupKey = owner.bundlePath ?? owner.id
            }
            guard source.bundlePath != ownBundlePath, source.id != ownBundleID,
                  includingInternalTestSources || !AudioSourceResolver.isInternalTestApplication(bundleIdentifier: source.id)
            else { continue }
            let process = AudioProcessInfo(
                id: objectID, pid: pid, bundleIdentifier: processBundleID,
                applicationName: source.name, isRunningOutput: true
            )
            if grouped[groupKey] == nil { grouped[groupKey] = (source, []) }
            grouped[groupKey]?.processes.append(process)
        }
        return grouped.values.map {
            DetectedAudioSource(source: $0.source, processes: $0.processes.sorted { $0.pid < $1.pid })
        }.sorted {
            if $0.source.id != $1.source.id { return $0.source.id < $1.source.id }
            return ($0.source.bundlePath ?? "") < ($1.source.bundlePath ?? "")
        }
    }

    func sourceProcesses(for source: AudioSource) throws -> [AudioProcessInfo] {
        let objectIDs = try processObjectIDs()
        return objectIDs.compactMap { objectID in
            guard objectID != kAudioObjectUnknown else { return nil }

            let coreAudioBundleID = (try? readString(objectID, selector: kAudioProcessPropertyBundleID)) ?? ""
            let pid = (try? readPID(objectID)) ?? 0
            guard pid > 0, pid != getpid() else { return nil }
            let application = NSRunningApplication(processIdentifier: pid)
            let bundleID = coreAudioBundleID.isEmpty ? (application?.bundleIdentifier ?? "") : coreAudioBundleID
            let applicationName = application?.localizedName ?? ""

            guard SourceProcessMatcher.matches(
                source: source,
                bundleIdentifier: bundleID,
                executablePath: SRProcessExecutablePath(pid)
            ) else {
                return nil
            }

            return AudioProcessInfo(
                id: objectID,
                pid: pid,
                bundleIdentifier: bundleID,
                applicationName: applicationName.isEmpty ? source.name : applicationName,
                isRunningOutput: (try? readBool(objectID, selector: kAudioProcessPropertyIsRunningOutput)) ?? false
            )
        }
        .sorted {
            if $0.isRunningOutput != $1.isRunningOutput {
                return $0.isRunningOutput && !$1.isRunningOutput
            }
            return $0.pid < $1.pid
        }
    }

    private func processObjectIDs() throws -> [AudioObjectID] {
        var address = propertyAddress(kAudioHardwarePropertyProcessObjectList)
        let stride = MemoryLayout<AudioObjectID>.stride

        // Processes can start between the size query and read. Retry a growing
        // list instead of failing a healthy relay when another app opens audio.
        for attempt in 0..<3 {
            var byteCount: UInt32 = 0
            try CoreAudioFailure.check(
                AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &byteCount),
                operation: "Reading the audio process list size"
            )
            guard byteCount > 0 else { return [] }
            guard Int(byteCount) % stride == 0 else {
                throw CoreAudioFailure(
                    operation: "Reading the audio process list",
                    status: kAudioHardwareBadPropertySizeError
                )
            }

            let allocatedByteCount = byteCount
            var objectIDs = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(byteCount) / stride)
            let status = objectIDs.withUnsafeMutableBytes { bytes in
                AudioObjectGetPropertyData(systemObject, &address, 0, nil, &byteCount, bytes.baseAddress!)
            }
            if status == kAudioHardwareBadPropertySizeError, attempt < 2 { continue }
            try CoreAudioFailure.check(status, operation: "Reading the audio process list")
            guard byteCount <= allocatedByteCount, Int(byteCount) % stride == 0 else {
                throw CoreAudioFailure(
                    operation: "Reading the audio process list",
                    status: kAudioHardwareBadPropertySizeError
                )
            }
            // A shrinking list may successfully return fewer objects.
            return Array(objectIDs.prefix(Int(byteCount) / stride))
        }
        throw CoreAudioFailure(
            operation: "Reading the audio process list",
            status: kAudioHardwareBadPropertySizeError
        )
    }

    func defaultOutputDevice() throws -> OutputDeviceInfo {
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var byteCount = UInt32(MemoryLayout<AudioDeviceID>.size)
        try CoreAudioFailure.check(
            AudioObjectGetPropertyData(systemObject, &address, 0, nil, &byteCount, &deviceID),
            operation: "Finding the default output device"
        )

        guard deviceID != kAudioObjectUnknown else {
            throw RelayError.noOutputDevice
        }

        let sampleRate = try readDouble(deviceID, selector: kAudioDevicePropertyNominalSampleRate)
        guard sampleRate.isFinite, sampleRate >= 1, sampleRate <= Double(Int32.max) else {
            throw CoreAudioFailure(
                operation: "Reading the output sample rate",
                status: kAudioDeviceUnsupportedFormatError
            )
        }

        return OutputDeviceInfo(
            id: deviceID,
            uid: try readString(deviceID, selector: kAudioDevicePropertyDeviceUID),
            name: try readString(deviceID, selector: kAudioObjectPropertyName),
            sampleRate: sampleRate
        )
    }

    static func sourceTapDescription(
        processes: [AudioProcessInfo],
        outputDevice: OutputDeviceInfo
    ) -> CATapDescription {
        // Use the selected device stream's format and clock. Enabling mixdown
        // selects a different capture path even when deviceUID is also set;
        // that path produced recurring dropouts and warble on Bluetooth output.
        let description = CATapDescription(
            processes: processes.map(\.id),
            deviceUID: outputDevice.uid,
            stream: 0
        )
        description.name = "Spatial Bridge — выбранное приложение"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        return description
    }

    func createSourceTap(processes: [AudioProcessInfo], outputDevice: OutputDeviceInfo) throws -> AudioObjectID {
        let description = Self.sourceTapDescription(processes: processes, outputDevice: outputDevice)
        var tapID = AudioObjectID(kAudioObjectUnknown)
        try CoreAudioFailure.check(
            AudioHardwareCreateProcessTap(description, &tapID),
            operation: "Создание перехвата звука выбранного приложения"
        )
        return tapID
    }

    func tapUID(_ tapID: AudioObjectID) throws -> String {
        try readString(tapID, selector: kAudioTapPropertyUID)
    }

    func tapFormat(_ tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = propertyAddress(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var byteCount = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try CoreAudioFailure.check(
            AudioObjectGetPropertyData(tapID, &address, 0, nil, &byteCount, &format),
            operation: "Reading the process tap format"
        )
        return format
    }

    func createAggregateDevice(tapUID: String) throws -> AudioObjectID {
        let aggregateUID = "local.SpatialBridge.aggregate.\(UUID().uuidString)"
        let tapEntry: [String: Any] = [
            kAudioSubTapUIDKey: tapUID,
            kAudioSubTapDriftCompensationKey: true
        ]
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Spatial Bridge Capture",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [tapEntry]
        ]

        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        try CoreAudioFailure.check(
            AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
            operation: "Creating the private tap device"
        )
        return aggregateID
    }

    // HAL can return the aggregate ID before publishing its tap input.
    // Starting an IOProc during that interval can block the next connection.
    func waitForTapInput(_ device: AudioObjectID) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        var streams = propertyAddress(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        repeat {
            var size: UInt32 = 0
            if (try? readBool(device, selector: kAudioDevicePropertyDeviceIsAlive)) == true,
               AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr,
               size >= MemoryLayout<AudioStreamID>.size {
                return
            }
            Thread.sleep(forTimeInterval: 0.02)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw RelayError.captureFailed("Core Audio пока не предоставил входной поток")
    }

    @discardableResult
    func destroyAggregateDevice(_ deviceID: AudioObjectID) -> OSStatus {
        guard deviceID != kAudioObjectUnknown else { return noErr }
        return AudioHardwareDestroyAggregateDevice(deviceID)
    }

    @discardableResult
    func destroyTap(_ tapID: AudioObjectID) -> OSStatus {
        guard tapID != kAudioObjectUnknown else { return noErr }
        return AudioHardwareDestroyProcessTap(tapID)
    }

    /// Restores direct process audio even if a lower-level callback cannot be
    /// destroyed immediately. This is the teardown path's last-resort safety net.
    @discardableResult
    func unmuteTap(_ tapID: AudioObjectID) -> OSStatus {
        guard tapID != kAudioObjectUnknown else { return noErr }

        var address = propertyAddress(kAudioTapPropertyDescription)
        var description: CATapDescription?
        var byteCount = UInt32(MemoryLayout<CATapDescription?>.size)
        let readStatus = withUnsafeMutablePointer(to: &description) { pointer in
            AudioObjectGetPropertyData(tapID, &address, 0, nil, &byteCount, pointer)
        }
        guard readStatus == noErr else { return readStatus }
        guard let description else { return kAudioHardwareUnspecifiedError }

        description.muteBehavior = .unmuted
        var updatedDescription: CATapDescription? = description
        byteCount = UInt32(MemoryLayout<CATapDescription?>.size)
        return withUnsafePointer(to: &updatedDescription) { pointer in
            AudioObjectSetPropertyData(tapID, &address, 0, nil, byteCount, pointer)
        }
    }

    private func readPID(_ objectID: AudioObjectID) throws -> pid_t {
        var address = propertyAddress(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var byteCount = UInt32(MemoryLayout<pid_t>.size)
        try CoreAudioFailure.check(
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, &value),
            operation: "Reading an audio process identifier"
        )
        return value
    }

    private func readBool(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) throws -> Bool {
        var address = propertyAddress(selector)
        var value: UInt32 = 0
        var byteCount = UInt32(MemoryLayout<UInt32>.size)
        try CoreAudioFailure.check(
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, &value),
            operation: "Reading an audio property"
        )
        return value != 0
    }

    private func readDouble(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) throws -> Double {
        var address = propertyAddress(selector)
        var value: Float64 = 0
        var byteCount = UInt32(MemoryLayout<Float64>.size)
        try CoreAudioFailure.check(
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, &value),
            operation: "Reading an audio property"
        )
        return value
    }

    private func readString(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) throws -> String {
        var address = propertyAddress(selector)
        // These HAL string properties return a retained CFString. Express that
        // ownership explicitly when writing through the untyped C API.
        var value: Unmanaged<CFString>?
        var byteCount = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, pointer)
        }
        let string = value?.takeRetainedValue()
        try CoreAudioFailure.check(status, operation: "Reading an audio property")
        guard let string else {
            throw CoreAudioFailure(operation: "Reading an audio property", status: kAudioHardwareUnspecifiedError)
        }
        return string as String
    }
}

