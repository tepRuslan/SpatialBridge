import AppKit
import AVFoundation
import Foundation

/// Finite, low-level stereo stimulus for an opt-in audio-path test.
/// Does not capture a microphone, save audio or access the network.
@main
struct AudioProbe {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard sampleRate.isFinite, sampleRate >= 8_000,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                  frameCapacity: AVAudioFrameCount((sampleRate * 0.5).rounded())),
              let channels = buffer.floatChannelData else {
            fputs("AudioProbe: no usable stereo output format\n", stderr)
            exit(2)
        }

        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            let time = Double(frame) / sampleRate
            channels[0][frame] = Float(sin(2 * Double.pi * 440 * time))
            channels[1][frame] = Float(sin(2 * Double.pi * 660 * time))
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        player.volume = 0.01
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        do {
            engine.prepare()
            try engine.start()
            player.play()
        } catch {
            fputs("AudioProbe: \(error.localizedDescription)\n", stderr)
            exit(3)
        }

        print("AudioProbe started: pid=\(getpid()), sampleRate=\(sampleRate), duration=12s, amplitude=0.01")
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            player.stop()
            engine.stop()
            app.terminate(nil)
        }
        withExtendedLifetime((engine, player, buffer)) { app.run() }
    }
}
