import Foundation

// MARK: - Workspace aggregation

/// Aggregate health and activity metrics across all repositories in a workspace.
/// Each aggregation result supports drill-down to specific repos and raw evidence.

struct WorkspaceAggregation: Codable, Equatable, Sendable {
    let workspaceID: String
    let workspaceName: String
    let computedAt: String  // ISO8601

    // Overall health
    let overallHealth: WorkspaceHealthLevel
    let healthyCount: Int
    let warningCount: Int
    let errorCount: Int

    // Activity
    let totalRepositories: Int
    let activeRepositories: Int  // repos with changes in current scan
    let totalChangedFiles: Int
    let totalCommittedFiles: Int  // staged files
    let totalUncommittedFiles: Int  // unstaged modified/added/deleted
    let totalUntrackedFiles: Int
    let totalConflictedFiles: Int

    // Sync
    let unpushedCommitCount: Int  // sum of aheadCount across repos
    let unpulledCommitCount: Int  // sum of behindCount
    let reposWithUnpushedCommits: Int
    let reposWithUnpulledChanges: Int
    let reposWithoutUpstream: Int

    // Risk
    let highRiskCount: Int
    let mediumRiskCount: Int
    let lowRiskCount: Int

    // Staleness
    let staleRepositoryCount: Int  // repos with no activity in > 7 days
    let unavailableRepositoryCount: Int

    // Errors
    let readErrorCount: Int
    let conflictCount: Int

    // Conflict summary
    let conflictRepositoryNames: [String]

    // Top items for drill-down
    let topChangedRepositories: [RepositoryAggregationSummary]
    let topRiskRepositories: [RepositoryAggregationSummary]
    let staleRepositories: [RepositoryAggregationSummary]
    let errorRepositories: [RepositoryAggregationSummary]

    // All workspace repository summaries (for full drill-down)
    let repositorySummaries: [String: RepositoryAggregationSummary]

    // Cache info
    let isFromCache: Bool
    let computationDurationMs: Double
}

enum WorkspaceHealthLevel: String, Codable, Equatable, Sendable {
    case healthy
    case warning
    case critical
    case unknown

    var displayName: String {
        switch self {
        case .healthy: return "健康"
        case .warning: return "需要注意"
        case .critical: return "需要处理"
        case .unknown: return "未知"
        }
    }

    var systemImage: String {
        switch self {
        case .healthy: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    var color: String {
        switch self {
        case .healthy: return "green"
        case .warning: return "orange"
        case .critical: return "red"
        case .unknown: return "gray"
        }
    }
}

struct RepositoryAggregationSummary: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let branch: String
    let status: RepositoryStatus
    let risk: RiskLevel
    let changedFileCount: Int
    let modifiedFileCount: Int
    let addedFileCount: Int
    let deletedFileCount: Int
    let untrackedFileCount: Int
    let stagedFileCount: Int
    let unstagedFileCount: Int
    let conflictedFileCount: Int
    let aheadCount: Int
    let behindCount: Int
    let hasUpstream: Bool?
    let lastActivityAt: String?
    let dataSource: RepositoryDataSource
    let isPinned: Bool
    let workspaceKind: RepositoryWorkspaceKind?
    let commitReadiness: CommitReadinessLevel

    /// Requires the already-evaluated readiness level so the readiness rule
    /// engine is not run a second time for the same snapshot.
    init(from snapshot: RepositorySnapshot, commitReadiness: CommitReadinessLevel) {
        self.id = snapshot.id
        self.name = snapshot.name
        self.path = snapshot.path
        self.branch = snapshot.branch
        self.status = snapshot.status
        self.risk = snapshot.risk
        self.changedFileCount = snapshot.changedFileCount
        self.modifiedFileCount = snapshot.modifiedFileCount
        self.addedFileCount = snapshot.addedFileCount
        self.deletedFileCount = snapshot.deletedFileCount
        self.untrackedFileCount = snapshot.untrackedFileCount
        self.stagedFileCount = snapshot.stagedFileCount ?? 0
        self.unstagedFileCount =
            snapshot.unstagedFileCount
            ?? (snapshot.modifiedFileCount + snapshot.addedFileCount + snapshot.deletedFileCount)
        self.conflictedFileCount = snapshot.conflictedFileCount ?? 0
        self.aheadCount = snapshot.aheadCount ?? 0
        self.behindCount = snapshot.behindCount ?? 0
        self.hasUpstream = snapshot.hasUpstream
        self.lastActivityAt = snapshot.lastActivityAt
        self.dataSource = snapshot.resolvedDataSource
        self.isPinned = snapshot.isPinned
        self.workspaceKind = snapshot.workspaceKind
        self.commitReadiness = commitReadiness
    }
}

/// One aggregation pass over a workspace list, split for the two consumers of a
/// refresh round: `all` is the map for the UI, `confirmed` the subset the
/// pending-item evaluator reads. Both describe the same pass, so a refresh that
/// needs both aggregations no longer aggregates the confirmed workspaces twice.
struct WorkspaceAggregationRound: Sendable {
    let all: [String: WorkspaceAggregation]
    let confirmed: [String: WorkspaceAggregation]
}

// MARK: - Aggregation engine

/// Aggregates workspace-level metrics from repository snapshots.
/// All computation is pure and runs synchronously for predictable
/// performance; callers are responsible for dispatching to background queues.
enum WorkspaceAggregationEngine {

    static let staleThresholdDays: TimeInterval = 7 * 24 * 60 * 60

    /// Compute the full aggregation for one workspace within a repository set.
    static func aggregate(
        workspace: Workspace,
        allRepositories: [RepositorySnapshot],
        now: Date = Date()
    ) -> WorkspaceAggregation {
        // Filter to the repositories belonging to this workspace. A Set keeps the
        // membership test O(1) instead of rescanning the id list once per
        // repository in the scan result.
        let workspaceRepositoryIDs = Set(workspace.repositoryIDs)
        let workspaceRepos = allRepositories.filter { workspaceRepositoryIDs.contains($0.id) }
        return aggregate(workspace: workspace, repositories: workspaceRepos, now: now)
    }

    /// Compute the full aggregation for one workspace from repositories that are
    /// already known to belong to it.
    ///
    /// Membership filtering is the caller's job so that `aggregateAllPartitioned`
    /// can resolve membership for every workspace in one pass over the scan
    /// result instead of one pass per workspace.
    private static func aggregate(
        workspace: Workspace,
        repositories: [RepositorySnapshot],
        now: Date
    ) -> WorkspaceAggregation {
        let startTime = Date()

        var summaries: [RepositoryAggregationSummary] = []
        summaries.reserveCapacity(repositories.count)
        var staleRepos: [RepositoryAggregationSummary] = []

        // Health counts
        var healthy = 0
        var warnings = 0
        var errors = 0

        // Aggregated counts
        var activeRepos = 0
        var totalChanged = 0
        var totalCommitted = 0
        var totalUncommitted = 0
        var totalUntracked = 0
        var totalConflicted = 0
        var unpushed = 0
        var unpulled = 0
        var reposUnpushed = 0
        var reposUnpulled = 0
        var reposNoUpstream = 0
        var highRisk = 0
        var mediumRisk = 0
        var lowRisk = 0
        var staleCount = 0
        var unavailableCount = 0
        var readErrors = 0
        var conflictRepoNames: [String] = []

        // Single pass over the workspace repositories: health bucketing,
        // aggregate counters and staleness all share one traversal, and every
        // timestamp is parsed at most once.
        for repo in repositories {
            // `decision` runs the readiness rule engine, so evaluate it once and
            // reuse it for both the health bucket and the drill-down summary.
            let readiness = repo.decision.commitReadiness.level
            let summary = RepositoryAggregationSummary(from: repo, commitReadiness: readiness)
            summaries.append(summary)

            // Conflicts escalate to error level regardless of other signals
            if (repo.conflictedFileCount ?? 0) > 0 {
                errors += 1
            } else {
                switch readiness {
                case .ready, .idle:
                    healthy += 1
                case .review, .dirty:
                    warnings += 1
                case .unknown:
                    errors += 1
                }
            }

            if repo.status == .changed { activeRepos += 1 }
            totalChanged += repo.changedFileCount
            totalCommitted += repo.stagedFileCount ?? 0
            let unstaged =
                repo.unstagedFileCount ?? (repo.modifiedFileCount + repo.addedFileCount + repo.deletedFileCount)
            totalUncommitted += unstaged
            totalUntracked += repo.untrackedFileCount
            totalConflicted += repo.conflictedFileCount ?? 0

            if repo.resolvedDataSource != .current || repo.status == .error {
                unavailableCount += 1
            }

            if repo.resolvedDataSource != .current {
                readErrors += 1
            }

            if let ahead = repo.aheadCount, ahead > 0 {
                unpushed += ahead
                reposUnpushed += 1
            }
            if let behind = repo.behindCount, behind > 0 {
                unpulled += behind
                reposUnpulled += 1
            }
            if repo.hasUpstream == false {
                reposNoUpstream += 1
            }

            switch repo.risk {
            case .high: highRisk += 1
            case .medium: mediumRisk += 1
            case .low: lowRisk += 1
            }

            // Staleness: no activity in 7+ days. The drill-down list covers
            // repositories with a stale activity timestamp, while the count also
            // treats a stale last scan of a current repository as stale; both
            // classifications share this single parse.
            if let lastActivity = repo.lastActivityAt ?? repo.lastChangedAt,
                let activityDate = DateFormatting.date(from: lastActivity)
            {
                if now.timeIntervalSince(activityDate) > staleThresholdDays {
                    staleCount += 1
                    staleRepos.append(summary)
                }
            } else if repo.resolvedDataSource == .current {
                // For current repos with no activity timestamp, check lastScanAt
                if let scannedAt = DateFormatting.date(from: repo.lastScannedAt),
                    now.timeIntervalSince(scannedAt) > staleThresholdDays
                {
                    staleCount += 1
                }
            }

            if (repo.conflictedFileCount ?? 0) > 0 {
                conflictRepoNames.append(repo.name)
            }
        }

        let summaryByID = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0) })

        // Sort for top-N drill-down
        let sortedByChanged =
            summaries
            .filter { $0.changedFileCount > 0 }
            .sorted { $0.changedFileCount > $1.changedFileCount }

        let sortedByRisk =
            summaries
            .filter { $0.risk == .high }
            .sorted { $0.changedFileCount > $1.changedFileCount }

        let sortedStaleRepos = staleRepos.sorted { $0.name < $1.name }

        let errorRepos =
            summaries
            .filter { $0.dataSource != .current || $0.commitReadiness == .unknown }
            .sorted { $0.name < $1.name }

        let health: WorkspaceHealthLevel
        if errors > 0 {
            health = .critical
        } else if warnings > 0 || activeRepos > 0 {
            health = .warning
        } else if summaries.isEmpty {
            health = .unknown
        } else {
            health = .healthy
        }

        let duration = Date().timeIntervalSince(startTime) * 1000

        return WorkspaceAggregation(
            workspaceID: workspace.id,
            workspaceName: workspace.name,
            computedAt: DateFormatting.isoString(from: now),
            overallHealth: health,
            healthyCount: healthy,
            warningCount: warnings,
            errorCount: errors,
            totalRepositories: repositories.count,
            activeRepositories: activeRepos,
            totalChangedFiles: totalChanged,
            totalCommittedFiles: totalCommitted,
            totalUncommittedFiles: totalUncommitted,
            totalUntrackedFiles: totalUntracked,
            totalConflictedFiles: totalConflicted,
            unpushedCommitCount: unpushed,
            unpulledCommitCount: unpulled,
            reposWithUnpushedCommits: reposUnpushed,
            reposWithUnpulledChanges: reposUnpulled,
            reposWithoutUpstream: reposNoUpstream,
            highRiskCount: highRisk,
            mediumRiskCount: mediumRisk,
            lowRiskCount: lowRisk,
            staleRepositoryCount: staleCount,
            unavailableRepositoryCount: unavailableCount,
            readErrorCount: readErrors,
            conflictCount: conflictRepoNames.count,
            conflictRepositoryNames: conflictRepoNames,
            topChangedRepositories: Array(sortedByChanged.prefix(5)),
            topRiskRepositories: Array(sortedByRisk.prefix(5)),
            staleRepositories: Array(sortedStaleRepos.prefix(10)),
            errorRepositories: Array(errorRepos.prefix(10)),
            repositorySummaries: summaryByID,
            isFromCache: false,
            computationDurationMs: duration
        )
    }

    /// Compute aggregations for ALL workspaces.
    ///
    /// The single-map form of `aggregateAllPartitioned`; a caller that also needs
    /// the confirmed subset (one refresh round serves both consumers) uses that
    /// one so the pass is not repeated.
    static func aggregateAll(
        workspaces: [Workspace],
        allRepositories: [RepositorySnapshot],
        now: Date = Date()
    ) -> [String: WorkspaceAggregation] {
        aggregateAllPartitioned(
            workspaces: workspaces,
            allRepositories: allRepositories,
            now: now
        ).all
    }

    /// Compute aggregations for ALL workspaces and split out the confirmed ones.
    ///
    /// The confirmed workspaces are usually the whole list, so a caller that
    /// serves both the workspace UI and the pending-item evaluator uses this to
    /// aggregate every workspace once per refresh instead of twice.
    ///
    /// Both maps keep the result the equivalent single-set `aggregateAll` call
    /// produced: each workspace is aggregated from its own membership bucket, and
    /// a duplicated workspace id resolves to the last entry in the order that map
    /// iterated — the passed order for `all`, the confirmed subsequence for
    /// `confirmed`.
    static func aggregateAllPartitioned(
        workspaces: [Workspace],
        allRepositories: [RepositorySnapshot],
        now: Date = Date()
    ) -> WorkspaceAggregationRound {
        var results: [String: WorkspaceAggregation] = [:]
        var confirmedResults: [String: WorkspaceAggregation] = [:]
        results.reserveCapacity(workspaces.count)
        confirmedResults.reserveCapacity(workspaces.count)
        guard !workspaces.isEmpty else {
            return WorkspaceAggregationRound(all: results, confirmed: confirmedResults)
        }

        // Resolve membership once for every workspace, then bucket the scan
        // result in a single pass over it. Filtering per workspace walked the
        // whole scan result once per workspace, so that work grew with
        // workspaces × repositories; it now grows with the number of workspace
        // memberships plus one lookup per repository.
        var workspaceIndicesByRepositoryID: [String: [Int]] = [:]
        workspaceIndicesByRepositoryID.reserveCapacity(allRepositories.count)
        for (workspaceIndex, workspace) in workspaces.enumerated() {
            for repositoryID in workspace.repositoryIDs {
                var indices = workspaceIndicesByRepositoryID[repositoryID] ?? []
                // A repeated id in one workspace still contributes that
                // repository once, matching what the per-workspace filter did.
                if indices.last != workspaceIndex {
                    indices.append(workspaceIndex)
                }
                workspaceIndicesByRepositoryID[repositoryID] = indices
            }
        }

        var repositoriesByWorkspaceIndex = [[RepositorySnapshot]](
            repeating: [], count: workspaces.count
        )
        for repository in allRepositories {
            guard let indices = workspaceIndicesByRepositoryID[repository.id] else { continue }
            for index in indices {
                repositoriesByWorkspaceIndex[index].append(repository)
            }
        }

        for (workspaceIndex, workspace) in workspaces.enumerated() {
            // Bucket order follows `allRepositories`, which is the order the
            // per-workspace filter produced, so every order-dependent field
            // (drill-down lists, conflict names) is unchanged.
            let aggregation = aggregate(
                workspace: workspace,
                repositories: repositoriesByWorkspaceIndex[workspaceIndex],
                now: now
            )
            results[workspace.id] = aggregation
            if workspace.autoSuggestConfirmed {
                confirmedResults[workspace.id] = aggregation
            }
        }
        return WorkspaceAggregationRound(all: results, confirmed: confirmedResults)
    }

    /// Find orphan repositories (not in any workspace).
    static func orphanRepositories(
        workspaces: [Workspace],
        allRepositories: [RepositorySnapshot]
    ) -> [RepositorySnapshot] {
        let groupedIDs = Set(workspaces.flatMap(\.repositoryIDs))
        return allRepositories.filter { !groupedIDs.contains($0.id) }
    }
}

// MARK: - Workspace cache

/// Thread-safe cache for workspace aggregations. Runs computation on a
/// background queue and maintains a TTL-based cache.
actor WorkspaceAggregationCache {
    private var cache: [String: WorkspaceAggregation] = [:]
    private var cacheTimestamps: [String: Date] = [:]
    private let cacheTTL: TimeInterval

    init(cacheTTL: TimeInterval = 30.0) {
        self.cacheTTL = cacheTTL
    }

    func get(workspaceID: String, now: Date = Date()) -> WorkspaceAggregation? {
        guard let aggregation = cache[workspaceID],
            let timestamp = cacheTimestamps[workspaceID],
            now.timeIntervalSince(timestamp) < cacheTTL
        else {
            return nil
        }
        return aggregation
    }

    func set(_ aggregation: WorkspaceAggregation, now: Date = Date()) {
        cache[aggregation.workspaceID] = aggregation
        cacheTimestamps[aggregation.workspaceID] = now
    }

    func invalidate(workspaceID: String? = nil) {
        if let workspaceID {
            cache.removeValue(forKey: workspaceID)
            cacheTimestamps.removeValue(forKey: workspaceID)
        } else {
            cache.removeAll()
            cacheTimestamps.removeAll()
        }
    }

    func getAllValid(now: Date = Date()) -> [String: WorkspaceAggregation] {
        var result: [String: WorkspaceAggregation] = [:]
        for (id, aggregation) in cache {
            if let timestamp = cacheTimestamps[id],
                now.timeIntervalSince(timestamp) < cacheTTL
            {
                result[id] = aggregation
            }
        }
        return result
    }

    /// Returns a diagnostics description of the cache state.
    func diagnostics() -> WorkspaceCacheDiagnostics {
        WorkspaceCacheDiagnostics(
            cachedCount: cache.count,
            cacheTTLSeconds: cacheTTL,
            oldestTimestamp: cacheTimestamps.values.min(),
            newestTimestamp: cacheTimestamps.values.max()
        )
    }
}

struct WorkspaceCacheDiagnostics: Equatable, Sendable {
    let cachedCount: Int
    let cacheTTLSeconds: TimeInterval
    let oldestTimestamp: Date?
    let newestTimestamp: Date?
}
