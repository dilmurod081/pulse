import PulseAI
import PulseCore
import PulseParse
import SwiftUI

/// The entry screen: speak or type, watch it be understood, save.
///
/// Built around the microphone because talking is by far the fastest way to log a spend and because
/// the previous design buried entry behind a small toolbar icon — a feature nobody can find is a
/// feature that does not exist.
///
/// The flow is deliberately one screen with no modal steps: your words appear as you say them, the
/// amount grows and takes on weight as it is understood, chips show what was recognised, and one
/// large button saves. Nothing to navigate.
public struct SpeakToLogView: View {

    @State private var model: QuickAddModel
    @State private var voice = VoiceInput()
    @State private var impactTrigger = 0
    @State private var justSaved = false
    @FocusState private var typingFocused: Bool

    private let typicalSpend: Money
    private let onCommit: (LedgerEntry) -> Void

    public init(
        parser: ExpenseParser,
        baseCurrency: Currency = .uzs,
        interpreter: LayeredInterpreter? = nil,
        typicalSpend: Money,
        onCommit: @escaping (LedgerEntry) -> Void
    ) {
        _model = State(
            wrappedValue: QuickAddModel(
                parser: parser, baseCurrency: baseCurrency, interpreter: interpreter
            )
        )
        self.typicalSpend = typicalSpend
        self.onCommit = onCommit
    }

    private var weight: Pulse.Weight { model.weight(typical: typicalSpend) }
    private var tint: Color { Pulse.Palette.amount(weight: weight, isExpense: model.isExpense) }

    public var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            amountArea

            Spacer(minLength: 12)

            VStack(spacing: 16) {
                heardText
                LanguagePicker(selection: $voice.language)
                    .opacity(voice.isListening ? 0.4 : 1)
                    .animation(Pulse.Motion.snap, value: voice.isListening)
                micRow
                typeRow
                saveButton
            }
            .padding(.horizontal, Pulse.Layout.screenPadding)
            .padding(.bottom, 8)
        }
        .background(Pulse.Palette.surface)
        .onChange(of: voice.transcript) { _, new in
            // Feed speech straight into the same parser the keyboard uses — one path, so voice and
            // typing can never disagree about what a phrase means.
            if !new.isEmpty { model.text = new }
        }
        .onDisappear { voice.stop() }
    }

    // MARK: - Pieces

    private var amountArea: some View {
        VStack(spacing: 14) {
            AmountDisplay(money: model.displayMoney, weight: weight, isExpense: model.isExpense)
                .amountImpact(trigger: $impactTrigger, weight: weight)
                .overlay(alignment: .top) {
                    if justSaved {
                        Text("Saved")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(tint)
                            .offset(y: -26)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }

            chips
        }
    }

    /// What the app understood, one piece at a time.
    @ViewBuilder private var chips: some View {
        HStack(spacing: 8) {
            if let category = model.category {
                Chip(symbol: category.symbolName, label: category.englishName, tint: tint)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
            if let merchant = model.merchant {
                Chip(symbol: "storefront", label: merchant, tint: .secondary)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
            if model.date != nil, model.date != .today {
                Chip(symbol: "calendar", label: "earlier", tint: .secondary)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .frame(minHeight: 34)
        .animation(Pulse.Motion.snap, value: model.category)
        .animation(Pulse.Motion.snap, value: model.merchant)
    }

    /// The words themselves, so a mis-hearing is visible and correctable rather than mysterious.
    @ViewBuilder private var heardText: some View {
        Group {
            if model.isConsultingModel {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Thinking…").foregroundStyle(.secondary)
                }
            } else if !model.text.isEmpty {
                Text(model.text)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            } else if voice.isListening {
                Text("Listening…").foregroundStyle(.secondary)
            } else if let prompt = model.prompt {
                Text(prompt).foregroundStyle(.secondary)
            } else {
                Text(hint).foregroundStyle(.tertiary)
            }
        }
        .font(.callout)
        .frame(minHeight: 44)
        .animation(Pulse.Motion.snap, value: model.isConsultingModel)
    }

    private var hint: String {
        switch voice.language {
        case .russian: "\"такси 25 тысяч\""
        case .english: "\"spent 45k on lunch\""
        case .uzbekViaTurkish: "\"obedga 45 ming\""
        }
    }

    private var micRow: some View {
        VStack(spacing: 8) {
            MicButton(isListening: voice.isListening, levels: voice.levels, tint: tint) {
                toggleListening()
            }

            switch voice.state {
            case .denied:
                Label("Allow microphone access in Settings", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            case .unavailable:
                Label("Speech unavailable for this language", systemImage: "waveform.slash")
                    .font(.caption).foregroundStyle(.secondary)
            default:
                if voice.language.isApproximate && !voice.isListening {
                    // Said plainly rather than hidden: Apple does not recognise Uzbek, and someone
                    // getting rough results deserves to know why rather than assume the app is broken.
                    Text("Uzbek isn't supported by iOS speech — using Turkish, so expect some errors.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    /// Typing stays available for Uzbek, for noisy rooms, and for corrections.
    private var typeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard").foregroundStyle(.tertiary)
            TextField("or type it", text: $model.text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...2)
                .focused($typingFocused)
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            if !model.text.isEmpty {
                Button {
                    model.reset()
                    voice.reset()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Pulse.Palette.surfaceRaised, in: .rect(cornerRadius: 16))
        .animation(Pulse.Motion.snap, value: model.text.isEmpty)
    }

    private var saveButton: some View {
        Button(action: commit) {
            HStack(spacing: 8) {
                Image(systemName: model.isExpense ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                Text(model.isExpense ? "Save spending" : "Save income")
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
        .disabled(!model.canCommit)
        .animation(Pulse.Motion.snap, value: model.canCommit)
    }

    // MARK: - Actions

    private func toggleListening() {
        if voice.isListening {
            voice.stop()
        } else {
            typingFocused = false
            model.reset()
            Haptics.shared.parsed()
            Task { await voice.start() }
        }
    }

    private func commit() {
        guard let entry = model.makeTransaction(source: voice.transcript.isEmpty ? .text : .voice)
        else { return }

        voice.stop()
        impactTrigger += 1
        if entry.kind == .expense {
            Haptics.shared.spend(weight: weight)
        } else {
            Haptics.shared.receive()
        }
        onCommit(entry)

        withAnimation(Pulse.Motion.snap) { justSaved = true }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(Pulse.Motion.snap) { justSaved = false }
        }

        model.reset()
        voice.reset()
    }
}
