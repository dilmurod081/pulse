import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Pulse's visual and motion vocabulary.
///
/// The premise of the app is that card spending doesn't *feel* like spending, so the design's job is to
/// give money weight again. Two rules follow from that and drive everything here:
///
/// **Money out is felt; money in is calm.** Expenses get the heavier type, the deeper colour, the
/// longer settle, the stronger haptic. Income is quiet. An app that celebrates every latte with the
/// same fanfare as payday teaches you nothing.
///
/// **Weight scales with the amount, relative to what *you* spend.** A 5 000 so'm coffee and a 5 000 000
/// so'm rent must not land identically. Thresholds are computed from the user's own recent spending
/// rather than hardcoded, because "a lot of money" is not a number — it is a number relative to you.
public enum Pulse {

    // MARK: - Colour

    public enum Palette {
        /// Spending. Warm, saturated, slightly alarming at high weight.
        public static let expense = Color(red: 0.85, green: 0.26, blue: 0.24)
        public static let expenseDeep = Color(red: 0.55, green: 0.11, blue: 0.13)

        /// Income. Cool and quiet — deliberately less exciting than the red.
        public static let income = Color(red: 0.20, green: 0.55, blue: 0.42)

        /// The app's own accent, used for chrome rather than for money.
        public static let accent = Color(red: 0.196, green: 0.318, blue: 0.478)

        // PulseCore and PulseParse build for macOS so the logic tests run without a simulator, which
        // means the UI layer has to name its system colours per platform.
        #if canImport(UIKit)
            public static let surface = Color(uiColor: .systemBackground)
            public static let surfaceRaised = Color(uiColor: .secondarySystemBackground)
        #else
            public static let surface = Color(nsColor: .windowBackgroundColor)
            public static let surfaceRaised = Color(nsColor: .underPageBackgroundColor)
        #endif
        public static let hairline = Color.primary.opacity(0.08)

        /// The colour for an amount, deepening as it grows relative to the user's norm.
        public static func amount(weight: Weight, isExpense: Bool) -> Color {
            guard isExpense else { return income }
            return expense.mix(with: expenseDeep, by: weight.normalized * 0.7)
        }
    }

    // MARK: - Weight

    /// How heavily one amount should land, on a 0…1 scale.
    ///
    /// Derived from the user's own spending distribution rather than absolute figures. Someone whose
    /// typical outlay is 30 000 so'm should feel a 300 000 so'm purchase as *large*; someone paying
    /// rent in millions should not feel that same 300 000 the same way.
    public struct Weight: Sendable, Hashable {
        /// 0 = routine, 1 = the heaviest thing this person spends on.
        public let normalized: Double

        public init(normalized: Double) {
            self.normalized = min(max(normalized, 0), 1)
        }

        /// Compare an amount against a typical one, on a log scale.
        ///
        /// Log rather than linear because money is perceived multiplicatively: the step from 10 000 to
        /// 100 000 feels like the step from 100 000 to 1 000 000, not one tenth of it.
        public init(amountMinorUnits: Int64, typicalMinorUnits: Int64) {
            guard amountMinorUnits > 0, typicalMinorUnits > 0 else {
                self.init(normalized: 0)
                return
            }
            let ratio = Double(amountMinorUnits) / Double(typicalMinorUnits)
            // A 10x-typical purchase saturates the scale.
            let scaled = log10(max(ratio, 0.1)) / 1.0
            self.init(normalized: (scaled + 1) / 2)
        }

        public static let routine = Weight(normalized: 0.15)
        public static let heavy = Weight(normalized: 0.85)
    }

    // MARK: - Typography

    public enum Typography {
        /// The amount on the entry screen — the single most important number in the app.
        public static func amountDisplay(weight: Weight) -> Font {
            .system(
                size: 52 + weight.normalized * 12,
                weight: weight.normalized > 0.6 ? .heavy : .bold,
                design: .rounded
            )
            .monospacedDigit()
        }

        /// Amounts in a list. Monospaced digits so columns align and comparison is effortless.
        public static let amountRow = Font.system(.body, design: .rounded).monospacedDigit().weight(.semibold)
        public static let rowTitle = Font.system(.body, design: .default).weight(.medium)
        public static let rowDetail = Font.system(.footnote)
        public static let sectionHeader = Font.system(.subheadline, design: .rounded).weight(.semibold)
    }

    // MARK: - Motion

    /// Named animations, so timing stays coherent across screens.
    ///
    /// The distinction that matters: *settling* is what a physical object does when you put it down,
    /// and it is how a logged expense should arrive — with a little weight and overshoot. *Snapping*
    /// is for UI chrome, which should feel instant and weightless by contrast.
    public enum Motion {
        /// A logged expense landing. Heavier amounts settle slower, the way heavier things do.
        public static func settle(weight: Weight) -> Animation {
            .spring(
                response: 0.42 + weight.normalized * 0.28,
                dampingFraction: 0.62 - weight.normalized * 0.12,
                blendDuration: 0.1
            )
        }

        /// Chrome: sheets, toggles, selection. Weightless on purpose.
        public static let snap = Animation.spring(response: 0.28, dampingFraction: 0.86)

        /// Numbers counting, bars growing — anything the eye should be able to follow.
        public static let readout = Animation.easeOut(duration: 0.55)

        /// The recoil when money leaves. Short, sharp, and slightly overshooting.
        public static let recoil = Animation.spring(response: 0.22, dampingFraction: 0.5)
    }

    // MARK: - Layout

    public enum Layout {
        public static let screenPadding: CGFloat = 20
        public static let cardRadius: CGFloat = 22
        public static let rowSpacing: CGFloat = 12
        public static let cardPadding: CGFloat = 16
    }
}

// MARK: - Colour mixing

extension Color {
    /// Blend towards another colour. `fraction` 0 returns self, 1 returns `other`.
    func mix(with other: Color, by fraction: Double) -> Color {
        let t = min(max(fraction, 0), 1)
        #if canImport(UIKit)
            let a = UIColor(self)
            let b = UIColor(other)
            var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            return Color(
                red: Double(r1 + (r2 - r1) * t),
                green: Double(g1 + (g2 - g1) * t),
                blue: Double(b1 + (b2 - b1) * t),
                opacity: Double(a1 + (a2 - a1) * t)
            )
        #else
            return t < 0.5 ? self : other
        #endif
    }
}
