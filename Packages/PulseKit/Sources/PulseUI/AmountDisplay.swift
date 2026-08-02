import PulseCore
import SwiftUI

/// The amount, rendered so its size is felt before it is read.
///
/// Everything about this view scales with ``Pulse/Weight``: point size, stroke weight, colour depth,
/// and how hard it recoils when committed. That is the whole idea — a 5 000 so'm coffee and a
/// 5 000 000 so'm rent should not produce the same shape on screen, because they do not produce the
/// same event in your life.
///
/// Digits roll rather than cut. A number that changes instantly reads as a label being replaced; a
/// number that *moves* reads as a quantity changing, which is what it is.
public struct AmountDisplay: View {

    private let money: Money
    private let weight: Pulse.Weight
    private let isExpense: Bool
    private let locale: Locale

    /// Set briefly at the moment of commit to trigger the recoil.
    @State private var recoil = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        money: Money,
        weight: Pulse.Weight,
        isExpense: Bool,
        locale: Locale = .autoupdatingCurrent
    ) {
        self.money = money
        self.weight = weight
        self.isExpense = isExpense
        self.locale = locale
    }

    public var body: some View {
        let formatter = MoneyFormatter(locale: locale)
        let digits = formatter.string(from: money, style: .plain, sign: .never)

        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if isExpense {
                // A true minus sign, and only on the way out. Income needs no ornament.
                Text(verbatim: "\u{2212}")
                    .font(Pulse.Typography.amountDisplay(weight: weight))
                    .foregroundStyle(color.opacity(0.55))
            }

            Text(verbatim: digits)
                .font(Pulse.Typography.amountDisplay(weight: weight))
                .foregroundStyle(color)
                .contentTransition(.numericText(value: Double(money.minorUnits)))
                .monospacedDigit()

            Text(verbatim: money.currency.symbol)
                .font(.system(size: 20, weight: .medium, design: .rounded))
                .foregroundStyle(color.opacity(0.65))
                .baselineOffset(2)
        }
        .scaleEffect(recoil ? 1 - 0.045 * weight.normalized : 1, anchor: .center)
        .offset(y: recoil ? 5 * weight.normalized : 0)
        .animation(reduceMotion ? nil : Pulse.Motion.recoil, value: recoil)
        .animation(reduceMotion ? nil : Pulse.Motion.readout, value: money.minorUnits)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isExpense
                ? Text("Spending \(formatter.string(from: money, sign: .never))")
                : Text("Income \(formatter.string(from: money, sign: .never))")
        )
    }

    private var color: Color {
        Pulse.Palette.amount(weight: weight, isExpense: isExpense)
    }

    /// Play the commit recoil: the number takes the hit, then springs back.
    ///
    /// Paired with the haptic of the same weight, this is the moment the app exists for — the
    /// substitute for the friction a card removed.
    @MainActor
    public func impact() async {
        guard !reduceMotion else { return }
        recoil = true
        try? await Task.sleep(for: .milliseconds(110))
        recoil = false
    }
}

/// Drives the recoil from outside, so a parent can commit and animate in one call.
public struct AmountImpact: ViewModifier {
    @Binding var trigger: Int
    let weight: Pulse.Weight
    @State private var compressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public func body(content: Content) -> some View {
        content
            .scaleEffect(compressed ? 1 - 0.05 * weight.normalized : 1)
            .offset(y: compressed ? 6 * weight.normalized : 0)
            .animation(reduceMotion ? nil : Pulse.Motion.recoil, value: compressed)
            .task(id: trigger) {
                guard trigger > 0, !reduceMotion else { return }
                compressed = true
                try? await Task.sleep(for: .milliseconds(120))
                compressed = false
            }
    }
}

extension View {
    /// Recoil whenever `trigger` increments, with a force set by `weight`.
    public func amountImpact(trigger: Binding<Int>, weight: Pulse.Weight) -> some View {
        modifier(AmountImpact(trigger: trigger, weight: weight))
    }
}
