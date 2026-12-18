import Foundation

/// A whole application, including audio helpers inside its outer .app bundle.
struct AudioSource: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let bundlePath: String?
}

struct DetectedAudioSource: Equatable, Sendable {
    let source: AudioSource
    let processes: [AudioProcessInfo]
}

enum AutomaticSourceSelection: Equatable, Sendable {
    case idle
    case selected(DetectedAudioSource)
}

enum AutomaticSourceSelector {
    /// Keep the current application while it still produces output. Without a
    /// current source prefer the foreground player, then stable bundle order.
    static func select(
        activeSources: [DetectedAudioSource],
        currentSource: AudioSource? = nil,
        frontmostBundlePath: String? = nil
    ) -> AutomaticSourceSelection {
        let active = activeSources.filter { $0.processes.contains(where: \.isRunningOutput) }
            .sorted {
                if $0.source.id != $1.source.id { return $0.source.id < $1.source.id }
                return ($0.source.bundlePath ?? "") < ($1.source.bundlePath ?? "")
            }
        if let currentSource,
           let current = active.first(where: { sameApplication($0.source, currentSource) }) {
            return .selected(current)
        }
        if let path = frontmostBundlePath, let front = active.first(where: { $0.source.bundlePath == path }) {
            return .selected(front)
        }
        guard let first = active.first else { return .idle }
        return .selected(first)
    }

    private static func sameApplication(_ lhs: AudioSource, _ rhs: AudioSource) -> Bool {
        // Paths distinguish two running copies of an application that share an ID.
        if let left = lhs.bundlePath, let right = rhs.bundlePath { return left == right }
        return lhs.id == rhs.id
    }
}

enum AudioSourceResolver {
    /// Chromium/Electron helpers may be nested .app bundles. The first .app in
    /// the canonical executable path is the owning user-facing application.
    static func outerApplicationBundleURL(forExecutablePath path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let components = URL(fileURLWithPath: path).resolvingSymlinksInPath().pathComponents
        guard let index = components.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else {
            return nil
        }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(components.prefix(index + 1))),
                   isDirectory: true)
    }

    static func isInternalTestApplication(bundleIdentifier: String) -> Bool {
        let id = bundleIdentifier.lowercased()
        return ["local.spatialbridge.audioprobe", "local.spatialbridge.audiocheck"].contains { root in
            id == root || id.hasPrefix(root + ".")
        }
    }
}

enum SourceProcessMatcher {
    static func matches(source: AudioSource, bundleIdentifier: String, executablePath: String?) -> Bool {
        // Bundle membership catches helpers whose IDs differ from the main app.
        // A known executable outside the selected bundle is always rejected.
        if let root = source.bundlePath, let path = executablePath, !path.isEmpty {
            let canonicalRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
            let canonicalPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return canonicalPath.hasPrefix(canonicalRoot + "/")
        }
        // With no process path, require an exact or dot-delimited child ID.
        let bundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let requested = source.id.lowercased()
        return !requested.isEmpty && (bundle == requested || bundle.hasPrefix(requested + "."))
    }
}
