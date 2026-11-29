import Foundation

// MARK: - Risk level

enum RiskLevel: String, Codable, Comparable {
    case low = "low"
    case medium = "medium"
    case high = "high"

    static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool {
        let order: [RiskLevel] = [.low, .medium, .high]
        return (order.firstIndex(of: lhs) ?? 0) < (order.firstIndex(of: rhs) ?? 0)
    }
}

// MARK: - Repository status

enum RepositoryStatus: String, Codable {
    case clean = "clean"
    case changed = "changed"
    case error = "error"
}

/// Describes the working-tree role represented by one repository snapshot.
///
/// Identity remains based on the canonical working-tree path. Multiple
/// worktrees can share Git object storage while still having independent
/// branches, local changes, pins, and ignore state.
enum RepositoryWorkspaceKind: String, Codable, Equatable, Sendable {
    case standalone
    case mainWorktree
    case linkedWorktree

    var displayName: String {
        switch self {
        case .standalone: return "普通仓库"
        case .mainWorktree: return "主工作区"
        case .linkedWorktree: return "Linked worktree"
        }
    }

    var systemImage: String {
        switch self {
        case .standalone: return "shippingbox"
        case .mainWorktree: return "square.stack.3d.up"
        case .linkedWorktree: return "arrow.triangle.branch"
        }
    }
}

/// Describes whether repository values came from the latest scan attempt.
///
/// The persisted property is optional on `RepositorySnapshot` so schema-v1
/// snapshots written before provenance was introduced remain decodable.
enum RepositoryDataSource: String, Codable, Equatable {
    case current
    case lastSuccessful
    case unknown
}

enum RepositoryDataAvailability {
    static func allUnavailable(_ repositories: [RepositorySnapshot]) -> Bool {
        !repositories.isEmpty
            && !repositories.contains { $0.resolvedDataSource == .current }
    }
}

// MARK: - Repository snapshot

struct RepositoryChangeCounts: Codable, Equatable {
    let modified: Int
    let added: Int
    let deleted: Int
    let untracked: Int
    let staged: Int
    let unstaged: Int
    let conflicted: Int

    var total: Int {
        modified + added + deleted + untracked
    }
}

struct RepositorySnapshot: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let workspaceKind: RepositoryWorkspaceKind?
    let branch: String
    let status: RepositoryStatus
    let modifiedFileCount: Int
    let addedFileCount: Int
    let deletedFileCount: Int
    let untrackedFileCount: Int
    let stagedFileCount: Int?
    let unstagedFileCount: Int?
    let conflictedFileCount: Int?
    let aheadCount: Int?
    let behindCount: Int?
    let hasUpstream: Bool?
    let changedFileCount: Int
    let changedFilesPreview: [String]
    let risk: RiskLevel
    let lastScannedAt: String
    let dataSource: RepositoryDataSource?
    let lastSuccessfulScanAt: String?
    let lastChangedAt: String?
    let lastCommitID: String?
    let lastCommitSummary: String?
    let lastCommitMetadataAvailable: Bool?
    var lastActivityAt: String?
    let unavailableSince: String?
    let errorMessage: String?
    var isPinned: Bool

    init(
        id: String,
        name: String,
        path: String,
        workspaceKind: RepositoryWorkspaceKind? = nil,
        branch: String,
        status: RepositoryStatus,
        modifiedFileCount: Int,
        addedFileCount: Int,
        deletedFileCount: Int,
        untrackedFileCount: Int,
        stagedFileCount: Int?,
        unstagedFileCount: Int?,
        conflictedFileCount: Int?,
        aheadCount: Int?,
        behindCount: Int? = nil,
        hasUpstream: Bool? = nil,
        changedFileCount: Int,
        changedFilesPreview: [String],
        risk: RiskLevel,
        lastScannedAt: String,
        dataSource: RepositoryDataSource? = nil,
        lastSuccessfulScanAt: String? = nil,
        lastChangedAt: String?,
        lastCommitID: String? = nil,
        lastCommitSummary: String? = nil,
        lastCommitMetadataAvailable: Bool? = nil,
        lastActivityAt: String? = nil,
        unavailableSince: String? = nil,
        errorMessage: String?,
        isPinned: Bool
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.workspaceKind = workspaceKind
        self.branch = branch
        self.status = status
        self.modifiedFileCount = modifiedFileCount
        self.addedFileCount = addedFileCount
        self.deletedFileCount = deletedFileCount
        self.untrackedFileCount = untrackedFileCount
        self.stagedFileCount = stagedFileCount
        self.unstagedFileCount = unstagedFileCount
        self.conflictedFileCount = conflictedFileCount
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.hasUpstream = hasUpstream
        self.changedFileCount = changedFileCount
        self.changedFilesPreview = changedFilesPreview
        self.risk = risk
        self.lastScannedAt = lastScannedAt
        let resolvedDataSource =
            dataSource
            ?? ((status == .error || errorMessage != nil) ? .unknown : .current)
        self.dataSource = resolvedDataSource
        self.lastSuccessfulScanAt =
            lastSuccessfulScanAt
            ?? (resolvedDataSource == .current ? lastScannedAt : nil)
        self.lastChangedAt = lastChangedAt
        self.lastCommitID = lastCommitID
        self.lastCommitSummary = lastCommitSummary
        self.lastCommitMetadataAvailable = lastCommitMetadataAvailable
        self.lastActivityAt = lastActivityAt
        self.unavailableSince = unavailableSince
        self.errorMessage = errorMessage
        self.isPinned = isPinned
    }

    static func == (lhs: RepositorySnapshot, rhs: RepositorySnapshot) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.path == rhs.path
            && lhs.workspaceKind == rhs.workspaceKind
            && lhs.branch == rhs.branch
            && lhs.status == rhs.status
            && lhs.modifiedFileCount == rhs.modifiedFileCount
            && lhs.addedFileCount == rhs.addedFileCount
            && lhs.deletedFileCount == rhs.deletedFileCount
            && lhs.untrackedFileCount == rhs.untrackedFileCount
            && lhs.stagedFileCount == rhs.stagedFileCount
            && lhs.unstagedFileCount == rhs.unstagedFileCount
            && lhs.conflictedFileCount == rhs.conflictedFileCount
            && lhs.aheadCount == rhs.aheadCount
            && lhs.behindCount == rhs.behindCount
            && lhs.hasUpstream == rhs.hasUpstream
            && lhs.changedFileCount == rhs.changedFileCount
            && lhs.changedFilesPreview == rhs.changedFilesPreview
            && lhs.risk == rhs.risk
            && lhs.lastScannedAt == rhs.lastScannedAt
            && lhs.dataSource == rhs.dataSource
            && lhs.lastSuccessfulScanAt == rhs.lastSuccessfulScanAt
            && lhs.lastChangedAt == rhs.lastChangedAt
            && lhs.lastCommitID == rhs.lastCommitID
            && lhs.lastCommitSummary == rhs.lastCommitSummary
            && lhs.lastCommitMetadataAvailable == rhs.lastCommitMetadataAvailable
            && lhs.lastActivityAt == rhs.lastActivityAt
            && lhs.unavailableSince == rhs.unavailableSince
            && lhs.errorMessage == rhs.errorMessage
            && lhs.isPinned == rhs.isPinned
    }

    var changeCounts: RepositoryChangeCounts {
        RepositoryChangeCounts(
            modified: modifiedFileCount,
            added: addedFileCount,
            deleted: deletedFileCount,
            untracked: untrackedFileCount,
            staged: stagedFileCount ?? 0,
            unstaged: unstagedFileCount ?? (modifiedFileCount + addedFileCount + deletedFileCount),
            conflicted: conflictedFileCount ?? 0
        )
    }

    var decision: RepositoryDecision {
        RepositoryDecisionEngine.decide(snapshot: self)
    }

    var commitReadiness: CommitReadinessAssessment {
        decision.commitReadiness
    }

    var nextActionHint: String {
        decision.explanation
    }

    var statusSummary: String {
        decision.summary
    }

    var actionState: RepositoryActionState {
        decision.primaryAction
    }

    /// Effective provenance for legacy and current schema-v1 payloads.
    /// Legacy successful snapshots did not persist provenance, so a non-error
    /// value is treated as current at the time that snapshot was generated.
    /// Legacy error snapshots remain unknown because their retained fields
    /// cannot be proven to have come from a successful scan.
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

    var dataSourcePresentation: RepositoryDataSourcePresentation {
        RepositoryDataSourcePresentationBuilder.build(snapshot: self)
    }

    var needsReadRetry: Bool {
        resolvedDataSource != .current || status == .error
    }

    var conciseReadFailureReason: String? {
        guard needsReadRetry else { return nil }
        return RepositoryReadFailureReason.conciseMessage(from: errorMessage)
    }

    var branchDisplayLabel: String {
        RepositoryBranchPresentationBuilder.build(
            branch: branch,
            source: resolvedDataSource
        )
    }

    /// Preserve payload values after a failed attempt while making it
    /// impossible for consumers to treat them as current observations.
    func retainingLastSuccessfulData(
        attemptedAt: String,
        errorMessage: String,
        unavailableSince fallbackUnavailableSince: String? = nil,
        workspaceKind overrideWorkspaceKind: RepositoryWorkspaceKind? = nil
    ) -> RepositorySnapshot {
        let successfulAt = resolvedLastSuccessfulScanAt
        let retainedSource: RepositoryDataSource =
            successfulAt == nil
            ? .unknown
            : .lastSuccessful

        return RepositorySnapshot(
            id: id,
            name: name,
            path: path,
            workspaceKind: overrideWorkspaceKind ?? workspaceKind,
            branch: branch,
            status: .error,
            modifiedFileCount: modifiedFileCount,
            addedFileCount: addedFileCount,
            deletedFileCount: deletedFileCount,
            untrackedFileCount: untrackedFileCount,
            stagedFileCount: stagedFileCount,
            unstagedFileCount: unstagedFileCount,
            conflictedFileCount: conflictedFileCount,
            aheadCount: aheadCount,
            behindCount: behindCount,
            hasUpstream: hasUpstream,
            changedFileCount: changedFileCount,
            changedFilesPreview: changedFilesPreview,
            risk: risk,
            lastScannedAt: attemptedAt,
            dataSource: retainedSource,
            lastSuccessfulScanAt: successfulAt,
            lastChangedAt: lastChangedAt,
            lastCommitID: lastCommitID,
            lastCommitSummary: lastCommitSummary,
            lastCommitMetadataAvailable: false,
            lastActivityAt: lastActivityAt,
            unavailableSince: unavailableSince ?? fallbackUnavailableSince ?? attemptedAt,
            errorMessage: errorMessage,
            isPinned: isPinned
        )
    }
}

enum RepositoryReadFailureReason {
    static func conciseMessage(from rawMessage: String?) -> String {
        let message =
            rawMessage?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        if message.contains("超时") || message.contains("timeout") {
            return "读取超时"
        }
        if message.contains("跳过") || message.contains("skip") {
            return "本轮已跳过"
        }
        if message.contains("不可访问")
            || message.contains("权限")
            || message.contains("unavailable")
            || message.contains("permission")
        {
            return "暂时无法访问"
        }
        if message.contains("取消") || message.contains("cancel") {
            return "读取已取消"
        }
        return "读取失败"
    }
}

enum RepositoryRetentionPolicy {
    /// How long a repository with NO prior successful scan is retained
    /// before it is dropped from the snapshot and treated as stale.
    static let unavailableRetentionInterval: TimeInterval = 7 * 24 * 60 * 60

    static func shouldRetain(_ snapshot: RepositorySnapshot, now: Date = Date()) -> Bool {
        // Current healthy repos are always retained.
        guard snapshot.resolvedDataSource != .current || snapshot.status == .error else {
            return true
        }

        // Repos that had at least one successful scan are kept until the user
        // explicitly cleans them up via the stale-repository action. This lets
        // the evaluator surface a `staleRepository` pending item and preserves
        // the last known data for recovery.
        if snapshot.resolvedLastSuccessfulScanAt != nil {
            return true
        }

        // Unknown repos (never successfully scanned) follow a time-based
        // retention so transient errors don't accumulate indefinitely.
        let unavailableAt =
            snapshot.unavailableSince
            .flatMap(DateFormatting.date(from:))
            ?? DateFormatting.date(from: snapshot.lastScannedAt)
        guard let unavailableAt else { return false }
        return now.timeIntervalSince(unavailableAt) <= unavailableRetentionInterval
    }
}

struct RepositoryDataSourcePresentation: Equatable {
    let source: RepositoryDataSource
    let label: String
    let detail: String
}

enum RepositoryDataSourcePresentationBuilder {
    static func build(
        snapshot: RepositorySnapshot,
        now: Date = Date()
    ) -> RepositoryDataSourcePresentation {
        build(
            source: snapshot.resolvedDataSource,
            lastSuccessfulScanAt: snapshot.resolvedLastSuccessfulScanAt,
            lastAttemptedScanAt: snapshot.lastScannedAt,
            now: now
        )
    }

    static func build(
        source: RepositoryDataSource,
        lastSuccessfulScanAt: String?,
        lastAttemptedScanAt: String?,
        now: Date = Date()
    ) -> RepositoryDataSourcePresentation {
        switch source {
        case .current:
            return RepositoryDataSourcePresentation(
                source: .current,
                label: "当前数据",
                detail: "本轮扫描成功"
            )
        case .lastSuccessful:
            let relativeTime =
                lastSuccessfulScanAt.flatMap {
                    DateFormatting.relativeTimeChinese(from: $0, relativeTo: now)
                } ?? "时间未知"
            return RepositoryDataSourcePresentation(
                source: .lastSuccessful,
                label: "上次成功",
                detail: "上次成功 · \(relativeTime)"
            )
        case .unknown:
            let relativeAttempt = lastAttemptedScanAt.flatMap {
                DateFormatting.relativeTimeChinese(from: $0, relativeTo: now)
            }
            return RepositoryDataSourcePresentation(
                source: .unknown,
                label: "数据未知",
                detail: relativeAttempt.map { "读取失败 · \($0)" }
                    ?? "当前读取失败，无可用成功数据"
            )
        }
    }
}

enum RepositoryBranchPresentationBuilder {
    static func build(branch: String, source: RepositoryDataSource) -> String {
        let normalizedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branchIsKnown =
            !normalizedBranch.isEmpty
            && normalizedBranch.lowercased() != "unknown"

        guard source != .unknown, branchIsKnown else {
            return "分支未知"
        }

        return source == .lastSuccessful
            ? "上次 · \(normalizedBranch)"
            : normalizedBranch
    }
}

enum RepositoryActionKind: Equatable {
    case diagnoseReadFailure
    case refreshRepositoryState
    case resolveConflicts
    case confirmBranch
    case synchronizeDivergedBranch
    case pushLocalCommits
    case commitStagedChanges
    case reviewLocalChanges
    case pullRemoteUpdates
    case noActionNeeded
}

struct RepositoryActionState: Equatable {
    let kind: RepositoryActionKind
    let title: String
    let sortPriority: Int
}

extension RepositorySnapshot {
    /// 跨模块统一的"最近活动"时间戳派生：取 `lastActivityAt` 与 `lastChangedAt`
    /// 中较新的有效值（过滤未来时间戳），避免旧的活动标记遮住新提交。
    /// 项目健康概览、项目列表行与 Widget 均使用此口径，保证同一快照在
    /// 三个模块展示一致的活动时间。返回 nil 表示两者都没有可用时间戳。
    static func mostRecentActivityTimestamp(
        lastActivityAt: String?,
        lastChangedAt: String?,
        now: Date = Date()
    ) -> String? {
        mostRecentActivity(
            lastActivityAt: lastActivityAt,
            lastChangedAt: lastChangedAt,
            now: now,
            parser: DateFormatting.TimestampParser()
        )?.timestamp
    }

    /// Parsed companion to `mostRecentActivityTimestamp` for callers that also
    /// need the winning date, or that process a batch of snapshots and can reuse
    /// one `parser` instead of building formatters for every timestamp.
    ///
    /// Ties keep `lastActivityAt`, matching the previous first-wins `.max`
    /// behavior, so the selected timestamp string is unchanged.
    static func mostRecentActivity(
        lastActivityAt: String?,
        lastChangedAt: String?,
        now: Date = Date(),
        parser: DateFormatting.TimestampParser
    ) -> (timestamp: String, date: Date)? {
        var winner: (timestamp: String, date: Date)?
        for candidate in [lastActivityAt, lastChangedAt] {
            guard let timestamp = candidate,
                let date = parser.date(from: timestamp),
                now.timeIntervalSince(date) >= -60
            else { continue }
            if winner == nil || winner!.date < date {
                winner = (timestamp, date)
            }
        }
        return winner
    }
}

struct RepositoryListItemPresentation: Equatable {
    let dataSource: RepositoryDataSourcePresentation
    let action: RepositoryActionState
    let latestCommit: String
    let localChanges: String
    let synchronization: String
    let recentActivity: String
}

enum RepositoryListItemPresentationBuilder {
    static func build(snapshot: RepositorySnapshot, now: Date = Date()) -> RepositoryListItemPresentation {
        RepositoryListItemPresentation(
            dataSource: RepositoryDataSourcePresentationBuilder.build(snapshot: snapshot, now: now),
            action: snapshot.decision.primaryAction,
            latestCommit: latestCommitLabel(snapshot: snapshot, now: now),
            localChanges: localChangesLabel(snapshot: snapshot),
            synchronization: synchronizationLabel(snapshot: snapshot),
            recentActivity: recentActivityLabel(snapshot: snapshot, now: now)
        )
    }

    private static func latestCommitLabel(snapshot: RepositorySnapshot, now: Date) -> String {
        let time = relativeTime(snapshot.lastChangedAt, now: now)
        let summary = snapshot.lastCommitSummary?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty

        if snapshot.resolvedDataSource == .unknown {
            return "提交信息未知"
        }

        if snapshot.lastCommitMetadataAvailable == false {
            guard time != nil || summary != nil else { return "上次成功提交未知" }
            return "上次成功提交 · \(time ?? "时间未知") · \(summary ?? "摘要不可用")"
        }

        if snapshot.resolvedDataSource == .lastSuccessful {
            guard time != nil || summary != nil else { return "上次成功提交未知" }
            return "上次成功提交 · \(time ?? "时间未知") · \(summary ?? "摘要不可用")"
        }

        if time == nil, summary == nil {
            if snapshot.status == .error {
                return "提交信息暂不可用"
            }
            return snapshot.lastCommitMetadataAvailable == true
                ? "暂无提交记录"
                : "提交信息待刷新"
        }

        return "\(time ?? "时间未知") · \(summary ?? "摘要不可用")"
    }

    private static func localChangesLabel(snapshot: RepositorySnapshot) -> String {
        switch snapshot.resolvedDataSource {
        case .unknown:
            return "本地改动未知"
        case .lastSuccessful:
            return "上次成功 · \(snapshot.changedFileCount) 处改动"
        case .current:
            guard snapshot.status != .error else { return "本地改动未知" }
            return "\(snapshot.changedFileCount) 处改动"
        }
    }

    private static func synchronizationLabel(snapshot: RepositorySnapshot) -> String {
        switch snapshot.resolvedDataSource {
        case .unknown:
            return "同步状态未知"
        case .lastSuccessful:
            return "上次成功 · \(currentSynchronizationLabel(snapshot: snapshot))"
        case .current:
            guard snapshot.status != .error else { return "同步状态未知" }
            return currentSynchronizationLabel(snapshot: snapshot)
        }
    }

    private static func currentSynchronizationLabel(snapshot: RepositorySnapshot) -> String {
        if snapshot.hasUpstream == false {
            return "未关联上游"
        }

        if snapshot.hasUpstream == true,
            let aheadCount = snapshot.aheadCount,
            let behindCount = snapshot.behindCount
        {
            return "领先 \(aheadCount) · 落后 \(behindCount)"
        }

        if let aheadCount = snapshot.aheadCount,
            let behindCount = snapshot.behindCount
        {
            return "领先 \(aheadCount) · 落后 \(behindCount)"
        }

        return "同步状态待刷新"
    }

    private static func recentActivityLabel(snapshot: RepositorySnapshot, now: Date) -> String {
        if snapshot.resolvedDataSource == .unknown {
            return "当前活动未知"
        }
        let timestamp = RepositorySnapshot.mostRecentActivityTimestamp(
            lastActivityAt: snapshot.lastActivityAt,
            lastChangedAt: snapshot.lastChangedAt,
            now: now
        )
        guard let timestamp else { return "暂无活动记录" }
        let label = relativeTime(timestamp, now: now) ?? "时间未知"
        return snapshot.resolvedDataSource == .lastSuccessful
            ? "上次活动 · \(label)"
            : label
    }

    private static func relativeTime(_ timestamp: String?, now: Date) -> String? {
        guard let timestamp else { return nil }
        return DateFormatting.relativeTimeChinese(from: timestamp, relativeTo: now)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
