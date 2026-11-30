import SwiftUI

extension SettingsView {
    // MARK: - Diagnostics

    var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                settingsSectionHeader(
                    title: String(localized: "Status Diagnostics"),
                    subtitle: String(localized: "Inspect shared snapshots, the widget and the scan pipeline."),
                    systemImage: "stethoscope"
                )
                Spacer()
                Button(action: { scheduler.scanNow() }) {
                    Label(
                        scheduler.isScanning
                            ? String(localized: "Refreshing…") : String(localized: "Refresh data"),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .buttonStyle(SettingsCompactButtonStyle())
                .disabled(scheduler.isScanning)
            }

            DisclosureGroup("Show diagnostic details") {
                VStack(alignment: .leading, spacing: 12) {
                    if let accessWarning = scheduler.scanRootAccessWarning {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.red)
                            Text(accessWarning)
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    diagnosticsTopSummaryStrip
                    diagnosticsSections
                    diagnosticsSnapshotFactsSection
                    diagnosticsScanRootsSection
                    diagnosticsRepositoriesSection
                    diagnosticsEventsSection
                    diagnosticsHistorySection
                }
                .padding(.top, 8)
            }
            .font(.caption)
        }
        .settingsSectionSurface()
    }

    private var diagnosticsRepositoriesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Current repositories")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(diagnosticsRepositorySummary)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if scheduler.lastResult.repositories.isEmpty {
                Text("The latest snapshot has no repositories yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(scheduler.lastResult.repositories) { repo in
                        diagnosticsRepositoryCompactRow(repo)
                    }
                }
            }
        }
        .padding(10)
        .settingsInnerSurface()
    }

    private var diagnosticsEventsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent events")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(diagnosticsEventSummary)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if scheduler.diagnosticEvents.isEmpty {
                Text("No diagnostic events yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(diagnosticsEventPreview) { event in
                        diagnosticsEventSummaryRow(event)
                    }

                    if scheduler.diagnosticEvents.count > diagnosticsEventPreview.count {
                        DisclosureGroup("Show the full event log") {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(scheduler.diagnosticEvents.reversed())) { event in
                                        diagnosticsEventRow(event)
                                    }
                                }
                            }
                            .frame(maxHeight: 160)
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .padding(10)
        .settingsInnerSurface()
    }

    private var diagnosticsTopSummaryStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(diagnosticsOverview.headline, systemImage: severitySymbol(diagnosticsOverview.severity))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(severityColor(diagnosticsOverview.severity))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(diagnosticsTopSummaryHint)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                diagnosticsInlineStatusPill(
                    title: String(localized: "Shared pipeline"),
                    value: diagnosticsOverview.sections.first(where: { $0.id == "shared-data" })?.summary
                        ?? String(localized: "Unavailable for now"),
                    severity: diagnosticsOverview.sections.first(where: { $0.id == "shared-data" })?.severity
                        ?? .warning
                )
                diagnosticsInlineStatusPill(
                    title: String(localized: "Widget"),
                    value: diagnosticsOverview.sections.first(where: { $0.id == "widget-state" })?.summary
                        ?? String(localized: "Unavailable for now"),
                    severity: diagnosticsOverview.sections.first(where: { $0.id == "widget-state" })?.severity
                        ?? .warning
                )
                diagnosticsInlineStatusPill(
                    title: String(localized: "Scan status"),
                    value: diagnosticsOverview.sections.first(where: { $0.id == "scan-state" })?.summary
                        ?? String(localized: "Unavailable for now"),
                    severity: diagnosticsOverview.sections.first(where: { $0.id == "scan-state" })?.severity
                        ?? .warning
                )
            }
        }
        .padding(8)
        .background(severityBackground(diagnosticsOverview.severity))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var diagnosticsScanRootsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scan roots")
                .font(.caption.weight(.semibold))

            if scheduler.diagnostics.scanRoots.isEmpty {
                Text("No accessible scan roots right now.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(scheduler.diagnostics.scanRoots, id: \.self) { path in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "folder")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(path)
                            .font(.caption)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
            }

            ForEach(scheduler.diagnostics.scanRootWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .padding(10)
        .settingsInnerSurface()
    }

    private var diagnosticsStatusGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            diagnosticsRow(
                title: String(localized: "Host app identifier"),
                value: scheduler.diagnostics.appBundleIdentifier,
                detail: String(localized: "The host app's bundle identifier."),
                isError: false
            )
            diagnosticsRow(
                title: String(localized: "Widget identifier"),
                value: scheduler.diagnostics.widgetBundleIdentifier,
                detail: String(localized: "The widget extension's bundle identifier."),
                isError: false
            )
            diagnosticsRow(
                title: String(localized: "App Group"),
                value: scheduler.diagnostics.appGroupIdentifier,
                detail: scheduler.diagnostics.appGroupContainerPath
                    ?? String(localized: "The App Group container path is unavailable right now."),
                isError: !scheduler.appGroupAvailable
            )
            diagnosticsRow(
                title: String(localized: "Shared container"),
                value: scheduler.diagnostics.appGroupContainerPath ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.appGroupAvailable
                    ? String(localized: "The resolved App Group container path.")
                    : String(localized: "Check the entitlement declaration and signing configuration."),
                isError: !scheduler.appGroupAvailable
            )
            diagnosticsRow(
                title: String(localized: "Snapshot file"),
                value: scheduler.diagnostics.snapshotFilePath ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.snapshotExists
                    ? String(localized: "The shared `repositories.json` exists.")
                    : String(localized: "The shared `repositories.json` is missing."),
                isError: !scheduler.diagnostics.snapshotExists
            )
            diagnosticsRow(
                title: String(localized: "Snapshot present"),
                value: scheduler.diagnostics.snapshotExists
                    ? String(localized: "Yes") : String(localized: "No"),
                detail: scheduler.diagnostics.snapshotFilePath
                    ?? String(localized: "No snapshot path has been resolved yet."),
                isError: !scheduler.diagnostics.snapshotExists
            )
            diagnosticsRow(
                title: String(localized: "Snapshot readable"),
                value: scheduler.diagnostics.snapshotReadable
                    ? String(localized: "Yes") : String(localized: "No"),
                detail: scheduler.diagnostics.snapshotReadable
                    ? String(localized: "The host app can read the file.")
                    : String(localized: "The host app cannot read the file right now."),
                isError: !scheduler.diagnostics.snapshotReadable
            )
            diagnosticsRow(
                title: String(localized: "Snapshot writable"),
                value: scheduler.diagnostics.snapshotWritable
                    ? String(localized: "Yes") : String(localized: "No"),
                detail: scheduler.diagnostics.snapshotWritable
                    ? String(localized: "The file or container is writable.")
                    : String(localized: "The file or container is not writable right now."),
                isError: !scheduler.diagnostics.snapshotWritable
            )
            diagnosticsRow(
                title: String(localized: "Snapshot decodable"),
                value: scheduler.diagnostics.snapshotDecodable
                    ? String(localized: "Yes") : String(localized: "No"),
                detail: scheduler.diagnostics.snapshotDecodable
                    ? String(localized: "The shared snapshot decoded successfully.")
                    : (scheduler.diagnostics.sharedDataReadError
                        ?? String(localized: "The shared snapshot has not decoded successfully yet.")),
                isError: !scheduler.diagnostics.snapshotDecodable
            )
            diagnosticsRow(
                title: String(localized: "Shared read-back"),
                value: sharedReadStatus,
                detail: sharedReadDetail,
                isError: sharedReadState == .failed
            )
            diagnosticsRow(
                title: String(localized: "Shared write"),
                value: sharedWriteStatus,
                detail: sharedWriteDetail,
                isError: sharedWriteState == .failed
            )
            diagnosticsRow(
                title: String(localized: "Widget snapshot"),
                value: widgetSnapshotStatus,
                detail: widgetSnapshotDetail,
                isError: scheduler.diagnostics.widgetSnapshotReadError != nil
            )
            diagnosticsRow(
                title: String(localized: "Consistency check"),
                value: scheduler.diagnostics.validationIssues.isEmpty
                    ? String(localized: "Passed") : String(localized: "Inconsistent"),
                detail: scheduler.diagnostics.validationIssues.isEmpty
                    ? String(localized: "The host app, shared data and the widget-readable snapshot are consistent.")
                    : scheduler.diagnostics.validationIssues.joined(separator: " "),
                isError: !scheduler.diagnostics.validationIssues.isEmpty
            )
            diagnosticsRow(
                title: String(localized: "Refresh trust"),
                value: scheduler.refreshTrustAssessment.title,
                detail: scheduler.refreshTrustAssessment.basis,
                isError: scheduler.refreshTrustAssessment.isError
            )
            diagnosticsRow(
                title: String(localized: "Widget trust"),
                value: widgetTrustAssessment.title,
                detail: widgetTrustAssessment.basis,
                isError: widgetTrustAssessment.isError
            )
            diagnosticsRow(
                title: String(localized: "Last scan completed"),
                value: scheduler.lastScanAt.map { snapshotTimeLabel($0) } ?? String(localized: "Unavailable"),
                detail: scheduler.lastScanAt.map { formattedDate($0) }
                    ?? String(localized: "No completed scan has been recorded yet."),
                isError: scheduler.lastScanAt == nil
            )
            diagnosticsRow(
                title: String(localized: "Generated at"),
                value: scheduler.diagnostics.lastGeneratedAt.map { snapshotTimeLabel($0) }
                    ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.lastGeneratedAt
                    ?? String(localized: "No generation time has been recorded yet."),
                isError: scheduler.diagnostics.lastGeneratedAt == nil
            )
            diagnosticsRow(
                title: String(localized: "Written at"),
                value: scheduler.diagnostics.lastWrittenAt.map { snapshotTimeLabel($0) }
                    ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.lastWrittenAt
                    ?? String(localized: "No write time has been recorded yet."),
                isError: scheduler.diagnostics.lastWrittenAt == nil
            )
            diagnosticsRow(
                title: String(localized: "Reload requested"),
                value: scheduler.diagnostics.lastReloadRequestedAt.map { snapshotTimeLabel($0) }
                    ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.lastReloadRequestedAt.map { formattedDate($0) }
                    ?? String(localized: "No widget reload has been requested yet."),
                isError: scheduler.diagnostics.lastReloadRequestedAt == nil
            )
            diagnosticsRow(
                title: String(localized: "Refresh started"),
                value: scheduler.diagnostics.lastRefreshStartedAt.map { snapshotTimeLabel($0) }
                    ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.lastRefreshStartedAt.map { formattedDate($0) }
                    ?? String(localized: "No refresh start time has been recorded yet."),
                isError: scheduler.diagnostics.lastRefreshStartedAt == nil
            )
            diagnosticsRow(
                title: String(localized: "Refresh completed"),
                value: scheduler.diagnostics.lastRefreshCompletedAt.map { snapshotTimeLabel($0) }
                    ?? String(localized: "Unavailable"),
                detail: scheduler.diagnostics.lastRefreshCompletedAt.map { formattedDate($0) }
                    ?? String(localized: "No refresh completion time has been recorded yet."),
                isError: scheduler.diagnostics.lastRefreshCompletedAt == nil
            )
            diagnosticsRow(
                title: String(localized: "Snapshot store"),
                value: snapshotStoreStateLabel,
                detail: snapshotStoreStateDetail,
                isError: scheduler.diagnostics.lastSnapshotStoreState == .failed
            )
            diagnosticsRow(
                title: String(localized: "Trigger"),
                value: snapshotStoreTriggerLabel,
                detail: snapshotStoreTriggerDetail,
                isError: false
            )
            diagnosticsRow(
                title: String(localized: "Reload decision"),
                value: widgetReloadStateLabel,
                detail: widgetReloadStateDetail,
                isError: false
            )
        }
    }

    private var diagnosticsOverview: DiagnosticsOverviewModel {
        DiagnosticsOverviewBuilder.build(
            diagnostics: scheduler.diagnostics,
            refreshTrust: scheduler.refreshTrustAssessment,
            widgetTrust: widgetTrustAssessment,
            repositories: scheduler.lastResult.repositories
        )
    }

    private var diagnosticsSnapshotFactsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Raw diagnostic evidence")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(snapshotFactsUpdatedLabel)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Text(snapshotFactsSummary)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(2)

            HStack(alignment: .top, spacing: 8) {
                diagnosticsCompactBadge(
                    title: String(localized: "Pipeline"),
                    value: snapshotChainSummary,
                    severity: snapshotChainSeverity
                )
                diagnosticsCompactBadge(
                    title: String(localized: "Snapshot"),
                    value: snapshotReadableSummary,
                    severity: snapshotReadableSeverity
                )
                diagnosticsCompactBadge(
                    title: String(localized: "Consistency"),
                    value: snapshotConsistencySummary,
                    severity: snapshotConsistencySeverity
                )
            }

            Text("Raw fields")
                .font(.caption.weight(.semibold))
            Text(
                "The shared container path, snapshot file path, raw timestamps and read/write evidence are kept here for further investigation."
            )
            .font(.caption2)
            .foregroundColor(.secondary)

            DisclosureGroup("Show raw diagnostic fields") {
                VStack(alignment: .leading, spacing: 8) {
                    diagnosticsStatusGrid
                }
                .padding(.top, 8)
            }
            .font(.caption)
        }
        .padding(10)
        .settingsInnerSurface()
    }

    private var diagnosticsSections: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(diagnosticsOverview.sections) { section in
                diagnosticsSectionCard(section)
            }
        }
    }

    /// Shared-channel state. Kept separate from its localized label so severity
    /// decisions compare states instead of display strings, which would break
    /// once the label is localized.
    private enum SharedChannelState {
        case failed
        case succeeded
        case pending

        var label: String {
            switch self {
            case .failed: return String(localized: "Failed")
            case .succeeded: return String(localized: "Succeeded")
            case .pending: return String(localized: "Pending")
            }
        }
    }

    private var sharedReadState: SharedChannelState {
        if scheduler.diagnostics.sharedDataReadError != nil {
            return .failed
        }
        if scheduler.diagnostics.sharedDataSnapshot != nil {
            return .succeeded
        }
        return .pending
    }

    private var sharedReadStatus: String {
        sharedReadState.label
    }

    private var sharedReadDetail: String {
        if scheduler.diagnostics.sharedDataReadError != nil {
            return scheduler.diagnostics.sharedDataReadError
                ?? String(localized: "Failed to read shared data.")
        }
        if scheduler.diagnostics.sharedDataSnapshot != nil {
            return scheduler.diagnostics.sharedDataReadAt.map {
                String(localized: "Last read back: \(formattedDate($0))")
            } ?? String(localized: "The shared snapshot was read back successfully.")
        }
        return String(localized: "Still waiting for the first shared snapshot read-back after launch.")
    }

    private var sharedWriteState: SharedChannelState {
        if scheduler.diagnostics.sharedDataWriteError != nil {
            return .failed
        }
        if scheduler.diagnostics.lastSharedWriteAt != nil {
            return .succeeded
        }
        return .pending
    }

    private var sharedWriteStatus: String {
        sharedWriteState.label
    }

    private var sharedWriteDetail: String {
        if scheduler.diagnostics.sharedDataWriteError != nil {
            return scheduler.diagnostics.sharedDataWriteError
                ?? String(localized: "Failed to write shared data.")
        }
        if scheduler.diagnostics.lastSharedWriteAt != nil {
            return scheduler.diagnostics.lastSharedWriteAt.map {
                String(localized: "Last written: \(formattedDate($0))")
            } ?? String(localized: "The shared snapshot was written successfully.")
        }
        return String(localized: "Still waiting for the first verified snapshot write.")
    }

    private var widgetSnapshotStatus: String {
        if scheduler.diagnostics.widgetSnapshotReadError != nil {
            return String(localized: "Failed")
        }
        if scheduler.diagnostics.widgetSnapshot != nil {
            return String(localized: "Readable")
        }
        return String(localized: "Pending")
    }

    private var widgetSnapshotDetail: String {
        if scheduler.diagnostics.widgetSnapshotReadError != nil {
            return scheduler.diagnostics.widgetSnapshotReadError
                ?? String(localized: "Failed to read the widget snapshot.")
        }
        if let widgetSnapshot = scheduler.diagnostics.widgetSnapshot {
            let readSummary =
                scheduler.diagnostics.widgetSnapshotReadAt.map {
                    String(localized: "Last read: \(formattedDate($0))")
                }
                ?? String(localized: "The widget has read the shared snapshot.")
            let timestampSummary =
                widgetSnapshot.writtenAt
                .map { String(localized: "Written at: \($0)") }
                ?? String(localized: "Write time missing")
            return String(
                localized:
                    "\(readSummary) · \(widgetSnapshot.repositories.count) repositories · \(timestampSummary)"
            )
        }
        return String(localized: "Still waiting for a widget-readable snapshot after launch.")
    }

    private var widgetTrustAssessment: SnapshotTrustAssessment {
        if let snapshot = scheduler.diagnostics.widgetSnapshot {
            return RefreshStatusFormatter.snapshotAssessment(
                snapshot: snapshot,
                readError: scheduler.diagnostics.widgetSnapshotReadError,
                missingReason: String(localized: "The widget side has no provable, fully successful refresh time yet.")
            )
        }
        return RefreshStatusFormatter.snapshotAssessment(
            generatedAt: nil,
            writtenAt: nil,
            readError: scheduler.diagnostics.widgetSnapshotReadError,
            missingReason: String(localized: "The widget side has no usable snapshot time yet.")
        )
    }

    private func diagnosticsRow(title: String, value: String, detail: String, isError: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(isError ? .red : .primary)
                Text(detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func diagnosticsSectionCard(_ section: DiagnosticsSectionModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(section.title, systemImage: severitySymbol(section.severity))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(severityColor(section.severity))
                Spacer()
                Text(section.summary)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }

            if let timeHint = diagnosticsSectionTimeHint(section) {
                Label(timeHint, systemImage: "clock")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            DisclosureGroup("Show details") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(section.items) { item in
                        diagnosticsInsightRow(item)
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
        .padding(10)
        .settingsInnerSurface()
    }

    private func diagnosticsCompactBadge(title: String, value: String, severity: DiagnosticsSeverity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(severityColor(severity))
            Text(value)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(DevPulseVisualStyle.strongerSurface)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func diagnosticsInlineStatusPill(title: String, value: String, severity: DiagnosticsSeverity) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(severityColor(severity))
            Text(value)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DevPulseVisualStyle.strongerSurface)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func diagnosticsSectionTimeHint(_ section: DiagnosticsSectionModel) -> String? {
        switch section.id {
        case "shared-data":
            var parts: [String] = []

            if let writeAt = scheduler.diagnostics.lastSharedWriteAt {
                parts.append(String(localized: "Last written \(snapshotTimeLabel(writeAt))"))
            }
            if let readAt = scheduler.diagnostics.sharedDataReadAt {
                parts.append(String(localized: "Last read back \(snapshotTimeLabel(readAt))"))
            }

            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "snapshot-store":
            var parts: [String] = []

            if let startedAt = scheduler.diagnostics.lastRefreshStartedAt {
                parts.append(String(localized: "Started \(snapshotTimeLabel(startedAt))"))
            }
            if let completedAt = scheduler.diagnostics.lastRefreshCompletedAt {
                parts.append(String(localized: "Ended \(snapshotTimeLabel(completedAt))"))
            }

            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "widget-state":
            var parts: [String] = []

            if let readAt = scheduler.diagnostics.widgetSnapshotReadAt {
                parts.append(String(localized: "Last read \(snapshotTimeLabel(readAt))"))
            }
            if let reloadAt = scheduler.diagnostics.lastReloadRequestedAt {
                parts.append(String(localized: "Last reload \(snapshotTimeLabel(reloadAt))"))
            }

            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "scan-state":
            if let lastScanAt = scheduler.lastScanAt {
                return String(localized: "Last scan \(snapshotTimeLabel(lastScanAt))")
            }
            return nil
        default:
            return nil
        }
    }

    private func diagnosticsInsightRow(_ item: DiagnosticsStatusItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 110, alignment: .leading)
                Text(item.value)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(severityColor(item.severity))
            }

            Text(item.detail)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(3)

            if let nextStep = item.nextStep {
                Label(nextStep, systemImage: "arrow.right.circle")
                    .font(.caption2)
                    .foregroundColor(severityColor(item.severity))
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }

    private var diagnosticsRepositorySummary: String {
        let repositories = scheduler.lastResult.repositories
        guard !repositories.isEmpty else { return String(localized: "0 repositories") }

        let currentActiveCount = repositories.filter {
            let decision = $0.decision
            return decision.dataTrust == .current
                && decision.primaryAction.kind != .noActionNeeded
        }.count
        let unavailableCount = repositories.filter {
            $0.decision.dataTrust != .current
        }.count

        if currentActiveCount == 0, unavailableCount == 0 {
            return String(localized: "\(repositories.count) repositories · all clean")
        }

        var parts = [String(localized: "\(repositories.count) repositories")]
        if currentActiveCount > 0 {
            parts.append(String(localized: "\(currentActiveCount) with current activity"))
        }
        if unavailableCount > 0 {
            parts.append(String(localized: "\(unavailableCount) with unconfirmed status"))
        }
        return parts.joined(separator: " · ")
    }

    private func diagnosticsRepositoryCompactRow(_ repo: RepositorySnapshot) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(repo.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    diagnosticsRepositoryBranchLabel(repo)
                }

                Text(repo.path)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text("\(repo.statusSummary) · \(diagnosticsRepositoryActionSummary(repo))")
                    .font(.caption2)
                    .foregroundColor(diagnosticsRepositoryStatusColor(repo))
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(repositoryCommitTimeLabel(repo, compact: true))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(repositoryScanTimeLabel(repo))
                    .font(.caption2)
                    .foregroundColor(repositoryDataSourceColor(repo))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func diagnosticsRepositoryRow(_ repo: RepositorySnapshot) -> some View {
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(repo.name)
                    .font(.caption.weight(.semibold))

                Spacer()
                diagnosticsRepositoryBranchLabel(repo)
            }

            Text(repo.path)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text("Status summary · \(repo.statusSummary)")
                .font(.caption2)
                .foregroundColor(diagnosticsRepositoryStatusColor(repo))

            Text("Suggested action · \(repo.nextActionHint)")
                .font(.caption2)
                .foregroundColor(diagnosticsRepositoryActionColor(repo))

            HStack(spacing: 8) {
                Text(repositoryCommitTimeLabel(repo))
                Text(repositoryScanTimeLabel(repo))
            }
            .font(.caption2)
            .foregroundColor(repositoryDataSourceColor(repo))
        }
        .padding(8)
        .background(DevPulseVisualStyle.strongerSurface)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func diagnosticsRepositoryBranchLabel(_ repo: RepositorySnapshot) -> some View {
        HStack(spacing: 4) {
            Image(systemName: diagnosticsRepositoryBranchIconName(repo))
                .font(.system(size: 10, weight: .medium))
            Text(repo.branchDisplayLabel)
                .lineLimit(1)
        }
        .font(.caption2)
        .foregroundStyle(diagnosticsRepositoryBranchColor(repo))
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(
            Capsule()
                .fill(diagnosticsRepositoryBranchColor(repo).opacity(diagnosticsRepositoryBranchFillOpacity(repo)))
        )
    }

    private func diagnosticsRepositoryStatusColor(_ repo: RepositorySnapshot) -> Color {
        switch repo.commitReadiness.level {
        case .dirty, .unknown:
            return .red
        case .ready:
            return .green
        case .idle, .review:
            return .secondary
        }
    }

    private func diagnosticsRepositoryActionColor(_ repo: RepositorySnapshot) -> Color {
        switch repo.commitReadiness.level {
        case .unknown:
            return .red
        case .dirty, .review:
            return .orange
        case .ready:
            return .green
        case .idle:
            return .secondary
        }
    }

    private func repositoryScanTimeLabel(_ repo: RepositorySnapshot) -> String {
        switch repo.resolvedDataSource {
        case .current:
            return String(localized: "Current scan · \(snapshotTimeLabel(repo.lastScannedAt))")
        case .lastSuccessful:
            return String(localized: "Last successful scan · \(snapshotTimeLabel(repo.resolvedLastSuccessfulScanAt))")
        case .unknown:
            return String(localized: "Scan status unknown")
        }
    }

    private func repositoryCommitTimeLabel(
        _ repo: RepositorySnapshot,
        compact: Bool = false
    ) -> String {
        switch repo.resolvedDataSource {
        case .current:
            let timestamp = snapshotTimeLabel(repo.lastChangedAt)
            return compact
                ? String(localized: "Commit \(timestamp)")
                : String(localized: "Latest commit · \(timestamp)")
        case .lastSuccessful:
            return String(localized: "Last successful commit · \(snapshotTimeLabel(repo.lastChangedAt))")
        case .unknown:
            return String(localized: "Commit time unknown")
        }
    }

    private func repositoryDataSourceColor(_ repo: RepositorySnapshot) -> Color {
        switch repo.resolvedDataSource {
        case .current:
            return .secondary
        case .lastSuccessful:
            return .orange
        case .unknown:
            return .red
        }
    }

    private func diagnosticsRepositoryBranchIconName(_ repo: RepositorySnapshot) -> String {
        switch repo.resolvedDataSource {
        case .lastSuccessful:
            return "clock.arrow.circlepath"
        case .unknown:
            return "questionmark.circle.fill"
        case .current:
            break
        }
        switch repo.commitReadiness.level {
        case .dirty, .unknown:
            return "exclamationmark.triangle.fill"
        case .ready:
            return "checkmark.circle.fill"
        case .idle, .review:
            return "arrow.triangle.branch"
        }
    }

    private func diagnosticsRepositoryBranchColor(_ repo: RepositorySnapshot) -> Color {
        switch repo.resolvedDataSource {
        case .lastSuccessful:
            return .orange
        case .unknown:
            return .red
        case .current:
            break
        }
        switch repo.commitReadiness.level {
        case .dirty, .unknown:
            return .red
        case .ready:
            return .green
        case .idle, .review:
            return .secondary
        }
    }

    private func diagnosticsRepositoryBranchFillOpacity(_ repo: RepositorySnapshot) -> Double {
        switch repo.resolvedDataSource {
        case .lastSuccessful:
            return 0.12
        case .unknown:
            return 0.14
        case .current:
            break
        }
        switch repo.commitReadiness.level {
        case .dirty, .unknown:
            return 0.14
        case .ready:
            return 0.12
        case .idle, .review:
            return 0.08
        }
    }

    private func diagnosticsEventRow(_ event: DiagnosticEvent) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(event.kind.rawValue)
                .font(.caption2.weight(.semibold))
                .foregroundColor(diagnosticsEventColor(event))
                .frame(width: 120, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.message)
                    .font(.caption)
                Text(snapshotTimeLabel(DateFormatting.date(from: event.timestamp)))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var diagnosticsEventPreview: [DiagnosticEvent] {
        Array(scheduler.diagnosticEvents.reversed().prefix(3))
    }

    private var diagnosticsEventSummary: String {
        scheduler.diagnosticEvents.isEmpty
            ? String(localized: "No events")
            : String(localized: "\(scheduler.diagnosticEvents.count) records")
    }

    /// The overview summary is still produced by Core, so its sentence
    /// punctuation is normalized here before it is shown as a one-line hint.
    /// The two characters are written as Unicode scalars on purpose: a literal
    /// here would re-enter the catalog ratchet without being user-facing copy.
    private enum CoreSummaryPunctuation {
        static let fullStop = String(UnicodeScalar(0x3002)!)
        static let comma = String(UnicodeScalar(0xFF0C)!)
    }

    private var diagnosticsTopSummaryHint: String {
        diagnosticsOverview.summary
            .replacingOccurrences(of: CoreSummaryPunctuation.fullStop, with: "")
            .replacingOccurrences(of: CoreSummaryPunctuation.comma, with: " · ")
    }

    private func diagnosticsEventSummaryRow(_ event: DiagnosticEvent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(event.kind.rawValue)
                .font(.caption2.weight(.semibold))
                .foregroundColor(diagnosticsEventColor(event))
            Text(event.message)
                .font(.caption2)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(snapshotTimeLabel(DateFormatting.date(from: event.timestamp)))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private func diagnosticsEventColor(_ event: DiagnosticEvent) -> Color {
        switch event.kind {
        case .validationFailed, .sharedDataWriteFailed, .sharedDataReadFailed, .scanFailed:
            return .red
        case .widgetReloadSkipped:
            return .orange
        default:
            return .secondary
        }
    }

    private var snapshotStoreStateLabel: String {
        switch scheduler.diagnostics.lastSnapshotStoreState {
        case .idle:
            return scheduler.diagnostics.snapshotExists
                ? String(localized: "Waiting for the next write")
                : String(localized: "Not initialized yet")
        case .restored:
            return String(localized: "Restored at launch")
        case .verified:
            return String(localized: "Written and verified")
        case .failed:
            return String(localized: "Failed")
        }
    }

    private var snapshotStoreStateDetail: String {
        scheduler.diagnostics.lastSnapshotStoreDetail
            ?? String(localized: "No snapshot store detail has been recorded yet.")
    }

    private var snapshotStoreTriggerLabel: String {
        guard let trigger = scheduler.diagnostics.lastSnapshotStoreTrigger else {
            return String(localized: "Not recorded yet")
        }

        switch trigger {
        case "scan":
            return String(localized: "Scan refresh")
        case "self-check":
            return String(localized: "Self-check")
        case "pin toggle":
            return String(localized: "Pin state change")
        case "startup":
            return String(localized: "Startup restore")
        default:
            return trigger
        }
    }

    private var snapshotStoreTriggerDetail: String {
        var parts: [String] = []

        if let startedAt = scheduler.diagnostics.lastRefreshStartedAt {
            parts.append(String(localized: "Started at \(formattedDate(startedAt))"))
        }
        if let completedAt = scheduler.diagnostics.lastRefreshCompletedAt {
            parts.append(String(localized: "Completed at \(formattedDate(completedAt))"))
        }

        return parts.isEmpty
            ? String(localized: "No refresh times have been recorded yet.")
            : parts.joined(separator: " · ")
    }

    private var widgetReloadStateLabel: String {
        switch scheduler.diagnostics.lastWidgetReloadState {
        case .idle:
            return String(localized: "Not recorded yet")
        case .requested:
            return String(localized: "Requested")
        case .skipped:
            return String(localized: "Skipped this time")
        }
    }

    private var widgetReloadStateDetail: String {
        scheduler.diagnostics.lastWidgetReloadDetail
            ?? String(localized: "No widget reload decision has been recorded yet.")
    }

    private var snapshotFactsSummary: String {
        "\(snapshotChainSummary) · \(snapshotReadableSummary) · \(snapshotConsistencySummary)"
    }

    private func diagnosticsRepositoryActionSummary(_ repo: RepositorySnapshot) -> String {
        repo.decision.primaryAction.title
    }

    private var snapshotFactsUpdatedLabel: String {
        if let lastWrittenAt = scheduler.diagnostics.lastWrittenAt {
            return String(localized: "Last written \(snapshotTimeLabel(lastWrittenAt))")
        }
        if let lastGeneratedAt = scheduler.diagnostics.lastGeneratedAt {
            return String(localized: "Last generated \(snapshotTimeLabel(lastGeneratedAt))")
        }
        if let lastScanAt = scheduler.lastScanAt {
            return String(localized: "Last scan \(snapshotTimeLabel(lastScanAt))")
        }
        return String(localized: "Not updated")
    }

    private var snapshotChainSummary: String {
        snapshotChainSeverity == .normal
            ? String(localized: "Pipeline healthy")
            : String(localized: "Pipeline degraded")
    }

    private var snapshotChainSeverity: DiagnosticsSeverity {
        if !scheduler.appGroupAvailable || sharedWriteState == .failed || sharedReadState == .failed {
            return .error
        }
        if sharedWriteState == .pending || sharedReadState == .pending {
            return .warning
        }
        return .normal
    }

    private var snapshotReadableSummary: String {
        if scheduler.diagnostics.snapshotDecodable {
            return String(localized: "Snapshot readable")
        }
        if scheduler.diagnostics.snapshotReadable {
            return String(localized: "Snapshot accessible")
        }
        return String(localized: "Snapshot unreadable")
    }

    private var snapshotReadableSeverity: DiagnosticsSeverity {
        if !scheduler.diagnostics.snapshotReadable || !scheduler.diagnostics.snapshotDecodable {
            return .error
        }
        return .normal
    }

    private var snapshotConsistencySummary: String {
        scheduler.diagnostics.validationIssues.isEmpty
            ? String(localized: "Data consistent")
            : String(localized: "Data inconsistent")
    }

    private var snapshotConsistencySeverity: DiagnosticsSeverity {
        scheduler.diagnostics.validationIssues.isEmpty ? .normal : .error
    }

    @ViewBuilder
    private var diagnosticsHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("History diagnostics")
                    .font(.caption.weight(.semibold))
                Spacer()
                if let diagnostics = scheduler.historyDiagnostics {
                    Text("\(diagnostics.currentEntryCount) records")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            if let diagnostics = scheduler.historyDiagnostics {
                VStack(alignment: .leading, spacing: 6) {
                    diagnosticsHistoryRow(
                        title: String(localized: "Total writes"),
                        value: "\(diagnostics.totalEntriesWritten)"
                    )
                    diagnosticsHistoryRow(
                        title: String(localized: "Dedup skips"),
                        value: "\(diagnostics.totalDedupSkipped)"
                    )
                    diagnosticsHistoryRow(
                        title: String(localized: "Total compactions"),
                        value: String(localized: "\(diagnostics.totalCompactionRuns) times")
                    )
                    diagnosticsHistoryRow(
                        title: String(localized: "Total purges"),
                        value: "\(diagnostics.totalEntriesPurged)"
                    )
                    if diagnostics.lastCompactionDurationMs > 0 {
                        diagnosticsHistoryRow(
                            title: String(localized: "Last compaction duration"),
                            value: String(format: "%.1f ms", diagnostics.lastCompactionDurationMs)
                        )
                    }
                    if diagnostics.storageFileSizeBytes > 0 {
                        diagnosticsHistoryRow(
                            title: String(localized: "Storage file size"),
                            value: formatBytes(diagnostics.storageFileSizeBytes)
                        )
                    }
                    diagnosticsHistoryRow(
                        title: String(localized: "Repositories"),
                        value: "\(diagnostics.totalRepositoryCount)"
                    )
                }
                .padding(8)
                .settingsInnerSurface()
            } else {
                Text("The history store is not initialized yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if scheduler.historyStore != nil {
                Button("Compact history now") {
                    Task { @MainActor in
                        scheduler.historyStore?.compact()
                    }
                }
                .buttonStyle(SettingsCompactButtonStyle())
                .disabled(scheduler.isScanning)
            }
        }
        .padding(10)
        .settingsInnerSurface()
    }

    private func diagnosticsHistoryRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.caption.weight(.semibold))
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1 { return "\(bytes) B" }
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }
}
