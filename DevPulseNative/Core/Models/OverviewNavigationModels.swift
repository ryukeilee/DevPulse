import Foundation

enum AppTab: Int, Equatable {
    case overview = 0
    case workspaces = 1
    case repositories = 2
    case impact = 3
    case backup = 4
    case settings = 5
    case pending = 6
}

enum SettingsScrollTarget: Hashable {
    case diagnostics
    case backup
}

enum OverviewPrimaryActionKind: Equatable {
    case refreshData
    case rescan
    case openRepositories
    case openSettings
    case openDiagnostics
}

struct OverviewPrimaryAction: Equatable {
    let kind: OverviewPrimaryActionKind
    let title: String
    let systemImage: String
}

struct OverviewFocusModel: Equatable {
    let title: String
    let summary: String
    let detail: String?
    let severity: DiagnosticsSeverity
    let action: OverviewPrimaryAction
}

enum OverviewDiagnosticsNavigation {
    static let tab: AppTab = .settings
    static let scrollTarget: SettingsScrollTarget = .diagnostics
}

enum OverviewFocusBuilder {
    static func build(
        lastScanAt: Date?,
        diagnostics: DiagnosticsSnapshot,
        widgetTrust: WidgetDataTrustModel,
        repositories: [RepositorySnapshot]
    ) -> OverviewFocusModel {
        if diagnostics.scanRoots.isEmpty {
            return OverviewFocusModel(
                title: "没有可用的扫描目录",
                summary: "当前还没有可访问的仓库根目录，Overview 暂时不会展示仓库状态。",
                detail: "去 Settings 添加真实仓库目录后，再执行一次刷新。",
                severity: .warning,
                action: OverviewPrimaryAction(
                    kind: .openSettings,
                    title: "打开 Settings",
                    systemImage: "gearshape"
                )
            )
        }

        if repositories.isEmpty {
            if lastScanAt == nil {
                return OverviewFocusModel(
                    title: "尚未开始扫描",
                    summary: "先建立一次当前快照，Overview 才能判断哪一个仓库最值得处理。",
                    detail: "执行一次 Rescan 后，会自动发现扫描目录里的 Git 仓库。",
                    severity: .warning,
                    action: OverviewPrimaryAction(
                        kind: .rescan,
                        title: "Rescan Now",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                )
            }

            return OverviewFocusModel(
                title: "还没有发现仓库",
                summary: "当前扫描目录里没有可读取的 Git 仓库。",
                detail: "去 Settings 调整扫描目录，或确认目录访问权限后再刷新。",
                severity: .warning,
                action: OverviewPrimaryAction(
                    kind: .openSettings,
                    title: "检查 Settings",
                    systemImage: "gearshape"
                )
            )
        }

        if widgetTrust.severity == .error {
            return widgetTrustFocus(widgetTrust)
        }

        if let repo = priorityRepository(in: repositories) {
            return repositoryFocus(repo)
        }

        if widgetTrust.severity == .warning {
            return widgetTrustFocus(widgetTrust)
        }

        let repoCountLabel = repositories.count == 1 ? "1 个仓库" : "\(repositories.count) 个仓库"
        return OverviewFocusModel(
            title: "当前没有需要处理的仓库",
            summary: "\(repoCountLabel) 当前都没有待审查的本地改动。",
            detail: "如果想逐个确认状态，可以去 Repositories 查看完整列表。",
            severity: .normal,
            action: OverviewPrimaryAction(
                kind: .openRepositories,
                title: "查看仓库列表",
                systemImage: "list.bullet.rectangle"
            )
        )
    }

    private static func widgetTrustFocus(_ widgetTrust: WidgetDataTrustModel) -> OverviewFocusModel {
        OverviewFocusModel(
            title: widgetTrust.headline,
            summary: widgetTrust.summary,
            detail: widgetTrust.nextSteps.first,
            severity: widgetTrust.severity,
            action: OverviewPrimaryAction(
                kind: mapActionKind(widgetTrust.primaryAction.kind),
                title: widgetTrust.primaryAction.title,
                systemImage: widgetTrust.primaryAction.systemImage
            )
        )
    }

    private static func repositoryFocus(_ repo: RepositorySnapshot) -> OverviewFocusModel {
        let decision = repo.decision

        switch decision.dataTrust {
        case .lastSuccessful:
            return OverviewFocusModel(
                title: "\(repo.name) 正显示上次成功数据",
                summary: decision.summary,
                detail: decision.explanation,
                severity: .warning,
                action: OverviewPrimaryAction(
                    kind: .refreshData,
                    title: "刷新确认",
                    systemImage: "arrow.clockwise"
                )
            )
        case .unknown:
            return OverviewFocusModel(
                title: "\(repo.name) 当前数据未知",
                summary: decision.summary,
                detail: decision.explanation,
                severity: .error,
                action: OverviewPrimaryAction(
                    kind: .openDiagnostics,
                    title: "查看诊断",
                    systemImage: "stethoscope"
                )
            )
        case .current:
            break
        }

        if decision.commitReadiness.level == .unknown {
            return OverviewFocusModel(
                title: "\(repo.name) 状态读取失败",
                summary: decision.summary,
                detail: decision.explanation,
                severity: .error,
                action: OverviewPrimaryAction(
                    kind: .openDiagnostics,
                    title: "查看诊断",
                    systemImage: "stethoscope"
                )
            )
        }

        return OverviewFocusModel(
            title: repo.name,
            summary: decision.summary,
            detail: decision.explanation,
            severity: severity(for: decision.commitReadiness.level),
            action: OverviewPrimaryAction(
                kind: .openRepositories,
                title: "查看仓库列表",
                systemImage: "list.bullet.rectangle"
            )
        )
    }

    private static func priorityRepository(in repositories: [RepositorySnapshot]) -> RepositorySnapshot? {
        repositories.sorted { RepositoryDecisionOrdering.precedes($0, $1) }.first {
            $0.decision.primaryAction.kind != .noActionNeeded
        }
    }

    private static func mapActionKind(_ kind: WidgetDataTrustPrimaryActionKind) -> OverviewPrimaryActionKind {
        switch kind {
        case .refreshData:
            return .refreshData
        case .rescan:
            return .rescan
        case .viewDiagnostics:
            return .openDiagnostics
        }
    }

    private static func severity(for level: CommitReadinessLevel) -> DiagnosticsSeverity {
        switch level {
        case .ready:
            return .normal
        case .review, .idle:
            return .warning
        case .dirty, .unknown:
            return .error
        }
    }

}

enum DiagnosticsOverviewBuilder {
    static func build(
        diagnostics: DiagnosticsSnapshot,
        refreshTrust: SnapshotTrustAssessment,
        widgetTrust: SnapshotTrustAssessment,
        repositories: [RepositorySnapshot]
    ) -> DiagnosticsOverviewModel {
        let sharedDataSection = sharedDataSection(
            diagnostics: diagnostics,
            repositories: repositories
        )
        let snapshotStoreSection = snapshotStoreSection(
            diagnostics: diagnostics,
            repositories: repositories
        )
        let widgetSection = widgetSection(diagnostics: diagnostics, widgetTrust: widgetTrust)
        let scanSection = scanSection(
            diagnostics: diagnostics,
            refreshTrust: refreshTrust,
            repositories: repositories
        )

        let sections = [sharedDataSection, snapshotStoreSection, widgetSection, scanSection]
        let headline: (title: String, summary: String, severity: DiagnosticsSeverity)

        if let topError = sections.first(where: { $0.severity == .error }) {
            headline = (topError.title, topError.summary, .error)
        } else if let topWarning = sections.first(where: { $0.severity == .warning }) {
            headline = (topWarning.title, topWarning.summary, .warning)
        } else {
            headline = ("链路正常", "App、共享快照和 Widget 当前看起来一致。", .normal)
        }

        return DiagnosticsOverviewModel(
            headline: headline.title,
            summary: headline.summary,
            severity: headline.severity,
            sections: sections
        )
    }

    private static func sharedDataSection(
        diagnostics: DiagnosticsSnapshot,
        repositories: [RepositorySnapshot]
    ) -> DiagnosticsSectionModel {
        let appGroupSeverity: DiagnosticsSeverity = diagnostics.appGroupAvailable ? .normal : .error
        let isInitialSnapshotMissing = isInitialSnapshotMissing(
            diagnostics: diagnostics,
            repositories: repositories
        )
        let fileSeverity: DiagnosticsSeverity =
            diagnostics.snapshotExists
            ? .normal
            : (isInitialSnapshotMissing ? .warning : .error)
        let readSeverity: DiagnosticsSeverity
        if diagnostics.sharedDataReadError != nil {
            readSeverity = .error
        } else if diagnostics.sharedDataSnapshot != nil {
            readSeverity = .normal
        } else {
            readSeverity = .warning
        }

        let items = [
            DiagnosticsStatusItem(
                id: "app-group",
                title: "App Group",
                value: diagnostics.appGroupAvailable ? "可用" : "不可用",
                detail: diagnostics.appGroupContainerPath ?? "没有拿到共享容器路径。",
                nextStep: diagnostics.appGroupAvailable ? nil : "检查 App Group entitlement 和签名配置。",
                severity: appGroupSeverity
            ),
            DiagnosticsStatusItem(
                id: "snapshot-file",
                title: "数据文件",
                value: diagnostics.snapshotExists ? "已找到" : "缺失",
                detail: diagnostics.snapshotFilePath ?? "没有解析到 repositories.json 路径。",
                nextStep: diagnostics.snapshotExists ? nil : "先执行一次 Rescan，确认 repositories.json 已写入共享容器。",
                severity: fileSeverity
            ),
            DiagnosticsStatusItem(
                id: "shared-read",
                title: "共享读取",
                value: diagnostics.sharedDataSnapshot != nil
                    ? "成功" : (diagnostics.sharedDataReadError == nil ? "等待中" : "失败"),
                detail: diagnostics.sharedDataReadError
                    ?? diagnostics.sharedDataReadAt.map { "最近读回：\(formattedDate($0))" }
                    ?? "启动后还没有完成一次共享快照读回。",
                nextStep: diagnostics.sharedDataReadError == nil ? nil : "检查数据文件是否可读，再重新执行一次 Rescan。",
                severity: readSeverity
            ),
        ]

        let severity = maxSeverity(items.map(\.severity))
        let summary =
            items.first(where: { $0.severity == .error })?.detail
            ?? items.first(where: { $0.severity == .warning })?.detail
            ?? "App Group 与共享快照文件当前可访问。"

        return DiagnosticsSectionModel(
            id: "shared-data",
            title: "共享数据链路",
            summary: summary,
            severity: severity,
            items: items
        )
    }

    private static func widgetSection(
        diagnostics: DiagnosticsSnapshot,
        widgetTrust: SnapshotTrustAssessment
    ) -> DiagnosticsSectionModel {
        let trustSeverity = severity(for: widgetTrust.state)
        let snapshotSeverity: DiagnosticsSeverity
        if diagnostics.widgetSnapshotReadError != nil {
            snapshotSeverity = .error
        } else if diagnostics.widgetSnapshot != nil {
            snapshotSeverity = .normal
        } else {
            snapshotSeverity = .warning
        }
        let validationSeverity = diagnostics.validationIssues.isEmpty ? DiagnosticsSeverity.normal : .error

        let items = [
            DiagnosticsStatusItem(
                id: "widget-trust",
                title: "Widget 数据可信度",
                value: WidgetRefreshCopy.diagnosticsLabel(for: widgetTrust),
                detail: widgetTrust.basis,
                nextStep: widgetTrust.isError ? "如果 Widget 文案看起来不对，优先检查这里的时间戳和读取结果。" : nil,
                severity: trustSeverity
            ),
            DiagnosticsStatusItem(
                id: "widget-snapshot",
                title: "Widget 可读快照",
                value: diagnostics.widgetSnapshot != nil
                    ? "可读取" : (diagnostics.widgetSnapshotReadError == nil ? "等待中" : "读取失败"),
                detail: diagnostics.widgetSnapshotReadError
                    ?? diagnostics.widgetSnapshotReadAt.map { "最近读取：\(formattedDate($0))" }
                    ?? "Widget 侧还没有拿到快照。",
                nextStep: diagnostics.widgetSnapshotReadError == nil ? nil : "先确认共享快照已写入，再重新打开 App 检查 Widget reload。",
                severity: snapshotSeverity
            ),
            DiagnosticsStatusItem(
                id: "validation",
                title: "数据一致性",
                value: diagnostics.validationIssues.isEmpty ? "一致" : "不一致",
                detail: diagnostics.validationIssues.isEmpty
                    ? "主 App、共享快照和 Widget 可读快照当前一致。"
                    : diagnostics.validationIssues.joined(separator: " "),
                nextStep: diagnostics.validationIssues.isEmpty
                    ? nil : "按顺序检查 shared write、widget snapshot 和 reload requested 时间。",
                severity: validationSeverity
            ),
        ]

        let severity = maxSeverity(items.map(\.severity))
        let summary =
            items.first(where: { $0.severity == .error })?.detail
            ?? items.first(where: { $0.severity == .warning })?.detail
            ?? "Widget 当前拿到的数据和主 App 一致。"

        return DiagnosticsSectionModel(
            id: "widget-state",
            title: "Widget 状态",
            summary: summary,
            severity: severity,
            items: items
        )
    }

    private static func snapshotStoreSection(
        diagnostics: DiagnosticsSnapshot,
        repositories: [RepositorySnapshot]
    ) -> DiagnosticsSectionModel {
        let isInitialSnapshotMissing = isInitialSnapshotMissing(
            diagnostics: diagnostics,
            repositories: repositories
        )
        let storeSeverity = severity(
            for: diagnostics.lastSnapshotStoreState,
            snapshotExists: diagnostics.snapshotExists,
            isInitialSnapshotMissing: isInitialSnapshotMissing
        )
        let triggerSeverity: DiagnosticsSeverity =
            diagnostics.lastSnapshotStoreTrigger == nil
            ? (isInitialSnapshotMissing ? .warning : .normal)
            : .normal
        let reloadSeverity = severity(for: diagnostics.lastWidgetReloadState)

        let items = [
            DiagnosticsStatusItem(
                id: "snapshot-store-state",
                title: "Snapshot Store",
                value: label(for: diagnostics.lastSnapshotStoreState, snapshotExists: diagnostics.snapshotExists),
                detail: diagnostics.lastSnapshotStoreDetail
                    ?? defaultSnapshotStoreDetail(
                        state: diagnostics.lastSnapshotStoreState,
                        snapshotExists: diagnostics.snapshotExists,
                        isInitialSnapshotMissing: isInitialSnapshotMissing
                    ),
                nextStep: diagnostics.lastSnapshotStoreState == .failed
                    ? "先执行 Refresh Data，再检查 shared write 和 validation。" : nil,
                severity: storeSeverity
            ),
            DiagnosticsStatusItem(
                id: "snapshot-store-trigger",
                title: "最近触发来源",
                value: diagnostics.lastSnapshotStoreTrigger.map(label(forTrigger:)) ?? "尚未记录",
                detail: triggerDetail(diagnostics: diagnostics),
                nextStep: diagnostics.lastSnapshotStoreTrigger == nil && !isInitialSnapshotMissing
                    ? "执行一次 Refresh Data 或 Rescan，建立第一条可追踪的快照写入记录。"
                    : nil,
                severity: triggerSeverity
            ),
            DiagnosticsStatusItem(
                id: "widget-reload-state",
                title: "Widget reload",
                value: label(for: diagnostics.lastWidgetReloadState),
                detail: diagnostics.lastWidgetReloadDetail
                    ?? defaultWidgetReloadDetail(state: diagnostics.lastWidgetReloadState),
                nextStep: diagnostics.lastWidgetReloadState == .skipped
                    ? "如果你预期桌面立刻变化，可手动执行 Refresh Data 再观察 reload requested 时间。"
                    : nil,
                severity: reloadSeverity
            ),
        ]

        let severity = maxSeverity(items.map(\.severity))
        let summary =
            items.first(where: { $0.severity == .error })?.detail
            ?? items.first(where: { $0.severity == .warning })?.detail
            ?? "Snapshot Store 最近一次写入、校验和 Widget reload 决策都已记录。"

        return DiagnosticsSectionModel(
            id: "snapshot-store",
            title: "Snapshot Store",
            summary: summary,
            severity: severity,
            items: items
        )
    }

    private static func scanSection(
        diagnostics: DiagnosticsSnapshot,
        refreshTrust: SnapshotTrustAssessment,
        repositories: [RepositorySnapshot]
    ) -> DiagnosticsSectionModel {
        let repoErrors = repositories.filter { $0.decision.commitReadiness.level == .unknown }
        let repoSeverity: DiagnosticsSeverity
        if !repoErrors.isEmpty {
            repoSeverity = .error
        } else if repositories.isEmpty {
            repoSeverity = .warning
        } else {
            repoSeverity = .normal
        }

        let items = [
            DiagnosticsStatusItem(
                id: "refresh-trust",
                title: "最近扫描",
                value: refreshTrust.title,
                detail: refreshTrust.basis,
                nextStep: refreshTrust.isError ? "如果数据过旧或刷新失败，先手动执行一次 Rescan。" : nil,
                severity: severity(for: refreshTrust.state)
            ),
            DiagnosticsStatusItem(
                id: "repo-detection",
                title: "仓库识别",
                value: repositories.isEmpty ? "没有仓库" : "识别到 \(repositories.count) 个仓库",
                detail: repoErrors.isEmpty
                    ? (repositories.isEmpty ? "当前快照里没有仓库。" : "当前没有仓库读取失败。")
                    : "有 \(repoErrors.count) 个仓库读取失败或状态未知。",
                nextStep: repositories.isEmpty
                    ? "检查扫描目录是否指向真实仓库根目录。"
                    : (repoErrors.isEmpty ? nil : "打开下方仓库列表，优先处理标红的 Git 读取失败项。"),
                severity: repoSeverity
            ),
            DiagnosticsStatusItem(
                id: "last-error",
                title: "最近一次异常",
                value: latestErrorMessage(diagnostics: diagnostics) == nil ? "无" : "已记录",
                detail: latestErrorMessage(diagnostics: diagnostics) ?? "当前没有新的错误原因。",
                nextStep: latestErrorMessage(diagnostics: diagnostics) == nil ? nil : "如果问题已经消失，再执行一次 Rescan 确认异常不会复现。",
                severity: latestErrorMessage(diagnostics: diagnostics) == nil ? .normal : .warning
            ),
        ]

        let severity = maxSeverity(items.map(\.severity))
        let summary =
            items.first(where: { $0.severity == .error })?.detail
            ?? items.first(where: { $0.severity == .warning })?.detail
            ?? "最近一次扫描成功，仓库识别正常。"

        return DiagnosticsSectionModel(
            id: "scan-state",
            title: "扫描与仓库识别",
            summary: summary,
            severity: severity,
            items: items
        )
    }

    private static func latestErrorMessage(diagnostics: DiagnosticsSnapshot) -> String? {
        diagnostics.widgetSnapshotReadError
            ?? diagnostics.sharedDataWriteError
            ?? diagnostics.sharedDataReadError
            ?? diagnostics.validationIssues.first
    }

    private static func severity(for state: SnapshotTrustState) -> DiagnosticsSeverity {
        switch state {
        case .fresh:
            return .normal
        case .stale, .expired, .degraded, .unknown:
            return .warning
        case .failed:
            return .error
        }
    }

    private static func isInitialSnapshotMissing(
        diagnostics: DiagnosticsSnapshot,
        repositories: [RepositorySnapshot]
    ) -> Bool {
        diagnostics.appGroupAvailable
            && !diagnostics.snapshotExists
            && repositories.isEmpty
            && diagnostics.sharedDataReadError == nil
            && diagnostics.sharedDataWriteError == nil
            && diagnostics.lastSharedWriteAt == nil
            && diagnostics.sharedDataSnapshot == nil
    }

    private static func maxSeverity(_ severities: [DiagnosticsSeverity]) -> DiagnosticsSeverity {
        if severities.contains(.error) {
            return .error
        }
        if severities.contains(.warning) {
            return .warning
        }
        return .normal
    }

    private static func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func severity(
        for state: SnapshotStoreState,
        snapshotExists: Bool,
        isInitialSnapshotMissing: Bool
    ) -> DiagnosticsSeverity {
        switch state {
        case .failed:
            return .error
        case .idle:
            return (!snapshotExists && isInitialSnapshotMissing) ? .warning : .normal
        case .restored, .verified:
            return .normal
        }
    }

    private static func severity(for state: WidgetReloadState) -> DiagnosticsSeverity {
        switch state {
        case .idle, .requested, .skipped:
            return .normal
        }
    }

    private static func label(for state: SnapshotStoreState, snapshotExists: Bool) -> String {
        switch state {
        case .idle:
            return snapshotExists ? "等待下一次写入" : "尚未建立"
        case .restored:
            return "启动时已恢复"
        case .verified:
            return "写入并校验成功"
        case .failed:
            return "写入或校验失败"
        }
    }

    private static func label(for state: WidgetReloadState) -> String {
        switch state {
        case .idle:
            return "尚未记录"
        case .requested:
            return "已请求"
        case .skipped:
            return "本次跳过"
        }
    }

    private static func label(forTrigger trigger: String) -> String {
        switch trigger {
        case "scan":
            return "扫描刷新"
        case "self-check":
            return "自检刷新"
        case "pin toggle":
            return "置顶状态变更"
        case "startup":
            return "启动恢复"
        default:
            return trigger
        }
    }

    private static func triggerDetail(diagnostics: DiagnosticsSnapshot) -> String {
        var parts: [String] = []

        if let startedAt = diagnostics.lastRefreshStartedAt {
            parts.append("开始于 \(formattedDate(startedAt))")
        }
        if let completedAt = diagnostics.lastRefreshCompletedAt {
            parts.append("完成于 \(formattedDate(completedAt))")
        }

        if parts.isEmpty {
            return "还没有记录过刷新开始/结束时间。"
        }

        return parts.joined(separator: " · ")
    }

    private static func defaultSnapshotStoreDetail(
        state: SnapshotStoreState,
        snapshotExists: Bool,
        isInitialSnapshotMissing: Bool
    ) -> String {
        switch state {
        case .idle:
            if !snapshotExists && isInitialSnapshotMissing {
                return "共享快照还没生成；这是首次启动或清空快照后的正常待初始化状态。"
            }
            return "当前还没有新的 Snapshot Store 写入记录。"
        case .restored:
            return "启动时已从共享容器恢复最近一次可读快照。"
        case .verified:
            return "最近一次共享快照写入成功，并且主 App 已读回同一份数据。"
        case .failed:
            return "最近一次共享快照写入或读回校验失败。"
        }
    }

    private static func defaultWidgetReloadDetail(state: WidgetReloadState) -> String {
        switch state {
        case .idle:
            return "还没有记录过 Widget reload 决策。"
        case .requested:
            return "最近一次共享快照同步后，主 App 已请求 Widget 更新时间线。"
        case .skipped:
            return "最近一次共享快照同步没有请求 Widget reload。"
        }
    }
}
