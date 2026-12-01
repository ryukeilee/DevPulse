import SwiftUI

struct ScanStatusView: View {
    @EnvironmentObject var scheduler: ScanScheduler

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                // Summary stats
                HStack(spacing: 24) {
                    StatBadge(
                        label: String(localized: "Repository count"),
                        value: "\(scheduler.lastResult.scanSummary.totalRepositories)",
                        systemImage: "folder"
                    )
                    StatBadge(
                        label: String(localized: "Changed"),
                        value: "\(scheduler.lastResult.scanSummary.changedRepositories)",
                        systemImage: "doc.badge.ellipsis"
                    )
                    StatBadge(
                        label: String(localized: "Files"),
                        value: "\(scheduler.lastResult.scanSummary.totalChangedFiles)",
                        systemImage: "text.document"
                    )
                    if scheduler.lastResult.scanSummary.errorRepositories > 0 {
                        StatBadge(
                            label: String(localized: "Errors"),
                            value: "\(scheduler.lastResult.scanSummary.errorRepositories)",
                            systemImage: "exclamationmark.triangle"
                        )
                    }
                }

                Spacer()

                // Right side: last scan time + rescan button
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 12) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(scheduler.refreshStatusText)
                                .font(.caption)
                                .foregroundColor(statusTint)

                            if let detail = scheduler.refreshDetailText {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }

                        Button(action: { scheduler.rescan() }) {
                            HStack(spacing: 4) {
                                if scheduler.isScanning {
                                    ProgressView()
                                        .scaleEffect(0.7)
                                        .frame(width: 14, height: 14)
                                        .accessibilityHidden(true)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                                Text(scheduler.isScanning ? "Scanning..." : "Rescan Now")
                            }
                        }
                        .disabled(scheduler.isScanning)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityLabel(String(localized: "Rescan all repositories"))
                        .accessibilityHint(
                            scheduler.refreshPhase == .failure
                                ? String(localized: "Retry reading every repository's status")
                                : String(localized: "Rediscover and read every repository")
                        )
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if scheduler.isScanning, let progress = scheduler.currentProgress {
                RefreshStageProgressBar(progress: progress)
                    .animation(.easeOut(duration: 0.2), value: scheduler.currentProgress)
            }
        }
    }

    private var statusTint: Color {
        let freshness = DataFreshnessBuilder.build(
            refreshPhase: scheduler.refreshPhase,
            trustAssessment: scheduler.refreshTrustAssessment,
            persistenceState: scheduler.lastResult.persistenceState,
            repositories: scheduler.lastResult.repositories,
            isRefreshing: scheduler.isScanning
        )
        switch freshness {
        case .normal:
            return .secondary
        case .refreshing:
            return .secondary
        case .stale:
            return .orange
        case .degraded:
            return .orange
        case .failed:
            return .red
        }
    }
}

// MARK: - Stat badge

// MARK: - Stage progress bar

struct RefreshStageProgressBar: View {
    let progress: RefreshProgress

    var body: some View {
        HStack(spacing: 12) {
            if let currentStage = progress.currentStage,
                let stageProgress = progress.phases[currentStage]
            {
                ProgressView(value: stageProgress.fraction)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 120)
                    .scaleEffect(x: 1, y: 0.5, anchor: .center)
                    .accessibilityLabel(String(localized: "Stage progress"))
                    .accessibilityValue(String(localized: "\(Int(stageProgress.fraction * 100))%"))

                Text(currentStage.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)

                Text("\(stageProgress.completedItems)/\(stageProgress.totalItems)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            } else {
                ProgressView()
                    .scaleEffect(0.6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

// MARK: - Stat badge

struct StatBadge: View {
    let label: String
    let value: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .font(.headline)
                    .fontWeight(.semibold)
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
}
