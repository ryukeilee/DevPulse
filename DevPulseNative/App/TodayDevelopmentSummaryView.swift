import Foundation
import SwiftUI

struct TodayDevelopmentSummaryView: View {
    let events: [ActivityEvent]
    let lastScanAt: Date?
    let isScanning: Bool
    let now: Date

    init(
        events: [ActivityEvent],
        lastScanAt: Date? = nil,
        isScanning: Bool = false,
        now: Date = Date()
    ) {
        self.events = events
        self.lastScanAt = lastScanAt
        self.isScanning = isScanning
        self.now = now
    }

    private var summary: DailyDevelopmentSummary {
        DailyDevelopmentSummaryBuilder.build(events: events, now: now)
    }

    /// 今天是否已有一次成功扫描：只有今天观察过，今天的计数与趋势
    /// 才作为真实数据展示；否则显示未知态（"—"/等待扫描）。
    private var hasReliableTodayCounts: Bool {
        DailyDevelopmentSummaryPresentationBuilder.hasReliableTodayCounts(
            lastSuccessfulScanAt: lastScanAt,
            now: now
        )
    }

    var body: some View {
        // 一次 body 求值只构建一次摘要派生；各子视图复用同一份结果，
        // 避免计算属性在 12+ 处被重复执行（每次都会重新遍历全部事件）。
        let summary = self.summary
        return VStack(alignment: .leading, spacing: 12) {
            header(summary: summary)
            metrics(summary: summary)
            trendContent(summary: summary)
            stateMessage(summary: summary)
            mostActiveProject(summary: summary)

            Text(
                "Focus time is estimated from activity intervals found by scans; the trend compares only days with activity in the last 7 days."
            )
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius, style: .continuous)
                .fill(DevPulseVisualStyle.surface)
        )
    }

    private func header(summary: DailyDevelopmentSummary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Today's development summary")
                    .font(.headline)
                Text(headerDescription(summary))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(String(localized: "Development trend"))
        }
    }

    private func headerDescription(_ summary: DailyDevelopmentSummary) -> String {
        DailyDevelopmentSummaryPresentationBuilder.headerDescription(
            activityCount: summary.activityCount,
            hasReliableTodayCounts: hasReliableTodayCounts
        )
    }

    private func metrics(summary: DailyDevelopmentSummary) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
            ],
            alignment: .leading,
            spacing: 10
        ) {
            metric(
                title: String(localized: "New commits found"),
                value: metricNumber(summary.commitCount),
                systemImage: "checkmark.circle",
                detail: String(localized: "Scan changes")
            )
            metric(
                title: String(localized: "Active projects"),
                value: metricNumber(summary.activeProjectCount),
                systemImage: "folder",
                detail: String(localized: "With development changes")
            )
            metric(
                title: String(localized: "Focus time (estimated)"),
                value: metricFocus(summary.focusMinutes),
                systemImage: "timer",
                detail: String(localized: "Estimated from activity intervals")
            )
        }
    }

    /// 今日计数在未成功扫描当日显示 "—"（未知），而不是把未扫描伪装成 0。
    private func metricNumber(_ count: Int) -> String {
        hasReliableTodayCounts ? "\(count)" : "—"
    }

    private func metricFocus(_ minutes: Int) -> String {
        hasReliableTodayCounts ? focusTimeLabel(minutes) : "—"
    }

    @ViewBuilder
    private func trendContent(summary: DailyDevelopmentSummary) -> some View {
        if DailyDevelopmentSummaryPresentationBuilder.shouldShowTrend(
            hasActivity: summary.hasActivity,
            comparisonActivityDayCount: summary.comparisonActivityDayCount,
            hasReliableTodayCounts: hasReliableTodayCounts
        ) {
            trendBlock(summary: summary)
        } else if summary.comparisonActivityDayCount > 0 {
            // 有历史可比较，但今天尚未成功扫描：不能把"今日 0 活动"当作
            // 真实下降呈现，显示等待扫描的占位说明。
            Label(
                "No successful scan today yet, so no trend comparison",
                systemImage: "clock.badge.questionmark"
            )
            .font(.caption)
            .foregroundStyle(.tertiary)
        } else {
            Label(
                "No history yet; the trend appears as scan records accumulate",
                systemImage: "chart.line.uptrend.xyaxis"
            )
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
    }

    private func trendBlock(summary: DailyDevelopmentSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Development trend")
                    .font(.subheadline.weight(.semibold))
                Text("Today vs. the average active day of the last 7 days")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                trendMetric(
                    title: String(localized: "Commits"),
                    trend: summary.commitTrend,
                    unit: .count
                )
                trendMetric(
                    title: String(localized: "Projects"),
                    trend: summary.activeProjectTrend,
                    unit: .count
                )
                trendMetric(
                    title: String(localized: "Focus"),
                    trend: summary.focusTimeTrend,
                    unit: .minutes
                )
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(DevPulseVisualStyle.strongerSurface)
        )
    }

    @ViewBuilder
    private func stateMessage(summary: DailyDevelopmentSummary) -> some View {
        if summary.hasDataWarning {
            Label(
                "The summary may be incomplete: \(summary.unavailableProjectCount) projects had read failures",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
            .help("Projects that failed to read are not counted in today's development changes or trend.")
        }

        if isScanning {
            Label(
                "Scanning; today's summary updates when this pass finishes",
                systemImage: "arrow.triangle.2.circlepath"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        } else if !summary.hasActivity {
            Label(
                emptyStateTitle(summary),
                systemImage: emptyStateSymbol(summary)
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            Text(emptyStateDetail(summary))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hasSuccessfulScanToday: Bool {
        guard let lastScanAt else { return false }
        return Calendar.current.isDate(lastScanAt, inSameDayAs: now)
    }

    private func emptyStateTitle(_ summary: DailyDevelopmentSummary) -> String {
        guard lastScanAt != nil else { return String(localized: "Waiting for the first successful scan") }
        if summary.hasDataWarning { return String(localized: "No confirmed development changes today") }
        return hasSuccessfulScanToday
            ? String(localized: "No development changes today")
            : String(localized: "No successful scan today yet")
    }

    private func emptyStateSymbol(_ summary: DailyDevelopmentSummary) -> String {
        if summary.hasDataWarning { return "exclamationmark.circle" }
        return lastScanAt == nil || !hasSuccessfulScanToday
            ? "clock.badge.questionmark"
            : "checkmark.circle"
    }

    private func emptyStateDetail(_ summary: DailyDevelopmentSummary) -> String {
        guard lastScanAt != nil else {
            return String(
                localized: "After the first successful scan, detected commits and project changes appear here."
            )
        }
        if summary.hasDataWarning {
            return String(
                localized: "Some projects failed to read, so “no changes” does not mean every project is unchanged."
            )
        }
        guard hasSuccessfulScanToday else {
            return String(
                localized:
                    "The summary is waiting for a successful scan today; the previous scan does not prove there are no changes today."
            )
        }
        return String(
            localized: "The summary only records changes found by scans; no changes does not mean the scan failed."
        )
    }

    @ViewBuilder
    private func mostActiveProject(summary: DailyDevelopmentSummary) -> some View {
        if DailyDevelopmentSummaryPresentationBuilder.shouldShowMostActiveProject(
            hasReliableTodayCounts: hasReliableTodayCounts
        ), let project = summary.mostActiveProject {
            HStack(spacing: 10) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.orange)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.orange.opacity(0.12)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Most active project today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(project.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(project.activityCount) changes")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        DailyDevelopmentSummaryPresentationBuilder.trendValueLabel(
                            for: project.trend,
                            unit: .count
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(trendColor(project.trend))
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }

    private func metric(
        title: String,
        value: String,
        systemImage: String,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(value)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(detail)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(DevPulseVisualStyle.strongerSurface)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: "\(value) · \(detail)"))
    }

    private func trendMetric(
        title: String,
        trend: DailyDevelopmentSummary.Trend,
        unit: DailyDevelopmentSummaryPresentationBuilder.TrendUnit
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(DailyDevelopmentSummaryPresentationBuilder.trendValueLabel(for: trend, unit: unit))
                .font(.callout.weight(.semibold))
                .foregroundStyle(trendColor(trend))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(DailyDevelopmentSummaryPresentationBuilder.trendComparisonLabel(for: trend))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(
            String(
                localized:
                    "\(DailyDevelopmentSummaryPresentationBuilder.trendValueLabel(for: trend, unit: unit)) · \(DailyDevelopmentSummaryPresentationBuilder.trendComparisonLabel(for: trend))"
            )
        )
    }

    private func focusTimeLabel(_ minutes: Int) -> String {
        guard minutes > 0 else { return String(localized: "0 min") }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours == 0 { return String(localized: "\(remainingMinutes) min") }
        if remainingMinutes == 0 { return String(localized: "\(hours) h") }
        return String(localized: "\(hours) h \(remainingMinutes) min")
    }

    private func trendColor(_ trend: DailyDevelopmentSummary.Trend) -> Color {
        switch trend.direction {
        case .increased:
            return .green
        case .decreased:
            return .orange
        case .unchanged, .unavailable:
            return .secondary
        }
    }
}
