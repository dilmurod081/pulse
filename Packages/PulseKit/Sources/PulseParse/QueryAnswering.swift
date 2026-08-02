import Foundation
import PulseCore

/// Answers a ``SpendingQuery`` from the ledger.
///
/// Pure arithmetic over the entries. The language layer decided *which* number was wanted; this
/// decides what that number is, and it is right by construction.
public struct SpendingAnswerer: Sendable {

    private let baseCurrency: Currency
    private let locale: Locale

    public init(baseCurrency: Currency = .uzs, locale: Locale = .autoupdatingCurrent) {
        self.baseCurrency = baseCurrency
        self.locale = locale
    }

    public func answer(
        _ query: SpendingQuery,
        entries: [LedgerEntry],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> SpendingAnswer {
        let window = entries.inRange(query.period.range(now: now, calendar: calendar))
        let scoped = query.category.map { category in
            window.filter { $0.category == category }
        } ?? window

        let formatter = MoneyFormatter(locale: locale)
        let subjectLabel = query.category?.englishName.lowercased()

        switch query.subject {
        case .spending:
            let total = scoped.totalSpent(in: baseCurrency)
            guard !scoped.isEmpty else {
                return SpendingAnswer(
                    amount: nil,
                    headline: "Nothing recorded \(query.period.label)"
                        + (subjectLabel.map { " for \($0)" } ?? "") + "."
                )
            }
            let on = subjectLabel.map { " on \($0)" } ?? ""
            return SpendingAnswer(
                amount: total,
                headline: "You spent \(formatter.string(from: total, sign: .never))\(on) \(query.period.label).",
                details: breakdown(of: scoped, total: total),
                supporting: scoped.sorted { $0.baseAmount > $1.baseAmount }
            )

        case .income:
            let total = scoped.totalEarned(in: baseCurrency)
            guard total.isPositive else {
                return SpendingAnswer(amount: nil, headline: "No income recorded \(query.period.label).")
            }
            return SpendingAnswer(
                amount: total,
                headline: "You received \(formatter.string(from: total, sign: .never)) \(query.period.label).",
                supporting: scoped.filter { $0.kind == .income }
            )

        case .balance:
            let net = scoped.net(in: baseCurrency)
            let spent = scoped.totalSpent(in: baseCurrency)
            let earned = scoped.totalEarned(in: baseCurrency)
            return SpendingAnswer(
                amount: net,
                headline: net.isNegative
                    ? "You're down \(formatter.string(from: net.magnitude, sign: .never)) \(query.period.label)."
                    : "You're up \(formatter.string(from: net, sign: .never)) \(query.period.label).",
                details: [
                    .init(
                        label: "In", amount: earned,
                        share: shareOf(earned, max(earned, spent)), symbolName: "arrow.up.circle.fill"
                    ),
                    .init(
                        label: "Out", amount: spent,
                        share: shareOf(spent, max(earned, spent)), symbolName: "arrow.down.circle.fill"
                    ),
                ]
            )

        case .topCategories:
            let byCategory = scoped.spendByCategory(in: baseCurrency)
            guard let biggest = byCategory.first else {
                return SpendingAnswer(amount: nil, headline: "Nothing recorded \(query.period.label).")
            }
            let total = scoped.totalSpent(in: baseCurrency)
            return SpendingAnswer(
                amount: total,
                headline:
                    "Most of it went on \(biggest.category.englishName.lowercased()) — "
                    + "\(formatter.string(from: biggest.total, sign: .never)) \(query.period.label).",
                details: breakdown(of: scoped, total: total)
            )

        case .largest:
            guard
                let biggest = scoped.filter({ $0.kind == .expense })
                    .max(by: { $0.baseAmount < $1.baseAmount })
            else {
                return SpendingAnswer(amount: nil, headline: "Nothing recorded \(query.period.label).")
            }
            let what = biggest.merchant ?? biggest.category.englishName.lowercased()
            return SpendingAnswer(
                amount: biggest.baseAmount,
                headline:
                    "Your biggest was \(formatter.string(from: biggest.amount, sign: .never)) on \(what).",
                supporting: [biggest]
            )

        case .count:
            let expenses = scoped.filter { $0.kind == .expense }
            let noun = subjectLabel.map { " on \($0)" } ?? ""
            return SpendingAnswer(
                amount: expenses.totalSpent(in: baseCurrency),
                headline: expenses.isEmpty
                    ? "No entries \(query.period.label)."
                    : "\(expenses.count) \(expenses.count == 1 ? "time" : "times")\(noun) \(query.period.label).",
                supporting: expenses
            )
        }
    }

    /// Per-category totals, largest first, capped at what fits on screen.
    private func breakdown(of entries: [LedgerEntry], total: Money) -> [SpendingAnswer.Detail] {
        entries.spendByCategory(in: baseCurrency).prefix(5).map { row in
            .init(
                label: row.category.englishName,
                amount: row.total,
                share: shareOf(row.total, total),
                symbolName: row.category.symbolName
            )
        }
    }

    private func shareOf(_ part: Money, _ whole: Money) -> Double {
        guard whole.minorUnits > 0 else { return 0 }
        return min(1, Double(part.minorUnits.magnitude) / Double(whole.minorUnits.magnitude))
    }
}
