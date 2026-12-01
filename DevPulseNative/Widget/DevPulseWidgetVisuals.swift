import Foundation
import SwiftUI
import WidgetKit

#if WIDGET_TEST
    @testable import DevPulse
#endif

enum WidgetPalette {
    static let base = Color(red: 0.08, green: 0.07, blue: 0.08)
    static let card = Color(red: 0.17, green: 0.12, blue: 0.13)
    static let cardStrong = Color(red: 0.22, green: 0.14, blue: 0.15)
    static let stroke = Color.white.opacity(0.07)
    static let subtleStroke = Color.white.opacity(0.035)
    static let textPrimary = Color.white.opacity(0.96)
    static let textSecondary = Color.white.opacity(0.70)
    static let textMuted = Color.white.opacity(0.54)
    static let accent = Color(red: 0.94, green: 0.33, blue: 0.20)
    static let accentSoft = Color(red: 0.79, green: 0.23, blue: 0.18)
    static let clean = Color(red: 0.51, green: 0.86, blue: 0.60)
    static let changed = Color(red: 0.98, green: 0.60, blue: 0.15)
    static let error = Color(red: 0.94, green: 0.34, blue: 0.28)
}

struct WidgetPanelBackground: View {
    var body: some View {
        // Rectangle is used instead of ContainerRelativeShape because the
        // latter can render as transparent on macOS 14 WidgetKit, producing
        // a white/blank widget. Rectangle reliably fills the available space.
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.26, green: 0.09, blue: 0.08),
                        Color(red: 0.15, green: 0.08, blue: 0.09),
                        WidgetPalette.base,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                Rectangle()
                    .stroke(WidgetPalette.stroke, lineWidth: 0.6)
            )
    }
}

struct WidgetCardBackground: View {
    var emphasis: Double = 0

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        WidgetPalette.cardStrong.opacity(0.96 + emphasis * 0.02),
                        WidgetPalette.card.opacity(0.98),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                WidgetPalette.accent.opacity(0.18 + emphasis * 0.08),
                                Color.white.opacity(0.055),
                                Color.black.opacity(0.22),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.55
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.04 + emphasis * 0.015),
                                Color.clear,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
    }
}

struct WidgetFooterBar: View {
    let text: String
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            Image(systemName: "clock")
                .font(.system(size: compact ? 7 : 8, weight: .semibold, design: .rounded))
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .font(.system(size: compact ? 8 : 9, weight: .medium, design: .rounded))
        .foregroundStyle(WidgetPalette.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, compact ? 6 : 7)
        .padding(.vertical, compact ? 3 : 4)
        .background(WidgetCardBackground(emphasis: 0.04))
        .accessibilityElement(children: .combine)
    }
}

struct WidgetStateBlock: View {
    let title: String
    let detail: String?
    let icon: String
    var prominent: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: prominent ? 6 : 5) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: prominent ? 13 : 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetPalette.accent.opacity(0.92))
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: prominent ? 15 : 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            if let detail {
                Text(detail)
                    .font(.system(size: prominent ? 11 : 10, weight: .medium, design: .rounded))
                    .foregroundStyle(WidgetPalette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, prominent ? 9 : 8)
        .padding(.vertical, prominent ? 8 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WidgetCardBackground())
        .accessibilityElement(children: .combine)
    }
}

struct WidgetChromeHeader: View {
    let trailingText: String?
    var compactTitle: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(WidgetPalette.accent.opacity(0.96))
                .accessibilityHidden(true)
            Text(compactTitle ? "DP" : "DevPulse")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(WidgetPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(compactTitle ? 1 : 0.8)
            Spacer(minLength: 0)
            if let trailingText {
                Text(trailingText)
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetPalette.textPrimary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(WidgetPalette.cardStrong.opacity(0.96))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(WidgetPalette.accent.opacity(0.18), lineWidth: 0.55)
                            )
                    )
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct WidgetSummaryStrip: View {
    let summary: ScanSummary
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 4 : 6) {
            ForEach(WidgetScanSummaryStripBuilder.build(from: summary), id: \.label) { cell in
                WidgetMetricCell(
                    label: cell.label,
                    value: cell.value,
                    tone: cell.tone == .warning ? .warning : .normal,
                    compact: compact
                )
            }
        }
    }
}

private struct WidgetMetricCell: View {
    enum Tone {
        case normal
        case warning
    }

    let label: String
    let value: String
    var tone: Tone = .normal
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: compact ? 7 : 8, weight: .semibold, design: .rounded))
                .foregroundStyle(WidgetPalette.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Text(value)
                .font(.system(size: compact ? 12 : 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, compact ? 6 : 7)
        .padding(.vertical, compact ? 3 : 5)
        .background(WidgetCardBackground())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: value))
    }

    private var valueColor: Color {
        switch tone {
        case .normal:
            return WidgetPalette.textPrimary
        case .warning:
            return WidgetPalette.error
        }
    }
}
