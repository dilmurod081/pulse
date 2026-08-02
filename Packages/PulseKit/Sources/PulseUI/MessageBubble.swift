import PulseCore
import SwiftUI

/// One turn, rendered.
///
/// The assistant's answers are not plain text. A number the app computed deserves to be shown as a
/// number — with its breakdown bars — because the point is that you can *see* where the money went,
/// not read a sentence about it.
struct MessageBubble: View {
    let message: AssistantMessage
    let baseCurrency: Currency

    var body: some View {
        HStack {
            if message.isFromUser { Spacer(minLength: 40) }

            VStack(alignment: message.isFromUser ? .trailing : .leading, spacing: 10) {
                Text(message.text)
                    .font(.callout)
                    .foregroundStyle(message.isFromUser ? .white : .primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(bubbleBackground, in: .rect(cornerRadius: 18))

                if let answer = message.answer, !answer.details.isEmpty {
                    BreakdownCard(details: answer.details)
                }
                if let entry = message.logged {
                    LoggedCard(entry: entry)
                }
            }

            if !message.isFromUser { Spacer(minLength: 40) }
        }
    }

    private var bubbleBackground: Color {
        message.isFromUser ? Pulse.Palette.accent : Pulse.Palette.surfaceRaised
    }
}

/// Category bars, growing in on appearance so the largest is obvious before anything is read.
struct BreakdownCard: View {
    let details: [SpendingAnswer.Detail]
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(details) { detail in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: detail.symbolName)
                            .font(.caption2)
                            .foregroundStyle(Pulse.Palette.expense)
                        Text(detail.label).font(.footnote.weight(.medium))
                        Spacer()
                        Text(detail.amount.formatted(sign: .never))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
                            Capsule()
                                .fill(Pulse.Palette.expense.opacity(0.75))
                                .frame(
                                    width: geometry.size.width
                                        * (grown || reduceMotion ? detail.share : 0)
                                )
                        }
                    }
                    .frame(height: 6)
                }
            }
        }
        .padding(13)
        .background(Pulse.Palette.surfaceRaised, in: .rect(cornerRadius: 16))
        .onAppear {
            // Staggered slightly so the bars read as a sequence rather than a single flash.
            withAnimation(Pulse.Motion.readout.delay(0.08)) { grown = true }
        }
    }
}

/// Confirmation that something was written to the ledger.
struct LoggedCard: View {
    let entry: LedgerEntry
    @State private var landed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isExpense = entry.kind == .expense
        let tint = isExpense ? Pulse.Palette.expense : Pulse.Palette.income

        HStack(spacing: 11) {
            Image(systemName: entry.category.symbolName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.14), in: .circle)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.merchant ?? entry.category.englishName)
                    .font(.footnote.weight(.medium))
                if let raw = entry.rawInput {
                    Text(raw).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Text(entry.amount.formatted(sign: isExpense ? .never : .always))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(12)
        .background(Pulse.Palette.surfaceRaised, in: .rect(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16).stroke(tint.opacity(0.25), lineWidth: 1)
        )
        // Drops in and settles, the way a coin does.
        .scaleEffect(landed || reduceMotion ? 1 : 0.88)
        .opacity(landed || reduceMotion ? 1 : 0)
        .onAppear {
            withAnimation(Pulse.Motion.settle(weight: .init(normalized: 0.5))) { landed = true }
        }
    }
}

/// Three dots while the model is being consulted.
struct ThinkingBubble: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                    .scaleEffect(phase == index ? 1.35 : 0.85)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Pulse.Palette.surfaceRaised, in: .capsule)
        .task {
            // A plain timer rather than a repeating animation: this view comes and goes constantly,
            // and a lingering repeatForever animation outlives it.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(260))
                withAnimation(.easeInOut(duration: 0.26)) { phase = (phase + 1) % 3 }
            }
        }
    }
}
