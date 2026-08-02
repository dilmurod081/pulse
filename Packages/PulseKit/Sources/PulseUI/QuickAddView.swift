import PulseAI
import PulseCore
import PulseParse
import SwiftUI

/// Observable state behind the quick-add screen.
///
/// Parsing runs on every keystroke because it costs microseconds and because seeing the app understand
/// you *as you type* is what makes natural-language entry feel trustworthy rather than magic. If the
/// reading only appeared after you hit Save, you would never learn what the app can and cannot follow.
@MainActor
@Observable
public final class QuickAddModel {

    public private(set) var reading: ExpenseParser.Reading?
    public private(set) var outcome: ParseOutcome = .empty

    public var text: String = "" {
        didSet { reparse() }
    }

    /// True while the model is being consulted. Surfaced so the UI can show that thinking is
    /// happening rather than appearing to freeze.
    public private(set) var isConsultingModel = false

    private let parser: ExpenseParser
    private let baseCurrency: Currency
    private let interpreter: LayeredInterpreter?
    private var escalation: Task<Void, Never>?

    public init(
        parser: ExpenseParser,
        baseCurrency: Currency = .uzs,
        interpreter: LayeredInterpreter? = nil
    ) {
        self.parser = parser
        self.baseCurrency = baseCurrency
        self.interpreter = interpreter
    }

    private func reparse() {
        escalation?.cancel()

        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            reading = nil
            outcome = .empty
            isConsultingModel = false
            return
        }

        // The deterministic pass runs on every keystroke — it costs microseconds and it is what makes
        // the app feel like it is reading along with you.
        let analysis = parser.analyze(text)
        reading = analysis
        outcome = parser.parse(text)

        scheduleEscalation(for: analysis)
    }

    /// Ask the model, but only once typing has settled and only when the parser is unsure.
    ///
    /// Debounced because inference costs ~600 ms and a keystroke invalidates it anyway; skipped
    /// entirely when the parser already has a confident, complete reading, which is most of the time.
    private func scheduleEscalation(for analysis: ExpenseParser.Reading) {
        guard let interpreter else { return }
        guard !(analysis.parsed.isComplete && analysis.parsed.confidence >= 0.75) else {
            isConsultingModel = false
            return
        }

        let snapshot = text
        escalation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }

            await MainActor.run { self?.isConsultingModel = true }
            let refined = try? await interpreter.interpret(snapshot)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self, self.text == snapshot else { return }
                self.isConsultingModel = false
                // Only accept the refinement if it actually adds something. A model answer that is
                // no better than the parser's should not make the UI flicker.
                if let refined, refined.parsed != nil || self.reading?.parsed.isComplete == false {
                    self.outcome = refined
                    if let parsed = refined.parsed {
                        self.reading = self.reading.map {
                            ExpenseParser.Reading(
                                parsed: parsed, evidence: $0.evidence,
                                tokens: $0.tokens, normalized: $0.normalized
                            )
                        }
                    }
                }
            }
        }
    }

    /// The amount to show, falling back to zero so the display never disappears mid-typing.
    public var displayMoney: Money {
        guard let amount = reading?.parsed.amount else { return .zero(currency) }
        return Money(decimalMajor: amount, currency: currency)
    }

    public var currency: Currency {
        reading?.parsed.currency ?? baseCurrency
    }

    public var isExpense: Bool {
        (reading?.parsed.kind ?? .expense) == .expense
    }

    public var category: TransactionCategory? { reading?.parsed.category }
    public var date: RelativeDate? { reading?.parsed.date }
    public var merchant: String? { reading?.parsed.merchant }
    public var confidence: Double { reading?.parsed.confidence ?? 0 }

    /// Weight relative to what this user typically spends.
    public func weight(typical: Money) -> Pulse.Weight {
        Pulse.Weight(
            amountMinorUnits: Int64(clamping: displayMoney.minorUnits.magnitude),
            typicalMinorUnits: max(Int64(clamping: typical.minorUnits.magnitude), 1)
        )
    }

    /// Whether the entry can be saved as-is.
    public var canCommit: Bool {
        guard let parsed = reading?.parsed else { return false }
        guard case .notATransaction = outcome else { return parsed.isComplete }
        return false
    }

    /// What the app still needs, phrased for a human.
    public var prompt: String? {
        let result: String?
        switch outcome {
        case .empty, .transaction:
            result = nil
        case .needsConfirmation(_, let missing):
            result = missing.contains(.amount) ? "How much?" : "What was it for?"
        case .notATransaction(let reason):
            result =
                switch reason {
                case .question: "That's a question, not a spend."
                case .command: "Nothing has moved yet."
                case .greeting, .unintelligible: "Didn't catch an amount."
                }
        }
        return result
    }

    public func makeTransaction(now: Date = Date(), source: EntrySource) -> LedgerEntry? {
        reading?.parsed.makeTransaction(
            baseCurrency: baseCurrency, now: now, source: source, rawInput: text
        )
    }

    public func reset() {
        text = ""
    }
}

/// The entry screen: type or speak, watch it be understood, commit.
public struct QuickAddView: View {

    @State private var model: QuickAddModel
    @State private var impactTrigger = 0
    @FocusState private var isFocused: Bool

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

    public var body: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 0)

            AmountDisplay(money: model.displayMoney, weight: weight, isExpense: model.isExpense)
                .amountImpact(trigger: $impactTrigger, weight: weight)

            understanding

            Spacer(minLength: 0)

            inputField
            commitButton
        }
        .padding(Pulse.Layout.screenPadding)
        .background(Pulse.Palette.surface)
        .onAppear { isFocused = true }
    }

    /// The live read-back: what the app currently believes you said.
    ///
    /// Shown as chips rather than a filled form because chips can appear one at a time as evidence
    /// arrives, which is what makes the parse feel like comprehension instead of validation.
    @ViewBuilder private var understanding: some View {
        HStack(spacing: 8) {
            if let category = model.category {
                Chip(
                    symbol: category.symbolName,
                    label: category.englishName,
                    tint: Pulse.Palette.amount(weight: weight, isExpense: model.isExpense)
                )
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if let merchant = model.merchant {
                Chip(symbol: "storefront", label: merchant, tint: .secondary)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if let date = model.date, date != .today {
                Chip(symbol: "calendar", label: dateLabel(date), tint: .secondary)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(Pulse.Motion.snap, value: model.category)
        .animation(Pulse.Motion.snap, value: model.merchant)
        .frame(minHeight: 34)

        HStack(spacing: 6) {
            if model.isConsultingModel {
                // Shown rather than hidden: a 600 ms pause with no explanation reads as a freeze,
                // and "thinking" is the honest description of what is happening.
                ProgressView().controlSize(.mini)
                Text("Thinking…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let prompt = model.prompt {
                Text(prompt)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .animation(Pulse.Motion.snap, value: model.isConsultingModel)
        .frame(minHeight: 22)
    }

    private var inputField: some View {
        TextField(
            "obedga 45 ming…",
            text: $model.text,
            axis: .vertical
        )
        .textFieldStyle(.plain)
        .font(.body)
        .lineLimit(1...3)
        .focused($isFocused)
        #if os(iOS)
            .textInputAutocapitalization(.never)
        #endif
        .autocorrectionDisabled()
        .padding(Pulse.Layout.cardPadding)
        .background(Pulse.Palette.surfaceRaised, in: .rect(cornerRadius: Pulse.Layout.cardRadius))
    }

    private var commitButton: some View {
        Button {
            commit()
        } label: {
            Text(model.isExpense ? "Log spending" : "Log income")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(Pulse.Palette.amount(weight: weight, isExpense: model.isExpense))
        .disabled(!model.canCommit)
        .animation(Pulse.Motion.snap, value: model.canCommit)
    }

    private func commit() {
        guard let transaction = model.makeTransaction(source: .text) else { return }

        // The three parts of the moment land together: the number takes the hit, the hand feels it,
        // and only then does the entry exist.
        impactTrigger += 1
        if transaction.kind == .expense {
            Haptics.shared.spend(weight: weight)
        } else {
            Haptics.shared.receive()
        }
        onCommit(transaction)
        model.reset()
    }

    private func dateLabel(_ date: RelativeDate) -> String {
        switch date {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .dayBeforeYesterday: "2 days ago"
        case .daysAgo(let n): "\(n)d ago"
        case .lastWeekday(let day), .thisWeekday(let day): day.name.capitalized
        case .absolute(_, let month, let day): "\(day)/\(month)"
        }
    }
}

/// A small labelled pill used for the live read-back.
struct Chip: View {
    let symbol: String
    let label: String
    let tint: Color

    var body: some View {
        Label {
            Text(label).font(.footnote.weight(.medium))
        } icon: {
            Image(systemName: symbol).font(.caption2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.12), in: .capsule)
        .foregroundStyle(tint)
    }
}
