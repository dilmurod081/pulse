import PulseCore
import SwiftUI

/// One entry in the feed.
///
/// The row is deliberately amount-led. Most finance apps put the merchant first and the number last,
/// which reads as a receipt; Pulse puts the number where the eye lands first, because the point is to
/// notice what you spent, not to catalogue where.
public struct LedgerRow: View {

    private let entry: LedgerEntry
    private let weight: Pulse.Weight
    private let locale: Locale

    public init(entry: LedgerEntry, weight: Pulse.Weight, locale: Locale = .autoupdatingCurrent) {
        self.entry = entry
        self.weight = weight
        self.locale = locale
    }

    public var body: some View {
        let isExpense = entry.kind == .expense
        let tint = Pulse.Palette.amount(weight: weight, isExpense: isExpense)

        HStack(spacing: 14) {
            // The category mark. Its size tracks weight too, so a heavy row reads as heavy even
            // before the number is parsed.
            ZStack {
                Circle()
                    .fill(tint.opacity(0.14))
                    .frame(width: 40 + weight.normalized * 8, height: 40 + weight.normalized * 8)
                Image(systemName: entry.category.symbolName)
                    .font(.system(size: 16 + weight.normalized * 3, weight: .medium))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.merchant ?? entry.category.englishName)
                    .font(Pulse.Typography.rowTitle)
                    .lineLimit(1)

                if let detail = detailText {
                    Text(detail)
                        .font(Pulse.Typography.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(
                    MoneyFormatter(locale: locale).string(
                        from: entry.amount, sign: isExpense ? .never : .always
                    )
                )
                .font(Pulse.Typography.amountRow)
                .foregroundStyle(tint)

                // Only shown when the entry was in a foreign currency: the base-currency figure is
                // what the totals use, and hiding it would make the arithmetic look wrong.
                if entry.amount.currency != entry.baseAmount.currency {
                    Text(MoneyFormatter(locale: locale).string(from: entry.baseAmount, sign: .never))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    /// The user's own words, when there were any — otherwise the note or the category.
    ///
    /// Showing the original utterance matters: it is how someone spots a mis-parse, and how they
    /// learn what phrasing the app follows.
    private var detailText: String? {
        if let raw = entry.rawInput, !raw.isEmpty { return raw }
        if let note = entry.note, !note.isEmpty { return note }
        return entry.merchant == nil ? nil : entry.category.englishName
    }
}

/// The feed: entries grouped by day, newest first, with a day total on each header.
public struct SpendingFeed: View {

    private let entries: [LedgerEntry]
    private let baseCurrency: Currency
    private let typicalSpend: Money
    private let locale: Locale

    public init(
        entries: [LedgerEntry],
        baseCurrency: Currency = .uzs,
        typicalSpend: Money,
        locale: Locale = .autoupdatingCurrent
    ) {
        self.entries = entries
        self.baseCurrency = baseCurrency
        self.typicalSpend = typicalSpend
        self.locale = locale
    }

    public var body: some View {
        List {
            ForEach(days, id: \.day) { group in
                Section {
                    ForEach(group.entries) { entry in
                        LedgerRow(entry: entry, weight: weight(for: entry), locale: locale)
                            // Rows further down the screen recede slightly, so the newest entry —
                            // the one you just made — reads as the front of a stack.
                            .scrollTransition(.animated(.easeOut)) { view, phase in
                                view
                                    .opacity(phase.isIdentity ? 1 : 0.55)
                                    .scaleEffect(phase.isIdentity ? 1 : 0.96)
                            }
                    }
                } header: {
                    DayHeader(
                        day: group.day,
                        total: group.entries.totalSpent(in: baseCurrency),
                        locale: locale
                    )
                }
            }
        }
        .listStyle(.plain)
        .animation(Pulse.Motion.snap, value: entries.count)
        .overlay {
            if entries.isEmpty { EmptyFeed() }
        }
    }

    private struct DayGroup {
        let day: Date
        let entries: [LedgerEntry]
    }

    private var days: [DayGroup] {
        let calendar = Calendar.autoupdatingCurrent
        let grouped = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { day in
            DayGroup(day: day, entries: grouped[day]!.sorted { $0.createdAt > $1.createdAt })
        }
    }

    /// Weight is computed against the user's own typical spend, so the feed's visual rhythm reflects
    /// their life rather than an absolute scale.
    private func weight(for entry: LedgerEntry) -> Pulse.Weight {
        Pulse.Weight(
            amountMinorUnits: Int64(clamping: entry.baseAmount.minorUnits.magnitude),
            typicalMinorUnits: max(Int64(clamping: typicalSpend.minorUnits.magnitude), 1)
        )
    }
}

struct DayHeader: View {
    let day: Date
    let total: Money
    let locale: Locale

    var body: some View {
        HStack {
            Text(dayLabel)
                .font(Pulse.Typography.sectionHeader)
            Spacer()
            Text(MoneyFormatter(locale: locale).string(from: total, sign: .never))
                .font(.footnote.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
        .textCase(nil)
    }

    private var dayLabel: String {
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }
}

struct EmptyFeed: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 40, weight: .thin))
                .foregroundStyle(.tertiary)
            Text("Nothing yet")
                .font(.headline)
            Text("Say or type what you spent —\nin Uzbek, Russian, or English.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
