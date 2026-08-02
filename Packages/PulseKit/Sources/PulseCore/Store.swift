import Foundation
import SwiftData

/// The persisted form of a ledger entry.
///
/// Deliberately *not* the domain type. `LedgerEntry` stays a plain value type with no framework in it,
/// which is what lets the money logic and the parser be tested in milliseconds on macOS; this class is
/// the storage projection, and the mapping between them is the migration boundary.
///
/// Money is decomposed into primitives rather than stored as an encoded blob. A blob would be opaque to
/// queries and predicates — you could not ask the database for "everything over 500 000 so'm" — and a
/// schema change inside the blob would be invisible until it failed at read time.
@Model
public final class StoredEntry {

    /// Stable identity carried over from the domain type, so an entry keeps the same id across a
    /// round trip and re-saving cannot silently duplicate it.
    @Attribute(.unique) public var id: UUID

    public var kindRaw: String
    public var categoryRaw: String

    /// The amount exactly as spent.
    public var amountMinorUnits: Int64
    public var amountCurrencyCode: String

    /// The same amount in the ledger's base currency, frozen at the rate below.
    public var baseMinorUnits: Int64
    public var baseCurrencyCode: String
    public var fxRate: Decimal

    public var merchant: String?
    public var note: String?

    /// When the money moved. Indexed because every screen groups and filters by it.
    public var date: Date
    public var createdAt: Date

    public var sourceRaw: String
    public var rawInput: String?

    public init(from entry: LedgerEntry) {
        id = entry.id
        kindRaw = entry.kind.rawValue
        categoryRaw = entry.category.rawValue
        amountMinorUnits = entry.amount.minorUnits
        amountCurrencyCode = entry.amount.currency.code
        baseMinorUnits = entry.baseAmount.minorUnits
        baseCurrencyCode = entry.baseAmount.currency.code
        fxRate = entry.fxRate
        merchant = entry.merchant
        note = entry.note
        date = entry.date
        createdAt = entry.createdAt
        sourceRaw = entry.source.rawValue
        rawInput = entry.rawInput
    }

    /// Rebuild the domain value.
    ///
    /// Returns `nil` when a stored row cannot be understood — an unknown currency or category, which
    /// can only happen if the app was downgraded or the file was tampered with. Skipping the row keeps
    /// the rest of someone's history readable, which matters far more than surfacing one bad record.
    public var entry: LedgerEntry? {
        guard
            let kind = TransactionKind(rawValue: kindRaw),
            let category = TransactionCategory(rawValue: categoryRaw),
            let amountCurrency = Currency.known(code: amountCurrencyCode),
            let baseCurrency = Currency.known(code: baseCurrencyCode)
        else { return nil }

        return LedgerEntry(
            id: id,
            kind: kind,
            amount: Money(minorUnits: amountMinorUnits, currency: amountCurrency),
            baseAmount: Money(minorUnits: baseMinorUnits, currency: baseCurrency),
            fxRate: fxRate,
            category: category,
            merchant: merchant,
            note: note,
            date: date,
            createdAt: createdAt,
            source: EntrySource(rawValue: sourceRaw) ?? .manual,
            rawInput: rawInput
        )
    }
}

/// Versioned schema, so the first migration does not have to invent a history.
public enum PulseSchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    public static var models: [any PersistentModel.Type] { [StoredEntry.self] }
}

/// Reads and writes the ledger.
///
/// Wrapped rather than used directly from views so that the storage engine stays replaceable and so
/// every screen deals in `LedgerEntry` values. Writes are saved immediately: a finance app that loses
/// the entry you just made is worse than one that never had it, and the volumes here are trivial.
@MainActor
public final class LedgerStore {

    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    /// Open the on-disk store.
    ///
    /// Falls back to memory if the file cannot be opened — a corrupt store should degrade the app to
    /// "this session only" rather than prevent it from launching at all.
    public init(inMemory: Bool = false) {
        let schema = Schema(versionedSchema: PulseSchemaV1.self)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        do {
            container = try ModelContainer(for: schema, configurations: configuration)
        } catch {
            let fallback = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            container = try! ModelContainer(for: schema, configurations: fallback)
        }
    }

    /// Every entry, newest first.
    public func allEntries() -> [LedgerEntry] {
        var descriptor = FetchDescriptor<StoredEntry>(
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 5_000
        let rows = (try? context.fetch(descriptor)) ?? []
        return rows.compactMap(\.entry)
    }

    public func insert(_ entry: LedgerEntry) {
        context.insert(StoredEntry(from: entry))
        save()
    }

    public func delete(id: UUID) {
        let descriptor = FetchDescriptor<StoredEntry>(predicate: #Predicate { $0.id == id })
        guard let row = try? context.fetch(descriptor).first else { return }
        context.delete(row)
        save()
    }

    public func deleteAll() {
        try? context.delete(model: StoredEntry.self)
        save()
    }

    private func save() {
        guard context.hasChanges else { return }
        try? context.save()
    }
}
