import Foundation

// MARK: - Activity timeline

enum ActivityTimelineState: String, Codable, Equatable {
    case neverScanned
    case noRepositories
    case allClean
    case active
}

struct ActivityTimelineFeed: Equatable {
    let state: ActivityTimelineState
    let items: [ActivityTimelineItem]

    var topItem: ActivityTimelineItem? {
        items.first
    }

    var hasItems: Bool {
        !items.isEmpty
    }
}

struct WidgetPrioritySummary: Equatable {
    let title: String
    let message: String
    let readinessLevel: CommitReadinessLevel?
    let auxiliary: String?
}

struct ActivityTimelineItem: Identifiable, Equatable {
    let id: String
    let repoName: String
    let repoPath: String
    let branch: String
    let status: RepositoryStatus
    let risk: RiskLevel
    let modifiedFileCount: Int
    let addedFileCount: Int
    let deletedFileCount: Int
    let untrackedFileCount: Int
    let stagedFileCount: Int
    let unstagedFileCount: Int
    let conflictedFileCount: Int
    let aheadCount: Int
    let changedFileCount: Int
    let changedFilesPreview: [String]
    let lastChangedAt: String?
    let lastScannedAt: String
    let dataSource: RepositoryDataSource?
    let lastSuccessfulScanAt: String?
    let lastActivityAt: String?
    let errorMessage: String?
    let decision: RepositoryDecision

    init(from snapshot: RepositorySnapshot) {
        id = snapshot.id
        repoName = snapshot.name
        repoPath = snapshot.path
        branch = snapshot.branch
        status = snapshot.status
        risk = snapshot.risk
        modifiedFileCount = snapshot.modifiedFileCount
        addedFileCount = snapshot.addedFileCount
        deletedFileCount = snapshot.deletedFileCount
        untrackedFileCount = snapshot.untrackedFileCount
        stagedFileCount = snapshot.stagedFileCount ?? 0
        unstagedFileCount =
            snapshot.unstagedFileCount
            ?? (snapshot.modifiedFileCount + snapshot.addedFileCount + snapshot.deletedFileCount)
        conflictedFileCount = snapshot.conflictedFileCount ?? 0
        aheadCount = snapshot.aheadCount ?? 0
        changedFileCount = snapshot.changedFileCount
        changedFilesPreview = ActivityTimelineItem.previewBasenames(from: snapshot.changedFilesPreview)
        lastChangedAt = snapshot.lastChangedAt
        lastScannedAt = snapshot.lastScannedAt
        dataSource = snapshot.resolvedDataSource
        lastSuccessfulScanAt = snapshot.resolvedLastSuccessfulScanAt
        lastActivityAt = snapshot.lastActivityAt
        errorMessage = snapshot.errorMessage
        decision = snapshot.decision
    }

    var resolvedDataSource: RepositoryDataSource {
        if let dataSource {
            return dataSource
        }
        return status == .error || errorMessage != nil ? .unknown : .current
    }

    var resolvedLastSuccessfulScanAt: String? {
        if let lastSuccessfulScanAt {
            return lastSuccessfulScanAt
        }
        guard dataSource == nil,
            status != .error,
            errorMessage == nil
        else {
            return nil
        }
        return lastScannedAt
    }

    /// 跨模块统一的"最近活动"时间戳（与项目列表、健康概览同一口径），
    /// Widget 的活跃文案基于此派生。
    var mostRecentActivityTimestamp: String? {
        RepositorySnapshot.mostRecentActivityTimestamp(
            lastActivityAt: lastActivityAt,
            lastChangedAt: lastChangedAt
        )
    }

    var dataSourcePresentation: RepositoryDataSourcePresentation {
        RepositoryDataSourcePresentationBuilder.build(
            source: resolvedDataSource,
            lastSuccessfulScanAt: resolvedLastSuccessfulScanAt,
            lastAttemptedScanAt: lastScannedAt
        )
    }

    var branchDisplayLabel: String {
        RepositoryBranchPresentationBuilder.build(
            branch: branch,
            source: resolvedDataSource
        )
    }

    var activityDate: Date? {
        let candidates: [String?]
        switch resolvedDataSource {
        case .current:
            candidates = [lastActivityAt, lastChangedAt, lastScannedAt]
        case .lastSuccessful:
            candidates = [resolvedLastSuccessfulScanAt, lastActivityAt, lastChangedAt]
        case .unknown:
            candidates = [lastScannedAt]
        }
        for candidate in candidates.compactMap({ $0 }) {
            if let date = DateFormatting.date(from: candidate) {
                return date
            }
        }
        return nil
    }

    var commitReadiness: CommitReadinessAssessment {
        decision.commitReadiness
    }

    private static func previewBasenames(from preview: [String]) -> [String] {
        var seen = Set<String>()
        var basenames: [String] = []

        for path in preview {
            let basename = (path as NSString).lastPathComponent
            guard !basename.isEmpty else { continue }
            if seen.insert(basename).inserted {
                basenames.append(basename)
            }
            if basenames.count == 3 {
                break
            }
        }

        return basenames
    }
}

enum ActivityTimelineBuilder {
    static func build(
        from repositories: [RepositorySnapshot],
        lastScanAt: Date?
    ) -> ActivityTimelineFeed {
        let items =
            repositories
            .sorted { RepositoryDecisionOrdering.precedes($0, $1) }
            .map(ActivityTimelineItem.init(from:))

        return ActivityTimelineFeed(
            state: classify(repositories: repositories, lastScanAt: lastScanAt),
            items: items
        )
    }

    static func build(from snapshot: AppGroupData, lastScanAt: Date? = nil) -> ActivityTimelineFeed {
        let fallbackLastScanAt =
            lastScanAt
            ?? snapshot.lastSuccessfulRefreshAt.flatMap(DateFormatting.date(from:))
        return build(from: snapshot.repositories, lastScanAt: fallbackLastScanAt)
    }

    private static func classify(
        repositories: [RepositorySnapshot],
        lastScanAt: Date?
    ) -> ActivityTimelineState {
        guard !repositories.isEmpty else {
            return lastScanAt == nil ? .neverScanned : .noRepositories
        }

        let hasActionableDecision = repositories.contains {
            $0.decision.primaryAction.kind != .noActionNeeded
        }

        if !hasActionableDecision {
            return .allClean
        }

        return .active
    }
}

enum ActivityTimelineDecisionContextBuilder {
    static func build(
        from repositories: [RepositorySnapshot],
        repositoryIDs: Set<String>? = nil
    ) -> [String: RepositoryDecision] {
        // Presentation needs only the displayed events' decisions. Keep the
        // full-context default for other consumers, including duplicate-ID
        // semantics (the last snapshot wins).
        if let repositoryIDs, repositoryIDs.isEmpty { return [:] }
        return Dictionary(
            repositories.lazy
                .filter { repositoryIDs?.contains($0.id) ?? true }
                .map { ($0.id, $0.decision) },
            uniquingKeysWith: { _, latest in latest }
        )
    }
}

enum WidgetPrioritySummaryBuilder {
    static func build(
        feed: ActivityTimelineFeed,
        trustAssessment: SnapshotTrustAssessment?
    ) -> WidgetPrioritySummary {
        if trustAssessment == nil, feed.state == .neverScanned {
            return WidgetPrioritySummary(
                title: WidgetRefreshCopy.waitingFirstRefreshTitle,
                message: "打开 DevPulse 执行一次刷新",
                readinessLevel: nil,
                auxiliary: nil
            )
        }

        switch trustAssessment?.state {
        case .stale, .expired, .degraded:
            return WidgetPrioritySummary(
                title: WidgetRefreshCopy.waitingRefreshTitle,
                message: WidgetRefreshCopy.waitingRefreshSummary,
                readinessLevel: nil,
                auxiliary: nil
            )
        case .unknown, .failed, .none:
            return WidgetPrioritySummary(
                title: WidgetRefreshCopy.pendingConfirmationTitle,
                message: WidgetRefreshCopy.pendingConfirmationSummary,
                readinessLevel: nil,
                auxiliary: nil
            )
        case .fresh:
            break
        }

        switch feed.state {
        case .neverScanned:
            return WidgetPrioritySummary(
                title: WidgetRefreshCopy.waitingFirstRefreshTitle,
                message: "打开 DevPulse 执行一次刷新",
                readinessLevel: nil,
                auxiliary: nil
            )
        case .noRepositories:
            return WidgetPrioritySummary(
                title: "没有找到仓库",
                message: "检查扫描目录后重新刷新",
                readinessLevel: nil,
                auxiliary: nil
            )
        case .allClean:
            let topDecision = feed.topItem?.decision
            return WidgetPrioritySummary(
                title: "全部干净",
                message: topDecision?.widgetSummary ?? "暂无改动",
                readinessLevel: topDecision?.commitReadiness.level ?? .idle,
                auxiliary: feed.items.count == 1 ? "1 个仓库" : "\(feed.items.count) 个仓库"
            )
        case .active:
            guard let item = feed.topItem else {
                return WidgetPrioritySummary(
                    title: "打开 DevPulse",
                    message: "查看当前仓库状态",
                    readinessLevel: nil,
                    auxiliary: nil
                )
            }

            return WidgetPrioritySummary(
                title: item.repoName,
                message: item.decision.widgetSummary,
                readinessLevel: item.decision.commitReadiness.level,
                auxiliary: auxiliaryLabel(for: item)
            )
        }
    }

    private static func auxiliaryLabel(for item: ActivityTimelineItem) -> String {
        switch item.resolvedDataSource {
        case .lastSuccessful:
            return "上次成功数据"
        case .unknown:
            return "数据未知"
        case .current:
            return item.changedFileCount == 1
                ? "1 处改动"
                : "\(item.changedFileCount) 处改动"
        }
    }
}

enum WidgetRepositoryPriorityBuilder {
    static func build(from repositories: [RepositorySnapshot]) -> [ActivityTimelineItem] {
        ActivityTimelineBuilder.build(from: repositories, lastScanAt: nil).items
    }

    static func build(from snapshot: AppGroupData?) -> [ActivityTimelineItem] {
        build(from: snapshot?.repositories ?? [])
    }
}

enum WidgetPrimaryContentFamily: CaseIterable {
    case small
    case medium
    case large
}

enum WidgetPrimaryContentSelection: Equatable {
    case empty
    case repositories([ActivityTimelineItem])
}

/// Keeps every Widget family on the canonical repository-decision feed.
/// Historical activity summaries are accepted to make the precedence policy
/// explicit, but they never replace current decisions as primary content.
enum WidgetPrimaryContentSelectionBuilder {
    static func build(
        feed: ActivityTimelineFeed,
        recentActivityEvents: [ActivityEventSummary]?,
        family: WidgetPrimaryContentFamily
    ) -> WidgetPrimaryContentSelection {
        let limit: Int
        switch family {
        case .small:
            limit = 1
        case .medium:
            limit = 2
        case .large:
            limit = 3
        }

        let items = Array(feed.items.prefix(limit))
        return items.isEmpty ? .empty : .repositories(items)
    }
}

struct RepositoryEmptyState: Equatable {
    let title: String
    let detail: String
    let systemImage: String
}

enum RepositoryEmptyStateBuilder {
    static func build(
        lastScanAt: Date?,
        refreshPhase: RefreshPhase,
        scanRoots: [String],
        accessWarning: String?,
        refreshFailureMessage: String?,
        persistenceState: SharedSnapshotPersistenceState = .committed
    ) -> RepositoryEmptyState {
        if scanRoots.isEmpty {
            return RepositoryEmptyState(
                title: "没有可用的扫描目录",
                detail: accessWarning ?? "DevPulse 没有找到可访问的默认目录。请在 Settings 添加真实的仓库根目录，然后重新刷新。",
                systemImage: "folder.badge.questionmark"
            )
        }

        if refreshPhase == .failure {
            return RepositoryEmptyState(
                title: "扫描未完成",
                detail: refreshFailureMessage ?? accessWarning ?? "请检查扫描目录后重新刷新。",
                systemImage: "exclamationmark.triangle"
            )
        }

        if refreshPhase == .degraded {
            return RepositoryEmptyState(
                title: "扫描部分完成",
                detail: accessWarning ?? "部分仓库未能确认，当前没有可展示的仓库；可完成一次完整成功刷新后再查看。",
                systemImage: "exclamationmark.triangle"
            )
        }

        if persistenceState == .recovered {
            return RepositoryEmptyState(
                title: "仓库状态待重新确认",
                detail: "当前恢复快照为空，需要重新扫描确认仓库范围；执行 Rescan Now 重新扫描当前目录。",
                systemImage: "magnifyingglass"
            )
        }

        if lastScanAt == nil {
            return RepositoryEmptyState(
                title: "尚未开始扫描",
                detail: "执行 Rescan Now，DevPulse 会先扫描默认目录并尝试发现本机 Git 仓库。",
                systemImage: "magnifyingglass"
            )
        }

        return RepositoryEmptyState(
            title: "未发现 Git 仓库",
            detail: accessWarning ?? "已扫描当前目录，但没有发现可读取的 Git 仓库；可在 Settings 添加其他目录后重试。",
            systemImage: "tray"
        )
    }
}
