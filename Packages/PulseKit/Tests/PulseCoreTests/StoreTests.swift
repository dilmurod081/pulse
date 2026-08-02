import Foundation
import Testing

@testable import PulseCore

@Suite("LedgerStore")
@MainActor
struct StoreTests {

    private func makeStore() -> LedgerStore { LedgerStore(inMemory: true) }

    private func entry(
        _ major: Int64,
        currency: Currency = .uzs,
        rate: Decimal? = nil,
        kind: TransactionKind = .expense,
        category: TransactionCategory = .dining,
        daysAgo: Int = 0
    ) -> LedgerEntry {
        LedgerEntry(
            kind: kind,
            amount: Money(major: major, currency: currency),
            baseCurrency: .uzs,
            rate: rate,
            category: category,
            merchant: "Evos",
            note: "obed",
            date: Date(timeIntervalSince1970: 1_785_000_000 - Double(daysAgo) * 86_400),
            source: .voice,
            rawInput: "obedga 45 ming"
        )
    }

    @Test("An entry survives a round trip with every field intact")
    func roundTrip() throws {
        let store = makeStore()
        let original = entry(10, currency: .usd, rate: Decimal(12_800), category: .clothing)
        store.insert(original)

        let loaded = try #require(store.allEntries().first)
        #expect(loaded.id == original.id)
        #expect(loaded.amount == original.amount)
        #expect(loaded.baseAmount == original.baseAmount)
        // The frozen rate is the whole reason history stays stable; losing it would be silent.
        #expect(loaded.fxRate == Decimal(12_800))
        #expect(loaded.category == .clothing)
        #expect(loaded.merchant == "Evos")
        #expect(loaded.note == "obed")
        #expect(loaded.source == .voice)
        #expect(loaded.rawInput == "obedga 45 ming")
        #expect(loaded.date == original.date)
    }

    @Test("Amounts stay exact across storage")
    func amountsExact() throws {
        let store = makeStore()
        store.insert(entry(45_000))
        let loaded = try #require(store.allEntries().first)
        // Integer minor units in, integer minor units out — no float ever touches the path.
        #expect(loaded.amount.minorUnits == 4_500_000)
        #expect(loaded.amount.decimalMajor == Decimal(45_000))
    }

    @Test("Entries come back newest first")
    func ordering() {
        let store = makeStore()
        store.insert(entry(100, daysAgo: 3))
        store.insert(entry(200, daysAgo: 1))
        store.insert(entry(300, daysAgo: 7))

        let dates = store.allEntries().map(\.date)
        #expect(dates == dates.sorted(by: >))
    }

    @Test("Deleting removes exactly one entry")
    func delete() {
        let store = makeStore()
        let keep = entry(100)
        let remove = entry(200)
        store.insert(keep)
        store.insert(remove)

        store.delete(id: remove.id)
        let remaining = store.allEntries()
        #expect(remaining.count == 1)
        #expect(remaining.first?.id == keep.id)
    }

    @Test("Deleting an id that is not there is harmless")
    func deleteMissing() {
        let store = makeStore()
        store.insert(entry(100))
        store.delete(id: UUID())
        #expect(store.allEntries().count == 1)
    }

    @Test("Re-inserting the same entry does not duplicate it")
    func idIsUnique() {
        let store = makeStore()
        let one = entry(100)
        store.insert(one)
        store.insert(one)
        // The id is the domain identity; a retried save must not produce two rows.
        #expect(store.allEntries().count == 1)
    }

    @Test("Aggregates computed over stored entries match the originals")
    func aggregatesSurvive() {
        let store = makeStore()
        store.insert(entry(45_000, category: .dining))
        store.insert(entry(25_000, category: .transport))
        store.insert(entry(8_000_000, kind: .income, category: .salary))

        let loaded = store.allEntries()
        #expect(loaded.totalSpent(in: .uzs) == Money(major: 70_000, currency: .uzs))
        #expect(loaded.totalEarned(in: .uzs) == Money(major: 8_000_000, currency: .uzs))
        #expect(loaded.net(in: .uzs) == Money(major: 7_930_000, currency: .uzs))
    }

    @Test("An empty store is empty, not an error")
    func empty() {
        #expect(makeStore().allEntries().isEmpty)
    }

    @Test("deleteAll clears everything")
    func clear() {
        let store = makeStore()
        store.insert(entry(100))
        store.insert(entry(200))
        store.deleteAll()
        #expect(store.allEntries().isEmpty)
    }
}
