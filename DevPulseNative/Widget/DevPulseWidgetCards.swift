import Foundation
import SwiftUI
import WidgetKit

#if WIDGET_TEST
    @testable import DevPulse
#endif

struct WidgetRepositoryBoard: View {
    enum Density {
        case panel
        case compact
        case regular
    }

    let items: [ActivityTimelineItem]
    let limit: Int
    var prominentFirst: Bool = false
    var showHintOnFirst: Bool = false
    var hideSecondaryBadgeOnFirst: Bool = false
    var density: Density = .regular

    var body: some View {
        let visibleItems = Array(items.prefix(limit))

        VStack(alignment: .leading, spacing: boardSpacing) {
            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                WidgetRepositoryRow(
                    item: item,
                    prominent: prominentFirst && index == 0,
                    showHint: showHintOnFirst && index == 0,
                    hideSecondaryBadge: hideSecondaryBadgeOnFirst && index == 0,
                    density: density
                )
            }
        }
    }

    private var boardSpacing: CGFloat {
        switch density {
        case .panel:
            return 3
        case .compact:
            return 4
        case .regular:
            return 5
        }
    }
}

private struct WidgetRepositoryRow: View {
    let item: ActivityTimelineItem
    var prominent: Bool = false
    var showHint: Bool = false
    var hideSecondaryBadge: Bool = false
    var density: WidgetRepositoryBoard.Density = .regular

    private var readiness: CommitReadinessAssessment {
        item.decision.commitReadiness
    }

    var body: some View {
        if density == .panel {
            panelBody
        } else {
            cardBody
        }
    }

    private var panelBody: some View {
        HStack(alignment: .center, spacing: 7) {
            WidgetStatusDot(status: item.status, source: item.resolvedDataSource)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.repoName)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .layoutPriority(2)

                Text(branchLabel)
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(WidgetPalette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 1) {
                WidgetDataSourceBadge(item: item, style: .micro)

                Text(item.widgetChangeCountLabel)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(changeCountColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Text(item.activityLabel)
                    .font(.system(size: 8, weight: .medium, design: .rounded))
                    .foregroundStyle(WidgetPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .background(WidgetCardBackground(emphasis: 0.03))
        .accessibilityElement(children: .combine)
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            HStack(alignment: .top, spacing: 8) {
                WidgetStatusDot(status: item.status, source: item.resolvedDataSource)

                VStack(alignment: .leading, spacing: density == .compact ? 2 : 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.repoName)
                            .font(.system(size: titleFontSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(WidgetPalette.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .layoutPriority(2)

                        Spacer(minLength: 6)

                        Text(item.widgetChangeCountLabel)
                            .font(.system(size: prominent ? 10 : 9, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(changeCountColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    HStack(alignment: .center, spacing: 6) {
                        Text(branchLabel)
                            .font(.system(size: metadataFontSize, weight: .medium, design: .monospaced))
                            .foregroundStyle(WidgetPalette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.78)
                            .layoutPriority(1)

                        Spacer(minLength: 4)

                        Text(item.activityLabel)
                            .font(.system(size: metadataFontSize, weight: .medium, design: .rounded))
                            .foregroundStyle(WidgetPalette.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            HStack(spacing: 5) {
                WidgetDataSourceBadge(item: item)

                if item.resolvedDataSource == .current, !hideSecondaryBadge {
                    WidgetReadinessBadge(level: readiness.level, size: prominent ? .large : .compact)
                }

                Spacer(minLength: 0)
            }

            if showHint {
                Text(item.widgetReadinessOrSourceHint)
                    .font(.system(size: density == .compact ? 9 : 10, weight: .medium, design: .rounded))
                    .foregroundStyle(WidgetPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
            }
        }
        .padding(.horizontal, prominent ? 9 : 8)
        .padding(.vertical, verticalPadding)
        .background(WidgetCardBackground(emphasis: prominent ? 0.08 : 0))
        .accessibilityElement(children: .combine)
    }

    private var titleFontSize: CGFloat {
        if prominent {
            return density == .compact ? 14 : 15
        }
        return density == .compact ? 12 : 13
    }

    private var metadataFontSize: CGFloat {
        if prominent {
            return density == .compact ? 9 : 10
        }
        return 9
    }

    private var rowSpacing: CGFloat {
        if prominent {
            return density == .compact ? 5 : 6
        }
        return density == .compact ? 4 : 5
    }

    private var verticalPadding: CGFloat {
        if prominent {
            return density == .compact ? 7 : 8
        }
        return density == .compact ? 6 : 7
    }

    private var branchLabel: String {
        item.branchDisplayLabel
    }

    private var changeCountColor: Color {
        switch item.resolvedDataSource {
        case .lastSuccessful:
            return WidgetPalette.changed
        case .unknown:
            return WidgetPalette.error
        case .current:
            break
        }
        switch item.status {
        case .clean:
            return WidgetPalette.textMuted
        case .changed:
            return WidgetPalette.changed
        case .error:
            return WidgetPalette.error
        }
    }
}

struct WidgetSmallRepositoryFocus: View {
    let item: ActivityTimelineItem

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 7) {
                WidgetStatusDot(status: item.status, source: item.resolvedDataSource)

                Text(item.repoName)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetPalette.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.78)
                    .multilineTextAlignment(.leading)
                    .layoutPriority(2)
            }

            HStack(spacing: 5) {
                WidgetDataSourceBadge(item: item, compact: true)

                if item.resolvedDataSource == .unknown || item.changedFileCount > 0 {
                    Text(smallChangeLabel)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .foregroundStyle(changeCountColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(changeCountColor.opacity(0.12))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(changeCountColor.opacity(0.12), lineWidth: 0.5)
                                )
                        )
                }
            }

            Text(shortReadinessLabel)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.86)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WidgetCardBackground(emphasis: 0.08))
        .accessibilityElement(children: .combine)
    }

    private var smallChangeLabel: String {
        if item.resolvedDataSource == .unknown {
            return String(localized: "Changes unknown")
        }
        if item.changedFileCount > 99 {
            return item.resolvedDataSource == .lastSuccessful
                ? String(localized: "Last 99+ changed") : String(localized: "99+ changed")
        }
        return item.resolvedDataSource == .lastSuccessful
            ? String(localized: "Last \(item.changedFileCount) changed")
            : String(localized: "\(item.changedFileCount) changed")
    }

    private var shortReadinessLabel: String {
        switch item.resolvedDataSource {
        case .current:
            return item.decision.widgetSummary
        case .lastSuccessful, .unknown:
            return item.activityLabel
        }
    }

    private var changeCountColor: Color {
        switch item.resolvedDataSource {
        case .lastSuccessful:
            return WidgetPalette.changed
        case .unknown:
            return WidgetPalette.error
        case .current:
            break
        }
        switch item.status {
        case .clean:
            return WidgetPalette.textMuted
        case .changed:
            return WidgetPalette.changed
        case .error:
            return WidgetPalette.error
        }
    }
}

private struct WidgetStatusDot: View {
    let status: RepositoryStatus
    let source: RepositoryDataSource

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.16))
                .frame(width: 13, height: 13)

            Circle()
                .fill(tint.opacity(0.92))
                .frame(width: 5, height: 5)
                .shadow(color: tint.opacity(0.55), radius: 5)
        }
        .overlay(
            Circle()
                .stroke(tint.opacity(0.14), lineWidth: 0.55)
        )
        .accessibilityHidden(true)
    }

    private var tint: Color {
        switch source {
        case .lastSuccessful:
            return WidgetPalette.changed
        case .unknown:
            return WidgetPalette.error
        case .current:
            break
        }
        switch status {
        case .clean:
            return WidgetPalette.clean
        case .changed:
            return WidgetPalette.changed
        case .error:
            return WidgetPalette.error
        }
    }
}

private struct WidgetRepositoryStatusBadge: View {
    let status: RepositoryStatus
    var compact: Bool = false

    var body: some View {
        Text(label)
            .font(.system(size: compact ? 8 : 9, weight: .bold, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(backgroundOpacity))
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(tint.opacity(0.12), lineWidth: 0.5)
                    )
            )
            .foregroundStyle(tint)
    }

    private var label: String {
        switch status {
        case .clean:
            return "Clean"
        case .changed:
            return "Dirty"
        case .error:
            return "Error"
        }
    }

    private var tint: Color {
        switch status {
        case .clean:
            return WidgetPalette.textMuted
        case .changed:
            return WidgetPalette.changed
        case .error:
            return WidgetPalette.error
        }
    }

    private var backgroundOpacity: Double {
        switch status {
        case .clean:
            return 0.1
        case .changed:
            return 0.14
        case .error:
            return 0.16
        }
    }
}

private struct WidgetDataSourceBadge: View {
    enum Style {
        case regular
        case micro
    }

    let item: ActivityTimelineItem
    var compact: Bool = false
    var style: Style = .regular

    var body: some View {
        Group {
            switch style {
            case .regular:
                HStack(spacing: compact ? 3 : 4) {
                    Image(systemName: symbolName)
                        .accessibilityHidden(true)
                    Text(item.dataSourcePresentation.label)
                }
                .font(.system(size: compact ? 8 : 9, weight: .bold, design: .rounded))
                .padding(.horizontal, compact ? 5 : 6)
                .padding(.vertical, 2)
            case .micro:
                Image(systemName: symbolName)
                    .font(.system(size: 7, weight: .bold, design: .rounded))
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(tint)
        .background(background)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(
                localized: "Data source: \(item.dataSourcePresentation.label). \(item.dataSourcePresentation.detail)")
        )
    }

    @ViewBuilder
    private var background: some View {
        switch style {
        case .regular:
            Capsule(style: .continuous)
                .fill(tint.opacity(backgroundOpacity))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(tint.opacity(0.12), lineWidth: 0.5)
                )
        case .micro:
            Circle()
                .fill(tint.opacity(0.14))
        }
    }

    private var tint: Color {
        switch item.resolvedDataSource {
        case .current:
            return WidgetPalette.textMuted
        case .lastSuccessful:
            return WidgetPalette.changed
        case .unknown:
            return WidgetPalette.error
        }
    }

    private var backgroundOpacity: Double {
        switch item.resolvedDataSource {
        case .current:
            return 0.08
        case .lastSuccessful:
            return 0.14
        case .unknown:
            return 0.16
        }
    }

    private var symbolName: String {
        switch item.resolvedDataSource {
        case .current:
            return "checkmark.circle.fill"
        case .lastSuccessful:
            return "clock.arrow.circlepath"
        case .unknown:
            return "questionmark.circle.fill"
        }
    }
}

private struct WidgetReadinessBadge: View {
    enum Size {
        case compact
        case large
    }

    let level: CommitReadinessLevel
    var size: Size = .compact

    var body: some View {
        HStack(spacing: size == .large ? 5 : 4) {
            Image(systemName: symbolName)
                .font(size == .large ? .caption.weight(.semibold) : .system(size: 9, weight: .bold, design: .rounded))
                .accessibilityHidden(true)
            Text(level.shortLabel)
                .font(badgeFont)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(
            Capsule(style: .continuous)
                .fill(tint.opacity(0.14))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(tint.opacity(0.12), lineWidth: 0.5)
                )
        )
        .foregroundStyle(tint)
        .accessibilityElement(children: .combine)
    }

    private var badgeFont: Font {
        switch size {
        case .compact:
            return .system(size: 9, weight: .bold, design: .rounded)
        case .large:
            return .system(size: 12, weight: .bold, design: .rounded)
        }
    }

    private var horizontalPadding: CGFloat {
        switch size {
        case .compact:
            return 6
        case .large:
            return 7
        }
    }

    private var verticalPadding: CGFloat {
        switch size {
        case .compact:
            return 2
        case .large:
            return 3
        }
    }

    private var tint: Color {
        switch level {
        case .idle:
            return WidgetPalette.textMuted
        case .review:
            return WidgetPalette.changed
        case .ready:
            return WidgetPalette.clean
        case .dirty:
            return WidgetPalette.error
        case .unknown:
            return WidgetPalette.error
        }
    }

    private var symbolName: String {
        switch level {
        case .idle:
            return "checkmark.circle.fill"
        case .review:
            return "questionmark.circle.fill"
        case .ready:
            return "arrow.up.circle.fill"
        case .dirty:
            return "exclamationmark.triangle.fill"
        case .unknown:
            return "exclamationmark.triangle.fill"
        }
    }
}

private extension ActivityTimelineItem {
    var widgetChangeCountLabel: String {
        switch resolvedDataSource {
        case .current:
            return changedFileCount == 1
                ? String(localized: "1 changed file") : String(localized: "\(changedFileCount) changed files")
        case .lastSuccessful:
            return changedFileCount == 1
                ? String(localized: "Last 1 changed file") : String(localized: "Last \(changedFileCount) changed files")
        case .unknown:
            return String(localized: "Changes unknown")
        }
    }

    var activityLabel: String {
        switch resolvedDataSource {
        case .current:
            if let mostRecentActivityTimestamp {
                return String(localized: "Active \(DateFormatting.relativeTime(from: mostRecentActivityTimestamp))")
            }
            return String(localized: "Scanned \(DateFormatting.relativeTime(from: lastScannedAt))")
        case .lastSuccessful:
            if let resolvedLastSuccessfulScanAt {
                return String(
                    localized: "Last success \(DateFormatting.relativeTime(from: resolvedLastSuccessfulScanAt))")
            }
            return String(localized: "Last success time unknown")
        case .unknown:
            return String(localized: "Last attempt \(DateFormatting.relativeTime(from: lastScannedAt))")
        }
    }

    var widgetReadinessOrSourceHint: String {
        switch resolvedDataSource {
        case .current:
            return decision.widgetSummary
        case .lastSuccessful, .unknown:
            return dataSourcePresentation.detail
        }
    }
}
