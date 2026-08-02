import Foundation
import Observation

#if canImport(Speech)
    import AVFoundation
    import Speech
#endif

/// Speech capture is iOS-only here. The package also builds for macOS so the money logic and parser
/// can be tested without a simulator, and AVAudioSession does not exist there.
#if os(iOS)
    let voiceCaptureAvailable = true
#else
    let voiceCaptureAvailable = false
#endif

/// Which language the microphone is listening for.
///
/// Apple's on-device recogniser supports Russian and English but **not Uzbek** — verified, not
/// assumed. That is the central constraint of this whole feature, and pretending otherwise would give
/// Uzbek speakers a button that produces gibberish.
///
/// Turkish is the interesting workaround: Uzbek is a Turkic language, so the Turkish acoustic model
/// captures much of its phonetics, and Pulse's parser normalises what comes back. It is imperfect and
/// honestly labelled as such. Russian is often the better choice in practice anyway, because Tashkent
/// speech is heavily code-switched and numbers in particular are frequently spoken in Russian.
public enum VoiceLanguage: String, CaseIterable, Sendable, Identifiable {
    case russian
    case english
    /// Uzbek routed through the Turkish recogniser.
    case uzbekViaTurkish

    public var id: String { rawValue }

    public var localeIdentifier: String {
        switch self {
        case .russian: "ru-RU"
        case .english: "en-US"
        case .uzbekViaTurkish: "tr-TR"
        }
    }

    public var label: String {
        switch self {
        case .russian: "Русский"
        case .english: "English"
        case .uzbekViaTurkish: "O'zbek"
        }
    }

    public var flag: String {
        switch self {
        case .russian: "🇷🇺"
        case .english: "🇬🇧"
        case .uzbekViaTurkish: "🇺🇿"
        }
    }

    /// Whether Apple actually recognises this language, or we are approximating it.
    public var isApproximate: Bool { self == .uzbekViaTurkish }
}

/// Listens to the microphone and produces text.
///
/// Streams partial results rather than waiting for the end of speech, because the whole point of the
/// entry screen is that you watch it understand you as you talk. Recognition runs on-device where the
/// locale supports it, so nothing about someone's spending is sent anywhere.
@MainActor
@Observable
public final class VoiceInput {

    public enum State: Equatable, Sendable {
        case idle
        case denied
        case unavailable
        case listening
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var transcript: String = ""

    /// Recent microphone loudness, newest last, for the waveform. Normalised 0…1.
    public private(set) var levels: [Double] = Array(repeating: 0.06, count: 28)

    public var language: VoiceLanguage = .russian

    public var isListening: Bool { state == .listening }

    #if os(iOS)
        private let audioEngine = AVAudioEngine()
        private var recognizer: SFSpeechRecognizer?
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var task: SFSpeechRecognitionTask?
    #endif

    public init() {}

    /// Whether this language can be recognised at all on this device.
    public static func isSupported(_ language: VoiceLanguage) -> Bool {
        #if os(iOS)
            return SFSpeechRecognizer(locale: Locale(identifier: language.localeIdentifier))?
                .isAvailable ?? false
        #else
            return false
        #endif
    }

    // MARK: - Control

    public func start() async {
        #if os(iOS)
            guard await requestPermissions() else {
                state = .denied
                return
            }

            stop()
            transcript = ""

            guard
                let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.localeIdentifier)),
                recognizer.isAvailable
            else {
                state = .unavailable
                return
            }
            self.recognizer = recognizer

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            // Keep audio on the device. This is someone's spending; it has no business on a server.
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            self.request = request

            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers])
                try session.setActive(true, options: .notifyOthersOnDeactivation)

                let input = audioEngine.inputNode
                let format = input.outputFormat(forBus: 0)

                // installTap traps — it does not throw — when handed a format with no sample rate or
                // no channels, which is exactly what an inactive or hijacked audio session yields.
                // Checking first turns a crash into a message.
                guard format.sampleRate > 0, format.channelCount > 0 else {
                    state = .failed("Microphone unavailable")
                    return
                }

                input.removeTap(onBus: 0)
                input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
                    request.append(buffer)
                    let level = Self.loudness(of: buffer)
                    Task { @MainActor in self?.push(level: level) }
                }

                audioEngine.prepare()
                try audioEngine.start()
                state = .listening

                task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    Task { @MainActor in
                        guard let self else { return }
                        if let result {
                            self.transcript = result.bestTranscription.formattedString
                        }
                        if error != nil || (result?.isFinal ?? false) {
                            self.stop()
                        }
                    }
                }
            } catch {
                state = .failed(error.localizedDescription)
                stop()
            }
        #else
            state = .unavailable
        #endif
    }

    public func stop() {
        #if os(iOS)
            if audioEngine.isRunning {
                audioEngine.stop()
                audioEngine.inputNode.removeTap(onBus: 0)
            }
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        if state == .listening { state = .idle }
        levels = Array(repeating: 0.06, count: levels.count)
    }

    public func reset() {
        transcript = ""
        state = .idle
    }

    // MARK: - Internals

    private func push(level: Double) {
        levels.removeFirst()
        levels.append(level)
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
            // Speech sits far below full scale; a straight linear mapping looks dead.
            let scaled = min(1, Double(rms) * 9)
            return max(0.06, scaled)
        }

        /// Ask for microphone and speech permission.
        ///
        /// **`nonisolated` is load-bearing.** Both of these APIs invoke their completion handler on an
        /// arbitrary background queue. Inside a `@MainActor` type the closure would inherit main-actor
        /// isolation, and Swift 6 emits a runtime isolation assertion that fails there — trapping the
        /// process outright rather than throwing something catchable. Detaching the function from the
        /// actor is what makes the callback legal; the `await` hops back to the main actor afterwards.
        private nonisolated func requestPermissions() async -> Bool {
            let speech = await withCheckedContinuation {
                (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard speech == .authorized else { return false }

            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            }
        }
    #endif
}
