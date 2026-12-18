import XCTest
@testable import SpatialBridge

final class SourceSelectionTests: XCTestCase {
    private static let spotify = AudioSource(id: "com.spotify.client", name: "Spotify", bundlePath: nil)
    private static let yandexMusic = AudioSource(id: "ru.yandex.desktop.music", name: "Музыка", bundlePath: nil)

    private func detected(_ source: AudioSource, active: Bool = true, processID: UInt32 = 1) -> DetectedAudioSource {
        DetectedAudioSource(source: source, processes: [AudioProcessInfo(
            id: processID, pid: Int32(processID), bundleIdentifier: source.id,
            applicationName: source.name, isRunningOutput: active
        )])
    }

    func testExecutablePathFindsOuterApplicationInsteadOfNestedHelper() {
        XCTAssertEqual(AudioSourceResolver.outerApplicationBundleURL(forExecutablePath:
            "/Applications/Music Player.app/Contents/Frameworks/Player Helper.app/Contents/MacOS/Player Helper")?.path,
            "/Applications/Music Player.app")
    }

    func testDaemonAndRelativePathsDoNotInventAnApplication() {
        XCTAssertNil(AudioSourceResolver.outerApplicationBundleURL(forExecutablePath: "/usr/libexec/coreaudiod"))
        XCTAssertNil(AudioSourceResolver.outerApplicationBundleURL(forExecutablePath: "Player.app/Contents/MacOS/Player"))
    }

    func testInternalProbeIdentificationHasBundleBoundaries() {
        XCTAssertTrue(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "local.SpatialBridge.AudioProbe"))
        XCTAssertTrue(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "local.SpatialBridge.AudioProbe.helper"))
        XCTAssertTrue(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "local.SpatialBridge.AudioCheck"))
        XCTAssertTrue(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "Local.SpatialBridge.AudioCheck.Helper"))
        XCTAssertFalse(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "local.SpatialBridge.AudioCheckPlayer"))
        XCTAssertFalse(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "local.SpatialBridge.AudioProbeOther"))
        XCTAssertFalse(AudioSourceResolver.isInternalTestApplication(bundleIdentifier: "com.example.music"))
    }

    func testAutomaticSelectionWaitsWithoutActiveOutput() {
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: []), .idle)
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [detected(Self.spotify, active: false)]), .idle)
    }

    func testAutomaticSelectionUsesSoleActualOutput() {
        let candidate = detected(Self.yandexMusic)
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [candidate]), .selected(candidate))
    }

    func testCurrentSourceRemainsSelectedDuringOtherAudio() {
        let music = detected(Self.yandexMusic)
        let other = detected(AudioSource(id: "com.example.call", name: "Call", bundlePath: nil), processID: 2)
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [other, music], currentSource: music.source), .selected(music))
    }

    func testSimultaneousApplicationsChooseAStableSourceInEitherOrder() {
        let spotify = detected(Self.spotify)
        let yandex = detected(Self.yandexMusic, processID: 2)
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [yandex, spotify]), .selected(spotify))
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [spotify, yandex]), .selected(spotify))
    }

    func testAutomaticSelectionMovesToRemainingApplicationAfterOldSourceStops() {
        let candidate = detected(Self.yandexMusic)
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [candidate], currentSource: Self.spotify), .selected(candidate))
    }

    func testCurrentSourceMatchesActualBundleCopyDespiteSameIdentifier() {
        let first = AudioSource(id: "com.example.player", name: "Player", bundlePath: "/Applications/Player.app")
        let second = AudioSource(id: "com.example.player", name: "Player", bundlePath: "/Users/test/Player.app")
        let a = detected(first), b = detected(second, processID: 2)
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [a, b], currentSource: second), .selected(b))
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [a, b]), .selected(a))
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [b, a], frontmostBundlePath: second.bundlePath), .selected(b))
        XCTAssertEqual(AutomaticSourceSelector.select(activeSources: [b, a], currentSource: first, frontmostBundlePath: second.bundlePath), .selected(a))
    }

    func testMatchesElectronHelperInsideSelectedBundleDespiteDifferentID() {
        let source = AudioSource(id: "ru.yandex.desktop.music", name: "Музыка",
                                 bundlePath: "/Applications/Yandex Music.app")
        XCTAssertTrue(SourceProcessMatcher.matches(source: source,
            bundleIdentifier: "com.electron.helper.audio",
            executablePath: "/Applications/Yandex Music.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"))
    }

    func testRejectsAnotherApplicationWithSimilarPathOrClaimedBundleID() {
        let source = AudioSource(id: "ru.yandex.desktop.music", name: "Музыка",
                                 bundlePath: "/Applications/Yandex Music.app")
        for path in ["/Applications/Yandex Music.app.evil/Contents/MacOS/Audio",
                     "/Applications/Other.app/Contents/MacOS/Audio"] {
            XCTAssertFalse(SourceProcessMatcher.matches(source: source,
                bundleIdentifier: source.id, executablePath: path))
        }
    }

    func testBundleFallbackAcceptsMainAndChildIDsAndRejectsSimilarNames() {
        XCTAssertTrue(SourceProcessMatcher.matches(source: Self.spotify,
            bundleIdentifier: "com.spotify.client", executablePath: nil))
        XCTAssertTrue(SourceProcessMatcher.matches(source: Self.spotify,
            bundleIdentifier: "com.spotify.client.helper", executablePath: nil))
        XCTAssertTrue(SourceProcessMatcher.matches(source: Self.yandexMusic,
            bundleIdentifier: "ru.yandex.desktop.music.helper", executablePath: nil))
        for bundle in ["com.spotify.clientfake", "com.apple.Safari", "", "com.example.spotify"] {
            XCTAssertFalse(SourceProcessMatcher.matches(source: Self.spotify,
                bundleIdentifier: bundle, executablePath: nil))
        }
    }

    func testBrowserHelperDoesNotMatchADifferentBrowser() {
        let source = AudioSource(id: "com.example.browser", name: "Браузер",
                                 bundlePath: "/Applications/Browser.app")
        XCTAssertTrue(SourceProcessMatcher.matches(source: source,
            bundleIdentifier: "com.chromium.audio",
            executablePath: "/Applications/Browser.app/Contents/Frameworks/Audio Helper"))
        XCTAssertFalse(SourceProcessMatcher.matches(source: source,
            bundleIdentifier: "com.chromium.audio",
            executablePath: "/Applications/Another Browser.app/Contents/Frameworks/Audio Helper"))
    }
}
