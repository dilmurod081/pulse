import Foundation

#if canImport(CoreHaptics)
    import CoreHaptics
#endif
#if canImport(UIKit)
    import UIKit
#endif

/// Tactile feedback for money leaving and arriving.
///
/// This is the part of the app that does the psychological work. A card tap gives you nothing — no
/// weight, no friction, no sense that something left your hand — and that absence is exactly why
/// people overspend. So Pulse puts a physical event back: spending has a *thud*, and the bigger the
/// amount, the heavier and longer it is.
///
/// The patterns are deliberately asymmetric. Spending gets a sharp transient followed by a decaying
/// rumble — the feel of something dropping and settling. Income gets a single soft tap. An app that
/// makes every purchase feel like a reward is working against its own premise.
///
/// Impact strength, named independently of UIKit so the call sites are platform-agnostic.
public enum ImpactStyle: Sendable { case light, medium, heavy }

/// Everything degrades silently: older devices without a haptic engine, Low Power Mode, and users who
/// have turned system haptics off all simply get nothing, and no call site has to care.
@MainActor
public final class Haptics {

    public static let shared = Haptics()

    #if canImport(CoreHaptics)
        private var engine: CHHapticEngine?
    #endif
    private var isAvailable = false

    /// Respect the user's choice. Someone who dislikes haptics should not have to leave the app.
    public var isEnabled = true

    private init() {
        prepare()
    }

    private func prepare() {
        #if canImport(CoreHaptics)
            guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
            do {
                let engine = try CHHapticEngine()
                // The system stops the engine when the app backgrounds or after an audio interruption;
                // without these it silently never fires again.
                engine.stoppedHandler = { [weak self] _ in
                    Task { @MainActor in self?.isAvailable = false }
                }
                engine.resetHandler = { [weak self] in
                    Task { @MainActor in
                        try? self?.engine?.start()
                        self?.isAvailable = true
                    }
                }
                try engine.start()
                self.engine = engine
                isAvailable = true
            } catch {
                isAvailable = false
            }
        #endif
    }

    // MARK: - Money events

    /// Money leaving. Intensity and duration scale with how heavy the amount is for this user.
    ///
    /// Shape: a sharp strike, then a decaying rumble whose length tracks the weight. A routine coffee
    /// is a tap; rent is a thud you feel in your hand for most of a second.
    public func spend(weight: Pulse.Weight) {
        guard isEnabled else { return }

        #if canImport(CoreHaptics)
            guard isAvailable, let engine else {
                fallbackSpend(weight: weight)
                return
            }

            let w = weight.normalized
            var events: [CHHapticEvent] = [
                // The strike.
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        .init(parameterID: .hapticIntensity, value: Float(0.6 + w * 0.4)),
                        .init(parameterID: .hapticSharpness, value: Float(0.7 + w * 0.3)),
                    ],
                    relativeTime: 0
                )
            ]

            // The settle. Only heavier amounts get one — a small spend should not linger.
            if w > 0.25 {
                let duration = 0.18 + w * 0.55
                events.append(
                    CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            .init(parameterID: .hapticIntensity, value: Float(0.25 + w * 0.45)),
                            .init(parameterID: .hapticSharpness, value: Float(0.1 + w * 0.2)),
                        ],
                        relativeTime: 0.045,
                        duration: duration
                    )
                )
            }

            // Fade the rumble out rather than cutting it, or it feels like a glitch instead of a decay.
            let decay = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 1.0),
                    .init(relativeTime: 0.18 + w * 0.55, value: 0.0),
                ],
                relativeTime: 0.045
            )

            play(events: events, curves: w > 0.25 ? [decay] : [])
        #else
            fallbackSpend(weight: weight)
        #endif
    }

    /// Money arriving. One soft tap — pleasant, and deliberately less than a spend.
    public func receive() {
        guard isEnabled else { return }
        #if canImport(CoreHaptics)
            guard isAvailable, let engine else {
                fallbackImpact(.light)
                return
            }
            _ = engine
            play(
                events: [
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            .init(parameterID: .hapticIntensity, value: 0.45),
                            .init(parameterID: .hapticSharpness, value: 0.35),
                        ],
                        relativeTime: 0
                    )
                ],
                curves: []
            )
        #else
            fallbackImpact(.light)
        #endif
    }

    /// The app understood a spoken or typed phrase.
    public func parsed() {
        guard isEnabled else { return }
        fallbackSelection()
    }

    /// The app could not understand, or needs a correction.
    public func needsAttention() {
        guard isEnabled else { return }
        #if canImport(UIKit)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }

    // MARK: - Plumbing

    #if canImport(CoreHaptics)
        private func play(events: [CHHapticEvent], curves: [CHHapticParameterCurve]) {
            guard let engine else { return }
            do {
                let pattern = try CHHapticPattern(events: events, parameterCurves: curves)
                try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
            } catch {
                // A failed haptic is never worth interrupting anyone over.
                isAvailable = false
            }
        }
    #endif

    /// Core Haptics is unavailable (older device, Low Power Mode, simulator) — approximate with the
    /// simple generators, which are always present.
    private func fallbackSpend(weight: Pulse.Weight) {
        let style: ImpactStyle =
            switch weight.normalized {
            case ..<0.3: .light
            case ..<0.7: .medium
            default: .heavy
            }
        fallbackImpact(style)
    }

    private func fallbackImpact(_ style: ImpactStyle) {
        #if canImport(UIKit)
            let uiStyle: UIImpactFeedbackGenerator.FeedbackStyle =
                switch style {
                case .light: .light
                case .medium: .medium
                case .heavy: .heavy
                }
            let generator = UIImpactFeedbackGenerator(style: uiStyle)
            generator.prepare()
            generator.impactOccurred()
        #endif
    }

    private func fallbackSelection() {
        #if canImport(UIKit)
            UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}
