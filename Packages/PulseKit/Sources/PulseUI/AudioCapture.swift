import Foundation

#if os(iOS)
    import AVFoundation
    import Speech
#endif

/// Owns the microphone and the audio engine.
///
/// Deliberately **not** main-actor isolated, and that is the entire reason this type exists.
/// `installTap`'s callback arrives on a real-time audio thread. A closure written inside a
/// `@MainActor` type inherits main-actor isolation, and Swift 6 then asserts that isolation on entry —
/// which fails on the audio thread and traps the process. Wrapping the body in `Task { @MainActor }`
/// does not help, because the assertion fires *before* the body runs.
///
/// Keeping the engine out here means the tap closure is genuinely non-isolated, and levels are handed
/// back through a `@Sendable` callback that hops to the main actor on its own terms.
final class AudioCapture: @unchecked Sendable {

    #if os(iOS)
        private let engine = AVAudioEngine()
    #endif

    enum CaptureError: Error {
        case unavailableFormat
    }

    /// Start capturing, appending buffers to `request` and reporting loudness.
    ///
    /// `onLevel` is `@Sendable` and is called from the audio thread — it must not touch the UI
    /// directly.
    func start(
        appendingTo request: AnyObject?,
        onLevel: @escaping @Sendable (Double) -> Void
    ) throws {
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)

            // installTap traps rather than throws on a zero-rate or zero-channel format, which is what
            // an inactive or hijacked session produces. Check before, not after.
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw CaptureError.unavailableFormat
            }

            let speechRequest = request as? SFSpeechAudioBufferRecognitionRequest

            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                speechRequest?.append(buffer)
                onLevel(Self.loudness(of: buffer))
            }

            engine.prepare()
            try engine.start()
        #else
            throw CaptureError.unavailableFormat
        #endif
    }

    func stop() {
        #if os(iOS)
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
            try? AVAudioSession.sharedInstance().setActive(
                false, options: .notifyOthersOnDeactivation
            )
        #endif
    }

    #if os(iOS)
        /// RMS loudness, compressed so ordinary speech fills the bar rather than hugging the floor.
        private static func loudness(of buffer: AVAudioPCMBuffer) -> Double {
            guard let channel = buffer.floatChannelData?[0] else { return 0.06 }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return 0.06 }

            var sum: Float = 0
            for index in 0..<count {
                sum += channel[index] * channel[index]
            }
            let rms = (sum / Float(count)).squareRoot()
            // Speech sits far below full scale; a linear mapping looks dead.
            return max(0.06, min(1, Double(rms) * 9))
        }
    #endif
}
