import SwiftUI

extension SettingsView {
    // MARK: - Diagnostics

    var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                settingsSectionHeader(
                    title: "状态诊断",
                    subtitle: "查看共享快照、Widget 与扫描链路的运行状态。",
                    systemImage: "stethoscope"
                )
                Spacer()
                Button(action: { scheduler.scanNow() }) {
                    Label(
                        scheduler.isScanning ? "刷新中…" : "刷新数据",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .buttonStyle(SettingsCompactButtonStyle())
                .disabled(scheduler.isScanning)
            }

            DisclosureGroup("查看诊断明细") {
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
                Text("当前仓库")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(diagnosticsRepositorySummary)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if scheduler.lastResult.repositories.isEmpty {
                Text("最近一次快照里还没有仓库。")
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
                Text("最近事件")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(diagnosticsEventSummary)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if scheduler.diagnosticEvents.isEmpty {
                Text("还没有诊断事件。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(diagnosticsEventPreview) { event in
                        diagnosticsEventSummaryRow(event)
                    }

                    if scheduler.diagnosticEvents.count > diagnosticsEventPreview.count {
                        DisclosureGroup("查看完整事件日志") {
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
                    title: "共享链路",
                    value: diagnosticsOverview.sections.first(where: { $0.id == "shared-data" })?.summary ?? "暂不可用",
                    severity: diagnosticsOverview.sections.first(where: { $0.id == "shared-data" })?.severity
                        ?? .warning
                )
                diagnosticsInlineStatusPill(
                    title: "小组件",
                    value: diagnosticsOverview.sections.first(where: { $0.id == "widget-state" })?.summary ?? "暂不可用",
                    severity: diagnosticsOverview.sections.first(where: { $0.id == "widget-state" })?.severity
                        ?? .warning
                )
                diagnosticsInlineStatusPill(
                    title: "扫描状态",
                    value: diagnosticsOverview.sections.first(where: { $0.id == "scan-state" })?.summary ?? "暂不可用",
                    severity: diagnosticsOverview.sections.first(where: { $0.id == "scan-state" })?.severity ?? .warning
                )
            }
        }
        .padding(8)
        .background(severityBackground(diagnosticsOverview.severity))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var diagnosticsScanRootsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("扫描根目录")
                .font(.caption.weight(.semibold))

            if scheduler.diagnostics.scanRoots.isEmpty {
                Text("当前没有可访问的扫描根目录。")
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
                title: "主应用标识",
                value: scheduler.diagnostics.appBundleIdentifier,
                detail: "主应用的标识符。",
                isError: false
            )
            diagnosticsRow(
                title: "小组件标识",
                value: scheduler.diagnostics.widgetBundleIdentifier,
                detail: "小组件扩展的标识符。",
                isError: false
            )
            diagnosticsRow(
                title: "共享组",
                value: scheduler.diagnostics.appGroupIdentifier,
                detail: scheduler.diagnostics.appGroupContainerPath ?? "当前拿不到共享组容器路径。",
                isError: !scheduler.appGroupAvailable
            )
            diagnosticsRow(
                title: "共享容器",
                value: scheduler.diagnostics.appGroupContainerPath ?? "不可用",
                detail: scheduler.diagnostics.appGroupAvailable ? "当前解析到的共享组容器路径。" : "检查权限声明与签名配置。",
                isError: !scheduler.appGroupAvailable
            )
            diagnosticsRow(
                title: "快照文件",
                value: scheduler.diagnostics.snapshotFilePath ?? "不可用",
                detail: scheduler.diagnostics.snapshotExists
                    ? "共享 `repositories.json` 已存在。" : "共享 `repositories.json` 缺失。",
                isError: !scheduler.diagnostics.snapshotExists
            )
            diagnosticsRow(
                title: "快照存在",
                value: scheduler.diagnostics.snapshotExists ? "是" : "否",
                detail: scheduler.diagnostics.snapshotFilePath ?? "还没有解析到快照路径。",
                isError: !scheduler.diagnostics.snapshotExists
            )
            diagnosticsRow(
                title: "快照可读",
                value: scheduler.diagnostics.snapshotReadable ? "是" : "否",
                detail: scheduler.diagnostics.snapshotReadable ? "主 App 可以读取该文件。" : "主 App 目前无法读取该文件。",
                isError: !scheduler.diagnostics.snapshotReadable
            )
            diagnosticsRow(
                title: "快照可写",
                value: scheduler.diagnostics.snapshotWritable ? "是" : "否",
                detail: scheduler.diagnostics.snapshotWritable ? "文件或容器当前可写。" : "文件或容器当前不可写。",
                isError: !scheduler.diagnostics.snapshotWritable
            )
            diagnosticsRow(
                title: "快照可解码",
                value: scheduler.diagnostics.snapshotDecodable ? "是" : "否",
                detail: scheduler.diagnostics.snapshotDecodable
                    ? "共享快照已成功解码。" : (scheduler.diagnostics.sharedDataReadError ?? "共享快照尚未成功解码。"),
                isError: !scheduler.diagnostics.snapshotDecodable
            )
            diagnosticsRow(
                title: "共享读回",
                value: sharedReadStatus,
                detail: sharedReadDetail,
                isError: sharedReadStatus == "失败"
            )
            diagnosticsRow(
                title: "共享写入",
                value: sharedWriteStatus,
                detail: sharedWriteDetail,
                isError: sharedWriteStatus == "失败"
            )
            diagnosticsRow(
                title: "小组件快照",
                value: widgetSnapshotStatus,
                detail: widgetSnapshotDetail,
                isError: widgetSnapshotStatus == "失败"
            )
            diagnosticsRow(
                title: "一致性校验",
                value: scheduler.diagnostics.validationIssues.isEmpty ? "通过" : "不一致",
                detail: scheduler.diagnostics.validationIssues.isEmpty
                    ? "主应用、共享数据与小组件可读快照当前一致。" : scheduler.diagnostics.validationIssues.joined(separator: " "),
                isError: !scheduler.diagnostics.validationIssues.isEmpty
            )
            diagnosticsRow(
                title: "刷新可信度",
                value: scheduler.refreshTrustAssessment.title,
                detail: scheduler.refreshTrustAssessment.basis,
                isError: scheduler.refreshTrustAssessment.isError
            )
            diagnosticsRow(
                title: "小组件可信度",
                value: widgetTrustAssessment.title,
                detail: widgetTrustAssessment.basis,
                isError: widgetTrustAssessment.isError
            )
            diagnosticsRow(
                title: "最近扫描完成",
                value: scheduler.lastScanAt.map { snapshotTimeLabel($0) } ?? "不可用",
                detail: scheduler.lastScanAt.map { formattedDate($0) } ?? "还没有扫描完成记录。",
                isError: scheduler.lastScanAt == nil
            )
            diagnosticsRow(
                title: "生成时间",
                value: scheduler.diagnostics.lastGeneratedAt.map { snapshotTimeLabel($0) } ?? "不可用",
                detail: scheduler.diagnostics.lastGeneratedAt ?? "还没有记录生成时间。",
                isError: scheduler.diagnostics.lastGeneratedAt == nil
            )
            diagnosticsRow(
                title: "写入时间",
                value: scheduler.diagnostics.lastWrittenAt.map { snapshotTimeLabel($0) } ?? "不可用",
                detail: scheduler.diagnostics.lastWrittenAt ?? "还没有记录写入时间。",
                isError: scheduler.diagnostics.lastWrittenAt == nil
            )
            diagnosticsRow(
                title: "请求重载",
                value: scheduler.diagnostics.lastReloadRequestedAt.map { snapshotTimeLabel($0) } ?? "不可用",
                detail: scheduler.diagnostics.lastReloadRequestedAt.map { formattedDate($0) } ?? "还没有请求过小组件重载。",
                isError: scheduler.diagnostics.lastReloadRequestedAt == nil
            )
            diagnosticsRow(
                title: "刷新开始",
                value: scheduler.diagnostics.lastRefreshStartedAt.map { snapshotTimeLabel($0) } ?? "不可用",
                detail: scheduler.diagnostics.lastRefreshStartedAt.map { formattedDate($0) } ?? "还没有刷新开始时间记录。",
                isError: scheduler.diagnostics.lastRefreshStartedAt == nil
            )
            diagnosticsRow(
                title: "刷新完成",
                value: scheduler.diagnostics.lastRefreshCompletedAt.map { snapshotTimeLabel($0) } ?? "不可用",
                detail: scheduler.diagnostics.lastRefreshCompletedAt.map { formattedDate($0) } ?? "还没有刷新完成时间记录。",
                isError: scheduler.diagnostics.lastRefreshCompletedAt == nil
            )
            diagnosticsRow(
                title: "快照存储",
                value: snapshotStoreStateLabel,
                detail: snapshotStoreStateDetail,
                isError: scheduler.diagnostics.lastSnapshotStoreState == .failed
            )
            diagnosticsRow(
                title: "触发来源",
                value: snapshotStoreTriggerLabel,
                detail: snapshotStoreTriggerDetail,
                isError: false
            )
            diagnosticsRow(
                title: "重载决策",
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
                Text("原始诊断证据")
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
                    title: "链路",
                    value: snapshotChainSummary,
                    severity: snapshotChainSeverity
                )
                diagnosticsCompactBadge(
                    title: "快照",
                    value: snapshotReadableSummary,
                    severity: snapshotReadableSeverity
                )
                diagnosticsCompactBadge(
                    title: "一致性",
                    value: snapshotConsistencySummary,
                    severity: snapshotConsistencySeverity
                )
            }

            Text("原始字段")
                .font(.caption.weight(.semibold))
            Text("共享容器路径、快照文件路径、原始时间戳与读写证据都保留在这里，用于进一步排查。")
                .font(.caption2)
                .foregroundColor(.secondary)

            DisclosureGroup("查看原始诊断字段") {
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

    private var sharedReadStatus: String {
        if scheduler.diagnostics.sharedDataReadError != nil {
            return "失败"
        }
        if scheduler.diagnostics.sharedDataSnapshot != nil {
            return "成功"
        }
        return "等待中"
    }

    private var sharedReadDetail: String {
        if scheduler.diagnostics.sharedDataReadError != nil {
            return scheduler.diagnostics.sharedDataReadError ?? "共享数据读取失败。"
        }
        if scheduler.diagnostics.sharedDataSnapshot != nil {
            return scheduler.diagnostics.sharedDataReadAt.map { "最近读回：\(formattedDate($0))" }
                ?? "共享快照已成功读回。"
        }
        return "启动后还在等待第一次共享快照读回。"
    }

    private var sharedWriteStatus: String {
        if scheduler.diagnostics.sharedDataWriteError != nil {
            return "失败"
        }
        if scheduler.diagnostics.lastSharedWriteAt != nil {
            return "成功"
        }
        return "等待中"
    }

    private var sharedWriteDetail: String {
        if scheduler.diagnostics.sharedDataWriteError != nil {
            return scheduler.diagnostics.sharedDataWriteError ?? "共享数据写入失败。"
        }
        if scheduler.diagnostics.lastSharedWriteAt != nil {
            return scheduler.diagnostics.lastSharedWriteAt.map { "最近写入：\(formattedDate($0))" }
                ?? "共享快照已成功写入。"
        }
        return "还在等待第一次已校验的快照写入。"
    }

    private var widgetSnapshotStatus: String {
        if scheduler.diagnostics.widgetSnapshotReadError != nil {
            return "失败"
        }
        if scheduler.diagnostics.widgetSnapshot != nil {
            return "可读取"
        }
        return "等待中"
    }

    private var widgetSnapshotDetail: String {
        if scheduler.diagnostics.widgetSnapshotReadError != nil {
            return scheduler.diagnostics.widgetSnapshotReadError ?? "小组件快照读取失败。"
        }
        if let widgetSnapshot = scheduler.diagnostics.widgetSnapshot {
            let readSummary =
                scheduler.diagnostics.widgetSnapshotReadAt.map { "最近读取：\(formattedDate($0))" }
                ?? "小组件已读到共享快照。"
            let timestampSummary =
                widgetSnapshot.writtenAt
                .map { "写入时间：\($0)" }
                ?? "写入时间缺失"
            return "\(readSummary) · 仓库 \(widgetSnapshot.repositories.count) 个 · \(timestampSummary)"
        }
        return "启动后还在等待小组件可读快照。"
    }

    private var widgetTrustAssessment: SnapshotTrustAssessment {
        if let snapshot = scheduler.diagnostics.widgetSnapshot {
            return RefreshStatusFormatter.snapshotAssessment(
                snapshot: snapshot,
                readError: scheduler.diagnostics.widgetSnapshotReadError,
                missingReason: "小组件侧还没有拿到可证明的完整成功刷新时间。"
            )
        }
        return RefreshStatusFormatter.snapshotAssessment(
            generatedAt: nil,
            writtenAt: nil,
            readError: scheduler.diagnostics.widgetSnapshotReadError,
            missingReason: "小组件侧还没有拿到可用快照时间。"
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

            DisclosureGroup("查看明细") {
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
                parts.append("最近写入 \(snapshotTimeLabel(writeAt))")
            }
            if let readAt = scheduler.diagnostics.sharedDataReadAt {
                parts.append("最近读回 \(snapshotTimeLabel(readAt))")
            }

            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "snapshot-store":
            var parts: [String] = []

            if let startedAt = scheduler.diagnostics.lastRefreshStartedAt {
                parts.append("开始 \(snapshotTimeLabel(startedAt))")
            }
            if let completedAt = scheduler.diagnostics.lastRefreshCompletedAt {
                parts.append("结束 \(snapshotTimeLabel(completedAt))")
            }

            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "widget-state":
            var parts: [String] = []

            if let readAt = scheduler.diagnostics.widgetSnapshotReadAt {
                parts.append("最近读取 \(snapshotTimeLabel(readAt))")
            }
            if let reloadAt = scheduler.diagnostics.lastReloadRequestedAt {
                parts.append("最近重载 \(snapshotTimeLabel(reloadAt))")
            }

            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "scan-state":
            if let lastScanAt = scheduler.lastScanAt {
                return "最近扫描 \(snapshotTimeLabel(lastScanAt))"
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
        guard !repositories.isEmpty else { return "0 个仓库" }

        let currentActiveCount = repositories.filter {
            let decision = $0.decision
            return decision.dataTrust == .current
                && decision.primaryAction.kind != .noActionNeeded
        }.count
        let unavailableCount = repositories.filter {
            $0.decision.dataTrust != .current
        }.count

        if currentActiveCount == 0, unavailableCount == 0 {
            return "\(repositories.count) 个仓库 · 全部干净"
        }

        var parts = ["\(repositories.count) 个仓库"]
        if currentActiveCount > 0 {
            parts.append("\(currentActiveCount) 个当前有活动")
        }
        if unavailableCount > 0 {
            parts.append("\(unavailableCount) 个状态待确认")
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

            Text("状态摘要 · \(repo.statusSummary)")
                .font(.caption2)
                .foregroundColor(diagnosticsRepositoryStatusColor(repo))

            Text("建议动作 · \(repo.nextActionHint)")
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
            return "当前扫描 · \(snapshotTimeLabel(repo.lastScannedAt))"
        case .lastSuccessful:
            return "上次成功扫描 · \(snapshotTimeLabel(repo.resolvedLastSuccessfulScanAt))"
        case .unknown:
            return "扫描状态未知"
        }
    }

    private func repositoryCommitTimeLabel(
        _ repo: RepositorySnapshot,
        compact: Bool = false
    ) -> String {
        switch repo.resolvedDataSource {
        case .current:
            let prefix = compact ? "提交" : "最近提交 ·"
            return "\(prefix) \(snapshotTimeLabel(repo.lastChangedAt))"
        case .lastSuccessful:
            return "上次成功提交 · \(snapshotTimeLabel(repo.lastChangedAt))"
        case .unknown:
            return "提交时间未知"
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
        scheduler.diagnosticEvents.isEmpty ? "无事件" : "\(scheduler.diagnosticEvents.count) 条记录"
    }

    private var diagnosticsTopSummaryHint: String {
        diagnosticsOverview.summary
            .replacingOccurrences(of: "。", with: "")
            .replacingOccurrences(of: "，", with: " · ")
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
            return scheduler.diagnostics.snapshotExists ? "等待下一次写入" : "尚未初始化"
        case .restored:
            return "启动时已恢复"
        case .verified:
            return "写入并校验成功"
        case .failed:
            return "失败"
        }
    }

    private var snapshotStoreStateDetail: String {
        scheduler.diagnostics.lastSnapshotStoreDetail
            ?? "还没有快照存储明细记录。"
    }

    private var snapshotStoreTriggerLabel: String {
        guard let trigger = scheduler.diagnostics.lastSnapshotStoreTrigger else {
            return "尚未记录"
        }

        switch trigger {
        case "scan":
            return "扫描刷新"
        case "self-check":
            return "自检"
        case "pin toggle":
            return "置顶状态变更"
        case "startup":
            return "启动恢复"
        default:
            return trigger
        }
    }

    private var snapshotStoreTriggerDetail: String {
        var parts: [String] = []

        if let startedAt = scheduler.diagnostics.lastRefreshStartedAt {
            parts.append("开始于 \(formattedDate(startedAt))")
        }
        if let completedAt = scheduler.diagnostics.lastRefreshCompletedAt {
            parts.append("完成于 \(formattedDate(completedAt))")
        }

        return parts.isEmpty ? "还没有刷新时间记录。" : parts.joined(separator: " · ")
    }

    private var widgetReloadStateLabel: String {
        switch scheduler.diagnostics.lastWidgetReloadState {
        case .idle:
            return "尚未记录"
        case .requested:
            return "已请求"
        case .skipped:
            return "本次跳过"
        }
    }

    private var widgetReloadStateDetail: String {
        scheduler.diagnostics.lastWidgetReloadDetail
            ?? "还没有小组件重载决策记录。"
    }

    private var snapshotFactsSummary: String {
        "\(snapshotChainSummary) · \(snapshotReadableSummary) · \(snapshotConsistencySummary)"
    }

    private func diagnosticsRepositoryActionSummary(_ repo: RepositorySnapshot) -> String {
        repo.decision.primaryAction.title
    }

    private var snapshotFactsUpdatedLabel: String {
        if let lastWrittenAt = scheduler.diagnostics.lastWrittenAt {
            return "最近写入 \(snapshotTimeLabel(lastWrittenAt))"
        }
        if let lastGeneratedAt = scheduler.diagnostics.lastGeneratedAt {
            return "最近生成 \(snapshotTimeLabel(lastGeneratedAt))"
        }
        if let lastScanAt = scheduler.lastScanAt {
            return "最近扫描 \(snapshotTimeLabel(lastScanAt))"
        }
        return "未更新"
    }

    private var snapshotChainSummary: String {
        snapshotChainSeverity == .normal ? "链路正常" : "链路异常"
    }

    private var snapshotChainSeverity: DiagnosticsSeverity {
        if !scheduler.appGroupAvailable || sharedWriteStatus == "失败" || sharedReadStatus == "失败" {
            return .error
        }
        if sharedWriteStatus == "等待中" || sharedReadStatus == "等待中" {
            return .warning
        }
        return .normal
    }

    private var snapshotReadableSummary: String {
        if scheduler.diagnostics.snapshotDecodable {
            return "快照可读"
        }
        if scheduler.diagnostics.snapshotReadable {
            return "快照可访问"
        }
        return "快照不可读"
    }

    private var snapshotReadableSeverity: DiagnosticsSeverity {
        if !scheduler.diagnostics.snapshotReadable || !scheduler.diagnostics.snapshotDecodable {
            return .error
        }
        return .normal
    }

    private var snapshotConsistencySummary: String {
        scheduler.diagnostics.validationIssues.isEmpty ? "数据一致" : "数据不一致"
    }

    private var snapshotConsistencySeverity: DiagnosticsSeverity {
        scheduler.diagnostics.validationIssues.isEmpty ? .normal : .error
    }

    @ViewBuilder
    private var diagnosticsHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("历史记录诊断")
                    .font(.caption.weight(.semibold))
                Spacer()
                if let diagnostics = scheduler.historyDiagnostics {
                    Text("\(diagnostics.currentEntryCount) 条记录")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            if let diagnostics = scheduler.historyDiagnostics {
                VStack(alignment: .leading, spacing: 6) {
                    diagnosticsHistoryRow(title: "累计写入", value: "\(diagnostics.totalEntriesWritten)")
                    diagnosticsHistoryRow(title: "去重跳过", value: "\(diagnostics.totalDedupSkipped)")
                    diagnosticsHistoryRow(title: "累计压缩", value: "\(diagnostics.totalCompactionRuns) 次")
                    diagnosticsHistoryRow(title: "累计清理", value: "\(diagnostics.totalEntriesPurged)")
                    if diagnostics.lastCompactionDurationMs > 0 {
                        diagnosticsHistoryRow(
                            title: "最近压缩耗时", value: String(format: "%.1f ms", diagnostics.lastCompactionDurationMs))
                    }
                    if diagnostics.storageFileSizeBytes > 0 {
                        diagnosticsHistoryRow(title: "存储文件大小", value: formatBytes(diagnostics.storageFileSizeBytes))
                    }
                    diagnosticsHistoryRow(title: "仓库数", value: "\(diagnostics.totalRepositoryCount)")
                }
                .padding(8)
                .settingsInnerSurface()
            } else {
                Text("历史记录存储尚未初始化。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if scheduler.historyStore != nil {
                Button("立即压缩历史记录") {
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
