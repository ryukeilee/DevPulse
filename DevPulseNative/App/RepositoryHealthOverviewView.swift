import SwiftUI

/// 项目健康状态概览：对每个已扫描项目渲染一条概览项，同时呈现
/// 综合健康分、最近活动时间、仓库状态、扫描状态与活跃程度。
///
/// 纯内存派生自 `scheduler.lastResult.repositories` 同源数据（经
/// `RepositoryHealthOverviewBuilder`），不订阅额外异步源，不触发任何
/// 新的扫描、Git 读取或文件读取。无已扫描项目时显示明确空态。
struct RepositoryHealthOverviewView: View {
    let repositories: [RepositorySnapshot]
    let now: Date
    let lastSuccessfulScanAt: Date?
    let isScanning: Bool
    let refreshPhase: RefreshPhase
    let refreshFailureMessage: String?

    init(
        repositories: [RepositorySnapshot],
        now: Date = Date(),
        lastSuccessfulScanAt: Date? = nil,
        isScanning: Bool = false,
        refreshPhase: RefreshPhase = .idle,
        refreshFailureMessage: String? = nil
    ) {
        self.repositories = repositories
        self.now = now
        self.lastSuccessfulScanAt = lastSuccessfulScanAt
        self.isScanning = isScanning
        self.refreshPhase = refreshPhase
        self.refreshFailureMessage = refreshFailureMessage
    }

    private var items: [RepositoryHealthOverviewItem] {
        RepositoryHealthOverviewBuilder.build(snapshots: repositories, now: now)
    }

    private var overviewSummary: RepositoryHealthOverviewSummary {
        RepositoryHealthOverviewBuilder.summary(for: items)
    }

    var body: some View {
        // 一次 body 求值只构建一次概览行与其汇总，避免计算属性在
        // 多处访问时重复执行 healthScore 派生与排序。
        let items = self.items
        let overviewSummary = RepositoryHealthOverviewBuilder.summary(for: items)
        return VStack(alignment: .leading, spacing: 12) {
            header(summary: overviewSummary, hasItems: !items.isEmpty)

            if items.isEmpty {
                emptyState
            } else {
                statusSummary(summary: overviewSummary)

                VStack(spacing: 0) {
                    ForEach(items) { item in
                        row(for: item)
                        if item.id != items.last?.id {
                            Divider()
                                .overlay(DevPulseVisualStyle.separator)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius, style: .continuous)
                .fill(DevPulseVisualStyle.surface)
        )
    }

    private func header(summary: RepositoryHealthOverviewSummary, hasItems: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Repository health")
                    .font(.headline)
                Text(headerSubtitle(summary: summary, hasItems: hasItems))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Image(systemName: "heart.text.square")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(String(localized: "Repository health overview"))
        }
    }

    private func headerSubtitle(summary: RepositoryHealthOverviewSummary, hasItems: Bool) -> String {
        guard hasItems else {
            return String(
                localized: "Projects needing attention come first; health scores use the current available snapshot."
            )
        }
        return String(localized: "\(summary.totalCount) projects · \(statusSummaryText(summary))")
    }

    private func statusSummaryText(_ summary: RepositoryHealthOverviewSummary) -> String {
        var parts: [String] = []
        if summary.healthyCount > 0 {
            parts.append(String(localized: "\(summary.healthyCount) healthy"))
        }
        if summary.needsAttentionCount > 0 {
            parts.append(String(localized: "\(summary.needsAttentionCount) needs attention"))
        }
        if summary.dataIssueCount > 0 {
            parts.append(String(localized: "\(summary.dataIssueCount) with unconfirmed data"))
        }
        return parts.isEmpty ? String(localized: "No data to assess") : parts.joined(separator: " · ")
    }

    private func statusSummary(summary: RepositoryHealthOverviewSummary) -> some View {
        HStack(spacing: 7) {
            Image(systemName: summary.hasIssues ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(summary.hasIssues ? Color.orange : Color.green)
                .accessibilityHidden(true)

            Text(
                summary.needsAttentionCount > 0
                    ? "Sorted by attention level; handle the top projects first."
                    : summary.hasDataIssues
                        ? "Some project data is unconfirmed; health scores do not replace the current state."
                        : "No project needs attention right now."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .padding(.vertical, 1)
    }

    private var emptyState: some View {
        let state = emptyStateContent
        return VStack(alignment: .leading, spacing: 5) {
            Label(state.title, systemImage: state.systemImage)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text(state.detail)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var emptyStateContent: (title: String, detail: String, systemImage: String) {
        if isScanning || refreshPhase == .refreshing {
            return (
                String(localized: "Building repository health"),
                String(
                    localized:
                        "Health scores and the reasons a project needs attention appear here when this scan finishes."
                ),
                "arrow.triangle.2.circlepath"
            )
        }

        if refreshPhase == .failure {
            return (
                String(localized: "The scan did not finish, so projects cannot be assessed"),
                refreshFailureMessage
                    ?? String(localized: "Check the scan directories or permissions, then refresh again."),
                "exclamationmark.triangle"
            )
        }

        if refreshPhase == .degraded {
            return (
                String(localized: "The scan partially completed"),
                String(
                    localized:
                        "No repository health data is available; judge the state after one fully successful refresh."
                ),
                "exclamationmark.triangle"
            )
        }

        if lastSuccessfulScanAt == nil {
            return (
                String(localized: "Waiting for the first successful scan"),
                String(localized: "Each project's health appears here after one successful refresh."),
                "clock.badge.questionmark"
            )
        }

        return (
            String(localized: "The current snapshot has no projects to assess"),
            String(
                localized:
                    "The latest successful refresh found no readable Git repositories; check the scan directories in Settings."
            ),
            "tray"
        )
    }

    private func row(for item: RepositoryHealthOverviewItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(item.name)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if !item.branch.isEmpty {
                            Text(item.branch)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Label(activityText(for: item), systemImage: "clock")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                healthScoreBadge(for: item.healthScore)
            }

            HStack(spacing: 10) {
                dimensionLabel(
                    systemImage: repositoryStateIcon(for: item),
                    text: item.repositoryState.label,
                    color: repositoryStateColor(for: item)
                )
                dimensionLabel(
                    systemImage: scanStateIcon(for: item.scanState),
                    text: item.scanState.label,
                    color: scanStateColor(for: item.scanState)
                )
                dimensionLabel(
                    systemImage: activityLevelIcon(for: item.activityLevel),
                    text: item.activityLevel.label,
                    color: activityLevelColor(for: item.activityLevel)
                )
                Spacer(minLength: 0)
            }

            if item.healthScore.status != .healthy {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: healthScoreIcon(for: item.healthScore.status))
                        .font(.caption2)
                        .foregroundStyle(healthScoreColor(for: item.healthScore.status))
                    Text(item.healthScore.explanation)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityValue(healthScoreAccessibilityValue(for: item.healthScore))
    }

    private func healthScoreBadge(for score: RepositoryHealthScore) -> some View {
        HStack(spacing: 4) {
            Image(systemName: healthScoreIcon(for: score.status))
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            if let value = score.value {
                Text("\(value)")
                    .font(.headline.weight(.semibold))
                Text("pts")
                    .font(.caption2)
            } else {
                Text(score.status.label)
                    .font(.caption2.weight(.semibold))
            }
        }
        .foregroundStyle(healthScoreColor(for: score.status))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(healthScoreColor(for: score.status).opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(healthScoreColor(for: score.status).opacity(0.18), lineWidth: 1)
        )
        .help(score.displayLabel)
        .accessibilityElement(children: .combine)
        .accessibilityValue(healthScoreAccessibilityValue(for: score))
    }

    private func dimensionLabel(
        systemImage: String,
        text: String,
        color: Color
    ) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption2)
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private func activityText(for item: RepositoryHealthOverviewItem) -> String {
        item.activityLabel ?? String(localized: "No activity recorded")
    }

    private func healthScoreAccessibilityValue(for score: RepositoryHealthScore) -> String {
        if let value = score.value {
            return String(localized: "\(value) pts")
        }
        return score.status.label
    }

    // MARK: 图标与配色（仅展示层）

    private func repositoryStateIcon(for item: RepositoryHealthOverviewItem) -> String {
        switch item.repositoryState {
        case .clean: return "checkmark.circle"
        case .changed: return item.risk == .high ? "exclamationmark.triangle.fill" : "pencil.circle"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private func repositoryStateColor(for item: RepositoryHealthOverviewItem) -> Color {
        switch item.repositoryState {
        case .clean: return .green
        case .changed: return item.risk == .high ? .red : .orange
        case .error: return .red
        }
    }

    private func scanStateIcon(for state: RepositoryHealthScanState) -> String {
        switch state {
        case .current: return "checkmark.icloud"
        case .lastSuccessful: return "clock.arrow.circlepath"
        case .unknown: return "questionmark.circle"
        case .unavailable: return "xmark.octagon"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private func scanStateColor(for state: RepositoryHealthScanState) -> Color {
        switch state {
        case .current: return .green
        case .lastSuccessful: return .orange
        case .unknown: return .secondary
        case .unavailable: return .red
        case .error: return .red
        }
    }

    private func activityLevelIcon(for level: RepositoryActivityLevel) -> String {
        switch level {
        case .active: return "bolt.fill"
        case .moderate: return "waveform"
        case .dormant: return "moon.zzz.fill"
        case .noActivity: return "minus.circle"
        }
    }

    private func activityLevelColor(for level: RepositoryActivityLevel) -> Color {
        switch level {
        case .active: return .green
        case .moderate: return .orange
        case .dormant: return .secondary
        case .noActivity: return .secondary.opacity(0.55)
        }
    }

    private func healthScoreIcon(for status: RepositoryHealthScoreStatus) -> String {
        switch status {
        case .healthy: return "checkmark.seal"
        case .attention: return "exclamationmark.circle"
        case .critical: return "exclamationmark.triangle.fill"
        case .insufficientData: return "questionmark.circle"
        case .unavailable: return "xmark.octagon"
        }
    }

    private func healthScoreColor(for status: RepositoryHealthScoreStatus) -> Color {
        switch status {
        case .healthy: return .green
        case .attention: return .orange
        case .critical, .unavailable: return .red
        case .insufficientData: return .secondary
        }
    }
}
