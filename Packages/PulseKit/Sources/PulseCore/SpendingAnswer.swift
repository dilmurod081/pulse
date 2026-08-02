import Foundation

/// An answer computed from the ledger.
///
/// Every figure in here is arithmetic over stored entries. Nothing is generated, estimated or
/// recalled, because an assistant that is confidently wrong about someone's money is worse than one
/// that says "no data" — and unlike a model, arithmetic cannot hallucinate.
public struct SpendingAnswer: Sendable {
    /// The headline figure, when there is one.
    public let amount: Money?
    /// One sentence stating the result.
    public let headline: String
    /// Supporting lines: a category breakdown, the entry that dominated, and so on.
    public let details: [Detail]
    /// The entries the answer was computed from, so the UI can show its working.
    public let supporting: [LedgerEntry]

    public struct Detail: Sendable, Identifiable {
        public let id = UUID()
        public let label: String
        public let amount: Money
        /// 0…1, this line's share of the total — drives the bar width.
        public let share: Double
        public let symbolName: String

        public init(label: String, amount: Money, share: Double, symbolName: String) {
            self.label = label
            self.amount = amount
            self.share = share
            self.symbolName = symbolName
        }
    }

    public init(
        amount: Money?,
        headline: String,
        details: [Detail] = [],
        supporting: [LedgerEntry] = []
    ) {
        self.amount = amount
        self.headline = headline
        self.details = details
        self.supporting = supporting
    }
}

extension Sequence where Element == LedgerEntry {

    /// Entries falling inside a date range.
    public func inRange(_ range: Range<Date>) -> [LedgerEntry] {
        filter { range.contains($0.date) }
    }
}
