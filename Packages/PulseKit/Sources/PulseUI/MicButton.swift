import SwiftUI

/// The microphone: the primary way into the app.
///
/// Made large and central because talking is the fastest way to log a spend, and because a feature
/// hidden behind a small toolbar icon may as well not exist. It is the one control the eye should find
/// without looking.
///
/// While listening it breathes and ripples with your actual voice level rather than on a timer — a
/// fake animation is obvious within a second, and the whole point is to show that the app is really
/// hearing you.
public struct MicButton: View {

    private let isListening: Bool
    private let levels: [Double]
    private let tint: Color
    private let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    public init(
        isListening: Bool,
        levels: [Double],
        tint: Color = Pulse.Palette.accent,
        action: @escaping () -> Void
    ) {
        self.isListening = isListening
        self.levels = levels
        self.tint = tint
        self.action = action
    }

    /// Loudness right now, smoothed over the last few frames so the ring does not jitter.
    private var currentLevel: Double {
        let recent = levels.suffix(4)
        guard !recent.isEmpty else { return 0.06 }
        return recent.reduce(0, +) / Double(recent.count)
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                // Rings that expand with the voice. Two, offset, so loud speech reads as depth
                // rather than as a single flat circle changing size.
                if isListening && !reduceMotion {
                    Circle()
                        .fill(tint.opacity(0.12))
                        .frame(width: 96, height: 96)
                        .scaleEffect(1 + currentLevel * 0.85)
                        .animation(.easeOut(duration: 0.12), value: currentLevel)

                    Circle()
                        .fill(tint.opacity(0.18))
                        .frame(width: 96, height: 96)
                        .scaleEffect(1 + currentLevel * 0.45)
                        .animation(.easeOut(duration: 0.2), value: currentLevel)
                }

                Circle()
                    .fill(isListening ? tint : tint.opacity(0.92))
                    .frame(width: 84, height: 84)
                    .shadow(color: tint.opacity(isListening ? 0.45 : 0.25), radius: isListening ? 18 : 10, y: 6)
                    .scaleEffect(breathe && isListening && !reduceMotion ? 1.06 : 1)

                if isListening {
                    Waveform(levels: levels)
                        .frame(width: 44, height: 30)
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .buttonStyle(.plain)
        .animation(Pulse.Motion.snap, value: isListening)
        .task(id: isListening) {
            guard isListening, !reduceMotion else {
                breathe = false
                return
            }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
        .accessibilityLabel(isListening ? "Stop listening" : "Speak your spending")
        .accessibilityAddTraits(.isButton)
    }
}

/// Live bars driven by microphone loudness.
public struct Waveform: View {
    private let levels: [Double]

    public init(levels: [Double]) {
        self.levels = levels
    }

    public var body: some View {
        // Canvas rather than a stack of shapes: this redraws many times a second, and 28 animated
        // views would cost far more than one draw call.
        Canvas { context, size in
            let visible = levels.suffix(11)
            guard !visible.isEmpty else { return }
            let barWidth = size.width / CGFloat(visible.count) * 0.55
            let gap = size.width / CGFloat(visible.count)

            for (index, level) in visible.enumerated() {
                let height = max(3, size.height * CGFloat(level))
                let x = CGFloat(index) * gap + (gap - barWidth) / 2
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: barWidth, height: height)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: barWidth / 2),
                    with: .style(.foreground)
                )
            }
        }
    }
}

/// A row of language chips, so switching is one tap rather than a settings trip.
public struct LanguagePicker: View {
    @Binding var selection: VoiceLanguage

    public init(selection: Binding<VoiceLanguage>) {
        _selection = selection
    }

    public var body: some View {
        HStack(spacing: 8) {
            ForEach(VoiceLanguage.allCases) { language in
                Button {
                    withAnimation(Pulse.Motion.snap) { selection = language }
                } label: {
                    HStack(spacing: 5) {
                        Text(language.flag)
                        Text(language.label)
                            .font(.footnote.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        selection == language
                            ? Pulse.Palette.accent.opacity(0.16) : Color.primary.opacity(0.05),
                        in: .capsule
                    )
                    .foregroundStyle(selection == language ? Pulse.Palette.accent : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
