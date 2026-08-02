import Foundation
import PulseCore

/// A question about money, understood well enough to answer from the ledger.
///
/// This is deliberately *not* the fine-tuned model's job. That model is trained to extract a
/// transaction and nothing else — ask it a question and it returns a transaction-shaped answer. And an
/// assistant that invents figures about someone's money is worse than no assistant, so every number
/// here is computed from the stored entries and is exactly right by construction. The language layer
/// only has to work out **which** number is being asked for.
public struct SpendingQuery: Hashable, Sendable {

    public enum Subject: Hashable, Sendable {
        /// "how much did I spend" — total outgoing.
        case spending
        /// "how much did I earn"
        case income
        /// "what's left" — income minus spending.
        case balance
        /// "what do I spend most on"
        case topCategories
        /// "what was my biggest expense"
        case largest
        /// "how many times did I …"
        case count
    }

    public enum Period: Hashable, Sendable {
        case today
        case yesterday
        case thisWeek
        case thisMonth
        case lastMonth
        case allTime

        public var label: String {
            switch self {
            case .today: "today"
            case .yesterday: "yesterday"
            case .thisWeek: "this week"
            case .thisMonth: "this month"
            case .lastMonth: "last month"
            case .allTime: "in total"
            }
        }

        /// The half-open date range this period covers.
        public func range(now: Date, calendar: Calendar = .autoupdatingCurrent) -> Range<Date> {
            let startOfToday = calendar.startOfDay(for: now)
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now

            switch self {
            case .today:
                return startOfToday..<tomorrow
            case .yesterday:
                let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
                return yesterday..<startOfToday
            case .thisWeek:
                let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? startOfToday
                return start..<tomorrow
            case .thisMonth:
                let start = calendar.dateInterval(of: .month, for: now)?.start ?? startOfToday
                return start..<tomorrow
            case .lastMonth:
                let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? startOfToday
                let start = calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
                return start..<thisMonth
            case .allTime:
                return Date.distantPast..<tomorrow
            }
        }
    }

    public var subject: Subject
    public var period: Period
    /// Narrowed to one category when the question named one.
    public var category: TransactionCategory?

    public init(subject: Subject, period: Period, category: TransactionCategory? = nil) {
        self.subject = subject
        self.period = period
        self.category = category
    }
}

extension ExpenseParser {

    /// Read a question, or return `nil` if this is not one.
    ///
    /// Runs only after ``parse(_:)`` has already decided the utterance is not a transaction, so it can
    /// afford to be liberal about what counts as a question.
    public func parseQuery(_ text: String) -> SpendingQuery? {
        let normalized = TextNormalizer().normalize(text)
        let tokens = Set(normalized.tokens + TextNormalizer.tokenize(normalized.transliterated))
        guard !tokens.isEmpty else { return nil }

        let subject = Self.subject(in: tokens)
        let hasQuestionWord =
            !tokens.isDisjoint(with: lexiconQueryMarkers)
            || !tokens.isDisjoint(with: Self.builtInQuestionWords)
            || text.contains("?")

        // "biggest expense" and "where does my money go" read as questions without an interrogative.
        guard hasQuestionWord || subject == .topCategories || subject == .largest else { return nil }

        return SpendingQuery(
            subject: subject,
            period: Self.period(in: tokens),
            category: category(in: normalized)
        )
    }

    private var lexiconQueryMarkers: Set<String> { mergedLexicon.queryMarkers }

    private static func subject(in tokens: Set<String>) -> SpendingQuery.Subject {
        if !tokens.isDisjoint(with: ["balance", "qoldi", "qoldiq", "остаток", "осталось", "баланс", "left"]) {
            return .balance
        }
        if !tokens.isDisjoint(with: ["biggest", "largest", "most", "eng", "katta", "самая", "самый", "крупная"]) {
            return .largest
        }
        if !tokens.isDisjoint(with: ["earn", "earned", "income", "zarplata", "maosh", "заработал", "доход"]) {
            return .income
        }
        if !tokens.isDisjoint(with: ["where", "qayerga", "nimaga", "куда", "на что", "top", "breakdown"]) {
            return .topCategories
        }
        if !tokens.isDisjoint(with: ["many", "times", "necha", "nechta", "сколько раз"]) {
            return .count
        }
        return .spending
    }

    private static func period(in tokens: Set<String>) -> SpendingQuery.Period {
        if !tokens.isDisjoint(with: ["today", "bugun", "бугун", "сегодня"]) { return .today }
        if !tokens.isDisjoint(with: ["yesterday", "kecha", "кеча", "вчера"]) { return .yesterday }
        if !tokens.isDisjoint(with: ["week", "hafta", "ҳафта", "неделю", "неделе", "неделя"]) { return .thisWeek }
        if !tokens.isDisjoint(with: ["month", "oy", "ой", "месяц", "месяце"]) { return .thisMonth }
        return .thisMonth
    }

    private static let builtInQuestionWords: Set<String> = [
        "qancha", "qanchaga", "necha", "nechta", "qayerga", "qayerda", "nimaga",
        "сколько", "куда", "где", "какой", "покажи",
        "how", "what", "where", "show", "much",
    ]
}
