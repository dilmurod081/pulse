import Foundation
import PulseCore
import Testing

@testable import PulseParse

/// Measures the deterministic parser against the gold corpus.
///
/// These are not pass/fail unit tests so much as a standing benchmark. The deterministic layer is
/// explicitly *not* expected to handle everything — the long tail is the fine-tuned model's job — so the
/// thresholds here are floors that guard against regression, not targets. The printed report is the
/// point: it shows exactly which phenomena are still unhandled, which is what drives the next fix.
@Suite("Corpus evaluation", .enabled(if: TestData.real != nil && !TestData.corpus.isEmpty))
struct CorpusEvaluationTests {

    private struct Tally {
        var attempted = 0
        var correct = 0
        var rate: Double { attempted == 0 ? 1 : Double(correct) / Double(attempted) }
        var summary: String {
            "\(correct)/\(attempted) (\(Int((rate * 100).rounded()))%)"
        }
        mutating func record(_ ok: Bool) {
            attempted += 1
            if ok { correct += 1 }
        }
    }

    @Test("Deterministic parser benchmark")
    func benchmark() throws {
        let lexicon = try #require(TestData.real)
        let parser = ExpenseParser(lexicon: lexicon)

        var amount = Tally()
        var category = Tally()
        var kind = Tally()
        var currency = Tally()
        var date = Tally()
        var rejection = Tally()

        var byDifficulty: [String: Tally] = [:]
        var failures: [String] = []

        for testCase in TestData.corpus {
            let reading = parser.analyze(testCase.text)
            let got = reading.parsed
            let want = testCase.expected

            // The corpus marks non-transactions — questions, app commands, future intentions — with
            // very low confidence, but still fills `category` with the "other" placeholder. Scoring
            // those field-by-field would punish the parser for correctly declining to categorise a
            // question it already rejected. They are scored only on whether they were rejected.
            guard want.confidence >= 0.25 else {
                rejection.record(got.confidence < 0.35)
                if got.confidence >= 0.35, failures.count < 30 {
                    failures.append(
                        "  NOT-A-TRANSACTION accepted: \"\(testCase.text)\" "
                            + "conf=\(String(format: "%.2f", got.confidence))"
                    )
                }
                continue
            }

            // Amount: only scored where the corpus states one.
            var amountOK = true
            if let expected = want.amount {
                amountOK = got.amount == expected
                amount.record(amountOK)
            } else if got.amount != nil {
                // Inventing an amount that was never said is the worst failure mode here.
                amountOK = false
                amount.record(false)
            }

            var categoryOK = true
            if let expected = want.category {
                categoryOK = got.category == expected
                category.record(categoryOK)
            }

            kind.record(got.kind == want.kind)

            if let expected = want.currency {
                currency.record(got.currency == expected)
            } else if got.currency != nil {
                currency.record(false)
            }

            if let expected = want.date {
                date.record(got.date == expected)
            }

            let overallOK = amountOK && categoryOK
            byDifficulty[testCase.difficulty ?? "unknown", default: Tally()].record(overallOK)

            if !overallOK, failures.count < 30 {
                failures.append(
                    """
                      "\(testCase.text)"
                        want: amount=\(want.amount.map(String.init(describing:)) ?? "nil") \
                    category=\(want.category?.rawValue ?? "nil") kind=\(want.kind.rawValue)
                        got:  amount=\(got.amount.map(String.init(describing:)) ?? "nil") \
                    category=\(got.category?.rawValue ?? "nil") kind=\(got.kind.rawValue) \
                    conf=\(String(format: "%.2f", got.confidence))
                    """
                )
            }
        }

        let report = """

            ┌─ Deterministic parser vs gold corpus (\(TestData.corpus.count) utterances)
            │  amount      \(amount.summary)
            │  category    \(category.summary)
            │  kind        \(kind.summary)
            │  currency    \(currency.summary)
            │  date        \(date.summary)
            │  rejects non-transactions  \(rejection.summary)
            ├─ amount+category correct, by difficulty
            \(byDifficulty.sorted { $0.key < $1.key }.map { "│  \($0.key.padded(to: 10)) \($0.value.summary)" }.joined(separator: "\n"))
            └─ sample failures
            \(failures.joined(separator: "\n"))

            """
        print(report)

        // Floors, not targets. The model layer covers the rest.
        #expect(amount.rate >= 0.70, "amount extraction regressed: \(amount.summary)\n\(report)")
        #expect(kind.rate >= 0.80, "income/expense direction regressed: \(kind.summary)")
        #expect(category.rate >= 0.55, "category assignment regressed: \(category.summary)")
    }
}

extension String {
    fileprivate func padded(to width: Int) -> String {
        count >= width ? self : self + String(repeating: " ", count: width - count)
    }
}

/// The deterministic parser measured on **exactly** the rows the model is evaluated on.
///
/// Without this the two numbers are not comparable: the parser benchmark above covers the whole gold
/// corpus, while the model can only be scored on the held-out third. Deciding whether the model earns
/// its place on the phone requires both measured on the same rows.
@Suite("Held-out comparison", .enabled(if: TestData.real != nil && !TestData.heldOutGold.isEmpty))
struct HeldOutComparisonTests {

    @Test("Parser on the held-out set")
    func parserOnHeldOut() throws {
        let parser = ExpenseParser(lexicon: try #require(TestData.real))

        var amount = (n: 0, ok: 0)
        var category = (n: 0, ok: 0)
        var kind = (n: 0, ok: 0)
        var date = (n: 0, ok: 0)
        var currency = (n: 0, ok: 0)
        var rejects = (n: 0, ok: 0)
        var allFields = (n: 0, ok: 0)

        for testCase in TestData.heldOutGold {
            let got = parser.analyze(testCase.text).parsed
            let want = testCase.expected

            guard want.confidence >= 0.25 else {
                rejects.n += 1
                if got.confidence < 0.35 { rejects.ok += 1 }
                continue
            }

            var rowOK = true
            if let expected = want.amount {
                amount.n += 1
                if got.amount == expected { amount.ok += 1 } else { rowOK = false }
            }
            if let expected = want.category {
                category.n += 1
                if got.category == expected { category.ok += 1 } else { rowOK = false }
            }
            kind.n += 1
            if got.kind == want.kind { kind.ok += 1 } else { rowOK = false }
            if let expected = want.date {
                date.n += 1
                if got.date == expected { date.ok += 1 } else { rowOK = false }
            }
            if let expected = want.currency {
                currency.n += 1
                if got.currency == expected { currency.ok += 1 } else { rowOK = false }
            }
            allFields.n += 1
            if rowOK { allFields.ok += 1 }
        }

        func pct(_ p: (n: Int, ok: Int)) -> String {
            p.n == 0 ? "  n/a" : "\(p.ok)/\(p.n) (\(Int((Double(p.ok) / Double(p.n) * 100).rounded()))%)"
        }

        print("""

            ┌─ Deterministic parser on the SAME held-out rows the model sees (\(TestData.heldOutGold.count))
            │  kind        \(pct(kind))
            │  amount      \(pct(amount))
            │  currency    \(pct(currency))
            │  category    \(pct(category))
            │  date        \(pct(date))
            │  all fields  \(pct(allFields))
            │  rejects     \(pct(rejects))
            └─ compare against ml/scripts/evaluate_model.py on the same file

            """)

        #expect(amount.n > 0)
    }
}

/// Does the model succeed where the parser fails?
///
/// This is the decisive question for the whole layered design. If the model is only right on rows the
/// parser already gets right, it is dead weight on the phone — 400 MB and 600 ms buying nothing. It
/// earns its place only through *complementarity*: rows the parser cannot settle and the model can.
///
/// Reads predictions dumped by `ml/scripts/evaluate_model.py --dump`, so the comparison runs against
/// exactly the same rows and the same model output the Python evaluator scored.
@Suite(
    "Model complementarity",
    .enabled(if: TestData.real != nil && !TestData.modelPredictions.isEmpty)
)
struct ComplementarityTests {

    @Test("Where the parser fails, does the model succeed?")
    func complementarity() throws {
        let parser = ExpenseParser(lexicon: try #require(TestData.real))
        let predictions = TestData.modelPredictions

        var parserOnly = 0
        var modelOnly = 0
        var both = 0
        var neither = 0
        var rescued: [String] = []
        var lost: [String] = []

        for testCase in TestData.heldOutGold {
            guard let predicted = predictions[testCase.text] else { continue }
            let want = testCase.expected
            // Only rows that assert a transaction are scored on fields.
            guard want.confidence >= 0.25, want.amount != nil || want.category != nil else { continue }

            let parsed = parser.analyze(testCase.text).parsed
            let parserOK = matches(parsed, want)
            let modelOK = predicted.map { matches($0, want) } ?? false

            switch (parserOK, modelOK) {
            case (true, true): both += 1
            case (true, false):
                parserOnly += 1
                if lost.count < 8 { lost.append("  \(testCase.text)") }
            case (false, true):
                modelOnly += 1
                if rescued.count < 8 { rescued.append("  \(testCase.text)") }
            case (false, false): neither += 1
            }
        }

        let total = both + parserOnly + modelOnly + neither
        let parserAlone = both + parserOnly
        let oracle = both + parserOnly + modelOnly

        print("""

            ┌─ Complementarity on \(total) held-out transaction rows
            │  both correct          \(both)
            │  parser only           \(parserOnly)
            │  model only (RESCUED)  \(modelOnly)
            │  neither               \(neither)
            ├─ what this means
            │  parser alone          \(parserAlone)/\(total) (\(pct(parserAlone, total))%)
            │  best possible pairing \(oracle)/\(total) (\(pct(oracle, total))%)
            │  headroom the model adds  +\(pct(modelOnly, total)) points
            ├─ rescued by the model
            \(rescued.isEmpty ? "  (none)" : rescued.joined(separator: "\n"))
            ├─ the model would break if trusted
            \(lost.isEmpty ? "  (none)" : lost.joined(separator: "\n"))
            └─

            """)

        #expect(total > 0)
    }

    private func pct(_ n: Int, _ d: Int) -> Int {
        d == 0 ? 0 : Int((Double(n) / Double(d) * 100).rounded())
    }

    /// A row counts as correct only when amount *and* category *and* direction are all right — the
    /// three the user would have to fix by hand.
    private func matches(_ got: ParsedTransaction, _ want: ParsedTransaction) -> Bool {
        if let expected = want.amount, got.amount != expected { return false }
        if let expected = want.category, got.category != expected { return false }
        return got.kind == want.kind
    }
}
