import PulseAI
import PulseCore
import PulseParse
import PulseUI
import SwiftUI

/// The app's ledger.
///
/// Holds the entries in memory for the views to read, and writes every change straight through to
/// disk. Keeping the store behind this type means no screen learns where entries come from — and the
/// in-memory copy means the feed never waits on a fetch to redraw.
@MainActor
@Observable
final class Ledger {
    private(set) var entries: [LedgerEntry] = []

    let baseCurrency: Currency = .uzs
    private let store: LedgerStore

    init(store: LedgerStore = LedgerStore()) {
        self.store = store
        entries = store.allEntries()
    }

    func add(_ entry: LedgerEntry) {
        entries.insert(entry, at: 0)
        // Saved immediately: an app that loses the entry you just made is worse than one that never
        // had it, and the volumes here make batching pointless.
        store.insert(entry)
    }

    func delete(_ entry: LedgerEntry) {
        entries.removeAll { $0.id == entry.id }
        store.delete(id: entry.id)
    }

    /// The user's typical outlay, which sets the scale everything else is felt against.
    ///
    /// The median rather than the mean: one rent payment should not redefine what "normal" looks like
    /// for a month of coffees. Falls back to a sensible so'm figure until there is enough history to
    /// say anything — with no data, guessing from an average of nothing would be worse.
    var typicalSpend: Money {
        let amounts = entries
            .filter { $0.kind == .expense }
            .map { $0.baseAmount.minorUnits.magnitude }
            .sorted()
        guard !amounts.isEmpty else { return Money(major: 50_000, currency: baseCurrency) }
        let median = amounts[amounts.count / 2]
        return Money(minorUnits: Int64(clamping: median), currency: baseCurrency)
    }

    var spentToday: Money {
        let calendar = Calendar.autoupdatingCurrent
        return entries
            .filter { calendar.isDateInToday($0.date) }
            .totalSpent(in: baseCurrency)
    }
}

struct RootView: View {
    @State private var ledger = Ledger()
    @State private var isAdding = false

    /// Built once: merging four lexicons is cheap but not free, and the parser is used per keystroke.
    private let parser: ExpenseParser

    /// The parser plus the on-device model. The model is consulted only where the parser is unsure,
    /// which measured on held-out data is worth about 8 points of accuracy.
    private let interpreter: LayeredInterpreter
    private let model = MLXExpenseModel()

    init() {
        let parser = ExpenseParser(lexicon: Lexicon.bundled)
        self.parser = parser
        self.interpreter = LayeredInterpreter(parser: parser, model: model)
    }

    var body: some View {
        NavigationStack {
            SpendingFeed(
                entries: ledger.entries,
                baseCurrency: ledger.baseCurrency,
                typicalSpend: ledger.typicalSpend
            )
            .navigationTitle("Pulse")
            .safeAreaInset(edge: .top) { todayBanner }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isAdding = true
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $isAdding) {
                QuickAddView(
                    parser: parser,
                    baseCurrency: ledger.baseCurrency,
                    interpreter: interpreter,
                    typicalSpend: ledger.typicalSpend
                ) { entry in
                    ledger.add(entry)
                    isAdding = false
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            // Load the weights while the user is reading their feed, so the wait never lands on
            // someone mid-sentence waiting for a parse.
            .task { await model.warmUp() }
        }
    }

    /// Today's spending, always visible.
    ///
    /// This is the number the app exists to make you feel, so it does not live in a tab you have to
    /// go and find. It grows and deepens as the day's total rises against a normal day.
    private var todayBanner: some View {
        let spent = ledger.spentToday
        let weight = Pulse.Weight(
            amountMinorUnits: Int64(clamping: spent.minorUnits.magnitude),
            // A normal *day* is a few typical purchases, not one.
            typicalMinorUnits: max(Int64(clamping: ledger.typicalSpend.minorUnits.magnitude) * 3, 1)
        )

        return VStack(spacing: 2) {
            Text("Spent today")
                .font(.caption)
                .foregroundStyle(.secondary)
            AmountDisplay(money: spent, weight: weight, isExpense: true)
                .scaleEffect(0.62, anchor: .center)
                .frame(height: 46)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

#Preview {
    RootView()
}
