import PulseAI
import PulseCore
import PulseParse
import SwiftUI

/// One turn of the conversation.
public struct AssistantMessage: Identifiable, Sendable {
    public let id = UUID()
    public let isFromUser: Bool
    public let text: String
    /// Present when the reply is an answer computed from the ledger.
    public let answer: SpendingAnswer?
    /// Present when the turn logged something.
    public let logged: LedgerEntry?

    public init(
        isFromUser: Bool, text: String, answer: SpendingAnswer? = nil, logged: LedgerEntry? = nil
    ) {
        self.isFromUser = isFromUser
        self.text = text
        self.answer = answer
        self.logged = logged
    }
}

/// A conversation about your money.
///
/// Two things happen here and only two, because those are the two the app can do *correctly*.
/// Say what you spent and it is logged; ask about your spending and the figure is computed from your
/// entries. It will not chat about the weather, and it does not pretend to — the on-device model is
/// trained to extract transactions, and an assistant that improvises about someone's finances is worse
/// than one with an honest, narrow job.
@MainActor
public struct AssistantView: View {

    @State private var messages: [AssistantMessage] = []
    @State private var draft = ""
    @State private var voice = VoiceInput()
    @State private var isWorking = false
    @FocusState private var focused: Bool

    private let parser: ExpenseParser
    private let interpreter: LayeredInterpreter?
    /// The free-chat path. Optional: without it the assistant still logs and answers, it just cannot
    /// hold a conversation, which is a reasonable build to ship.
    private let conversation: (any ConversationModel)?
    private let baseCurrency: Currency
    private let entries: () -> [LedgerEntry]
    private let onCommit: (LedgerEntry) -> Void

    public init(
        parser: ExpenseParser,
        interpreter: LayeredInterpreter? = nil,
        conversation: (any ConversationModel)? = nil,
        baseCurrency: Currency = .uzs,
        entries: @escaping () -> [LedgerEntry],
        onCommit: @escaping (LedgerEntry) -> Void
    ) {
        self.parser = parser
        self.interpreter = interpreter
        self.conversation = conversation
        self.baseCurrency = baseCurrency
        self.entries = entries
        self.onCommit = onCommit
    }

    public var body: some View {
        VStack(spacing: 0) {
            transcript
            composer
        }
        .background(Pulse.Palette.surface)
        .onChange(of: voice.transcript) { _, new in
            if !new.isEmpty { draft = new }
        }
        .onDisappear { voice.stop() }
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if messages.isEmpty { welcome }

                    ForEach(messages) { message in
                        MessageBubble(message: message, baseCurrency: baseCurrency)
                            .id(message.id)
                            // Each turn arrives from the side it belongs to, so the conversation
                            // reads as a conversation rather than a list refreshing.
                            .transition(
                                .move(edge: message.isFromUser ? .trailing : .leading)
                                    .combined(with: .opacity)
                            )
                    }

                    if isWorking {
                        ThinkingBubble().id("thinking")
                    }
                }
                .padding(Pulse.Layout.screenPadding)
            }
            .onChange(of: messages.count) { _, _ in
                withAnimation(Pulse.Motion.snap) {
                    proxy.scrollTo(messages.last?.id, anchor: .bottom)
                }
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Pulse.Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pulse").font(.headline)
                    Text("Tell me what you spent, or ask about it.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }

            // Concrete examples in all three languages, tappable. Far more useful than instructions:
            // one tap shows exactly what the app can follow.
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.examples, id: \.self) { example in
                    Button {
                        draft = example
                        send()
                    } label: {
                        HStack {
                            Text(example).font(.callout)
                            Spacer()
                            Image(systemName: "arrow.up.left").font(.caption2)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(Pulse.Palette.surfaceRaised, in: .rect(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private static let examples = [
        "obedga 45 ming",
        "такси 25 тысяч",
        "how much did I spend this month?",
        "куда уходят деньги?",
    ]

    // MARK: - Composer

    private var composer: some View {
        HStack(spacing: 10) {
            Button {
                if voice.isListening {
                    voice.stop()
                } else {
                    focused = false
                    Task { await voice.start() }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(voice.isListening ? Pulse.Palette.expense : Pulse.Palette.accent)
                        .frame(width: 44, height: 44)
                    if voice.isListening {
                        Waveform(levels: voice.levels)
                            .frame(width: 22, height: 18)
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "mic.fill").foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .animation(Pulse.Motion.snap, value: voice.isListening)

            TextField(voice.isListening ? "Listening…" : "Say or ask something", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($focused)
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Pulse.Palette.surfaceRaised, in: .capsule)
                .onSubmit(send)

            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(draft.isEmpty ? Color.secondary.opacity(0.4) : Pulse.Palette.accent)
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            .animation(Pulse.Motion.snap, value: draft.isEmpty)
        }
        .padding(.horizontal, Pulse.Layout.screenPadding)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Turn handling

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        voice.stop()
        voice.reset()
        draft = ""
        withAnimation(Pulse.Motion.snap) {
            messages.append(AssistantMessage(isFromUser: true, text: text))
        }

        Task { await respond(to: text) }
    }

    private func respond(to text: String) async {
        isWorking = true
        defer { isWorking = false }

        // Three paths, tried in order of how certain we can be.
        //
        // A confident transaction is logged. A question about the user's own spending is answered by
        // arithmetic over their entries and never by the model — a fabricated total is the one failure
        // that would destroy trust in the whole app. Everything else is a conversation, which is the
        // only path where the model's own words reach the user.
        let outcome = parser.parse(text)

        if case .transaction(let parsed) = outcome,
            let entry = parsed.makeTransaction(
                baseCurrency: baseCurrency, now: Date(), source: .text, rawInput: text
            )
        {
            log(entry)
            return
        }

        if let query = parser.parseQuery(text) {
            let answer = SpendingAnswerer(baseCurrency: baseCurrency)
                .answer(query, entries: entries())
            Haptics.shared.parsed()
            withAnimation(Pulse.Motion.snap) {
                messages.append(
                    AssistantMessage(isFromUser: false, text: answer.headline, answer: answer)
                )
            }
            return
        }

        // Amount-shaped but uncertain: let the model settle it before falling through to chat.
        if case .needsConfirmation = outcome, let interpreter,
            let refined = try? await interpreter.interpret(text),
            case .transaction(let parsed) = refined,
            let entry = parsed.makeTransaction(
                baseCurrency: baseCurrency, now: Date(), source: .text, rawInput: text
            )
        {
            log(entry)
            return
        }

        await converse(about: text)
    }

    /// Free conversation — the only path where the model speaks in its own words.
    private func converse(about text: String) async {
        guard let conversation, await conversation.isReady else {
            withAnimation(Pulse.Motion.snap) {
                messages.append(
                    AssistantMessage(
                        isFromUser: false,
                        text: "I can log spending and answer questions about it. "
                            + "Try \"lunch 45k\" or \"how much did I spend this month?\""
                    )
                )
            }
            return
        }

        let history = messages.suffix(8).map { ChatTurn(isUser: $0.isFromUser, text: $0.text) }
        let reply = ((try? await conversation.reply(to: history)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        withAnimation(Pulse.Motion.snap) {
            messages.append(
                AssistantMessage(
                    isFromUser: false,
                    text: reply.isEmpty ? "Sorry — I lost that one. Say it again?" : reply
                )
            )
        }
    }

    private func log(_ entry: LedgerEntry) {
        onCommit(entry)
        let weight = Pulse.Weight(
            amountMinorUnits: Int64(clamping: entry.baseAmount.minorUnits.magnitude),
            typicalMinorUnits: 150_000_00
        )
        if entry.kind == .expense {
            Haptics.shared.spend(weight: weight)
        } else {
            Haptics.shared.receive()
        }

        withAnimation(Pulse.Motion.settle(weight: weight)) {
            messages.append(
                AssistantMessage(
                    isFromUser: false,
                    text: "Logged \(entry.category.englishName.lowercased()).",
                    logged: entry
                )
            )
        }
    }
}
