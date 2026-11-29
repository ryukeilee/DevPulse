import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

// MARK: - Power state

private enum PowerState {
    case normal
    case lowPower
    case onBattery
}

enum ScanRefreshSource: Int, Sendable {
    case timer
    case startup
    case windowReopen
    case foreground
    case wake
    case lifecycleRecovery
    case pathRecovery
    case configuration
    case manual

    var taskPriority: TaskPriority {
        switch self {
        case .manual, .configuration:
            return .userInitiated
        case .pathRecovery, .lifecycleRecovery, .wake, .foreground, .windowReopen, .startup:
            return .utility
        case .timer:
            return .background
        }
    }

    var isAutomatic: Bool {
        switch self {
        case .startup, .timer, .windowReopen, .foreground, .wake, .lifecycleRecovery, .pathRecovery:
            return true
        case .manual, .configuration:
            return false
        }
    }

    fileprivate var preservesSuccessorForMatchingRun: Bool {
        self == .lifecycleRecovery
    }
}

enum ScanLifecycleRefreshEvent: Equatable, Sendable {
    case startup
    case lifecycleRecovery
    case windowReopened
    case applicationBecameActive
    case wake
    case systemTimeChanged
    case pathAvailabilityChanged(rootPath: String?, isAvailable: Bool)
}

struct ScanExecutionRequest: Sendable {
    let config: ScanConfig
    let roots: [String]
    let rootsSignature: String
    let knownRepositoryPaths: [String]
    let ignoredRepositoryPaths: Set<String>
    let forceRepositoryDiscovery: Bool
    let previousSnapshot: AppGroupData?
    let source: ScanRefreshSource
    let metrics: ScanMetricsCollector
    let progressHandler: (@Sendable (RefreshProgress) -> Void)?

    init(
        config: ScanConfig,
        roots: [String],
        rootsSignature: String,
        knownRepositoryPaths: [String],
        ignoredRepositoryPaths: Set<String> = [],
        forceRepositoryDiscovery: Bool,
        previousSnapshot: AppGroupData? = nil,
        source: ScanRefreshSource = .manual,
        metrics: ScanMetricsCollector = ScanMetricsCollector(),
        progressHandler: (@Sendable (RefreshProgress) -> Void)? = nil
    ) {
        self.config = config
        self.roots = roots
        self.rootsSignature = rootsSignature
        self.knownRepositoryPaths = knownRepositoryPaths
        self.ignoredRepositoryPaths = ignoredRepositoryPaths
        self.forceRepositoryDiscovery = forceRepositoryDiscovery
        self.previousSnapshot = previousSnapshot
        self.source = source
        self.metrics = metrics
        self.progressHandler = progressHandler
    }
}
typealias ScanExecution =
    @Sendable (ScanExecutionRequest) async -> (
        data: AppGroupData, warnings: [String], discoveredRepositoryPaths: [String]
    )
typealias RepositoryRetryExecution =
    @Sendable (
        _ config: ScanConfig,
        _ previousSnapshot: RepositorySnapshot
    ) async -> RepositorySnapshot?

protocol RefreshMeasurementSink: Sendable {
    func record(name: String, duration: TimeInterval, calls: Int)
}

private struct DeferredScanRefresh {
    let forceRepositoryDiscovery: Bool
    let source: ScanRefreshSource

    func merging(
        forceRepositoryDiscovery: Bool,
        source: ScanRefreshSource
    ) -> DeferredScanRefresh {
        DeferredScanRefresh(
            forceRepositoryDiscovery: self.forceRepositoryDiscovery || forceRepositoryDiscovery,
            source: self.source.rawValue >= source.rawValue ? self.source : source
        )
    }
}

/// Coalesces scan refresh requests without retaining UI or scanner state.
struct ScanRefreshCoordinator {
    struct Request: Equatable {
        let signature: String
        let forceRepositoryDiscovery: Bool
        let source: ScanRefreshSource

        init(
            signature: String,
            forceRepositoryDiscovery: Bool,
            source: ScanRefreshSource = .manual
        ) {
            self.signature = signature
            self.forceRepositoryDiscovery = forceRepositoryDiscovery
            self.source = source
        }

        var taskPriority: TaskPriority { source.taskPriority }
        var isAutomatic: Bool { source.isAutomatic }

        fileprivate var preservesSuccessorForMatchingRun: Bool {
            forceRepositoryDiscovery || source.preservesSuccessorForMatchingRun
        }
    }

    private var scheduled: Request?
    private var running: Request?
    private var runningWasCancelled = false

    var nextRequest: Request? { scheduled }
    var runningRequest: Request? { running }
    var hasWork: Bool { scheduled != nil || running != nil }
    var isRunningCancelled: Bool { running != nil && runningWasCancelled }

    @discardableResult
    mutating func request(
        signature: String,
        forceRepositoryDiscovery: Bool,
        source: ScanRefreshSource = .manual
    ) -> Bool {
        let incoming = Request(
            signature: signature,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            source: source
        )

        if let running, signature == running.signature {
            if runningWasCancelled {
                return mergeScheduled(incoming)
            }

            if let scheduled {
                if scheduled.signature == signature,
                    scheduled.preservesSuccessorForMatchingRun
                {
                    // A normal duplicate must not erase a forced or lifecycle
                    // recovery successor that was already retained.
                    return false
                }

                // The active run is still valid and scope returned to it before
                // cancellation. Drop the now-obsolete different-scope successor.
                self.scheduled = nil
                return false
            }

            if incoming.preservesSuccessorForMatchingRun {
                return mergeScheduled(incoming)
            }

            // The active run is still valid, so an ordinary same-signature
            // duplicate is redundant.
            return false
        }

        if let scheduled {
            let replacement = Request(
                signature: signature,
                forceRepositoryDiscovery: scheduled.forceRepositoryDiscovery || forceRepositoryDiscovery,
                source: dominantSource(scheduled.source, incoming.source)
            )
            guard replacement != scheduled else { return false }
            self.scheduled = replacement
            return true
        }

        guard let running else {
            scheduled = incoming
            return true
        }

        guard signature != running.signature || runningWasCancelled else { return false }
        scheduled = incoming
        return true
    }

    @discardableResult
    mutating func requestForced(
        signature: String,
        source: ScanRefreshSource = .manual
    ) -> Bool {
        request(
            signature: signature,
            forceRepositoryDiscovery: true,
            source: source
        )
    }

    mutating func markRunningCancelled() {
        guard running != nil else { return }
        runningWasCancelled = true
    }

    mutating func retainOnlyRecovery(
        signature: String,
        forceRepositoryDiscovery: Bool = false
    ) {
        scheduled = Request(
            signature: signature,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            source: .lifecycleRecovery
        )
        markRunningCancelled()
    }

    mutating func discardScheduledAutomaticRequests() {
        if scheduled?.isAutomatic == true {
            scheduled = nil
        }
    }

    mutating func cancelAll() {
        scheduled = nil
        running = nil
        runningWasCancelled = false
    }

    mutating func beginNext() -> Request? {
        guard running == nil, let scheduled else { return nil }
        self.scheduled = nil
        running = scheduled
        runningWasCancelled = false
        return scheduled
    }

    mutating func completeCurrent() -> Request? {
        running = nil
        runningWasCancelled = false
        return scheduled
    }

    private mutating func mergeScheduled(_ incoming: Request) -> Bool {
        guard let scheduled else {
            self.scheduled = incoming
            return true
        }

        let replacement: Request
        if scheduled.signature == incoming.signature {
            replacement = Request(
                signature: incoming.signature,
                forceRepositoryDiscovery: scheduled.forceRepositoryDiscovery
                    || incoming.forceRepositoryDiscovery,
                source: dominantSource(scheduled.source, incoming.source)
            )
        } else {
            replacement = incoming
        }
        guard replacement != scheduled else { return false }
        self.scheduled = replacement
        return true
    }

    private func dominantSource(
        _ lhs: ScanRefreshSource,
        _ rhs: ScanRefreshSource
    ) -> ScanRefreshSource {
        lhs.rawValue >= rhs.rawValue ? lhs : rhs
    }
}

enum ScanSchedulerPolicy {
    static func migratedBuiltInPaths(
        configWasLoaded: Bool,
        configuredBuiltIns: Set<String>,
        directoryBuiltIns: Set<String>,
        defaultBuiltIns: Set<String>
    ) -> Set<String> {
        if configWasLoaded { return configuredBuiltIns }
        return directoryBuiltIns.isEmpty ? defaultBuiltIns : directoryBuiltIns
    }
    struct StartupRefreshDecision: Equatable {
        let shouldRefreshImmediately: Bool
        let forceRepositoryDiscovery: Bool
    }

    static func startupRefreshDecision(
        snapshotIsFresh: Bool,
        currentRootsSignature: String,
        lastDiscoveryRootsSignature: String?
    ) -> StartupRefreshDecision {
        let rootsChanged = currentRootsSignature != (lastDiscoveryRootsSignature ?? "")
        return StartupRefreshDecision(
            shouldRefreshImmediately: !snapshotIsFresh || rootsChanged,
            forceRepositoryDiscovery: rootsChanged
        )
    }

    static func shouldRefreshForLifecycle(
        lastSuccessfulRefreshAt: Date?,
        refreshPhase: RefreshPhase,
        now: Date = Date()
    ) -> Bool {
        if refreshPhase == .failure || refreshPhase == .degraded {
            return true
        }

        return RefreshStatusFormatter.freshness(
            for: lastSuccessfulRefreshAt,
            now: now
        ) != .fresh
    }

    static func repositoriesNeedingPathRefresh(
        _ repositories: [RepositorySnapshot],
        under rootPath: String?,
        isAvailable: Bool,
        pathIsReachable: (String) -> Bool
    ) -> [RepositorySnapshot] {
        if !isAvailable, rootPath == nil {
            return []
        }
        let canonicalRoot = rootPath.map(RepositoryIdentity.canonicalPath)
        return repositories.filter { repository in
            if let canonicalRoot,
                !RepositoryIdentity.isSameOrDescendantPath(
                    repository.path,
                    of: canonicalRoot
                )
            {
                return false
            }

            if isAvailable {
                return repository.needsReadRetry && pathIsReachable(repository.path)
            }
            return true
        }
    }

    static let repositoryRediscoveryInterval: TimeInterval = 60 * 60

    static func allRepositoryDataUnavailable(_ repositories: [RepositorySnapshot]) -> Bool {
        RepositoryDataAvailability.allUnavailable(repositories)
    }

    struct WidgetReloadDecision: Equatable {
        let shouldRequest: Bool
        let detail: String
    }

    struct WakeRefreshDecision: Equatable {
        let shouldRefreshImmediately: Bool
        let forceRepositoryDiscovery: Bool
        let detail: String
    }

    static func shouldRediscoverRepositories(
        forceRepositoryDiscovery: Bool,
        knownRepositoryPaths: [String],
        lastRepositoryDiscoveryAt: Date?,
        currentScanRootsSignature: String = "",
        lastScanRootsSignature: String? = "",
        now: Date = Date()
    ) -> Bool {
        if forceRepositoryDiscovery || knownRepositoryPaths.isEmpty {
            return true
        }

        guard lastScanRootsSignature == currentScanRootsSignature else {
            return true
        }

        guard let lastRepositoryDiscoveryAt else {
            return true
        }

        return now.timeIntervalSince(lastRepositoryDiscoveryAt) >= repositoryRediscoveryInterval
    }

    static func shouldPreserveDiscoveryScopeAfterIncompleteRefresh(
        knownRepositoryPaths: [String],
        currentScanRootsSignature: String,
        lastScanRootsSignature: String?
    ) -> Bool {
        !knownRepositoryPaths.isEmpty
            && lastScanRootsSignature == currentScanRootsSignature
    }

    static func scanRootsSignature(_ scanRoots: [String]) -> String {
        scanRoots
            .map {
                ScanLocationProvider.canonicalExistingFilePath($0, resolveBuiltIn: true)
            }
            .sorted()
            .joined(separator: "\n")
    }

    static func shouldRequestWidgetReload(
        previousSnapshot: AppGroupData,
        nextSnapshot: AppGroupData,
        reason: String
    ) -> Bool {
        widgetReloadDecision(
            previousSnapshot: previousSnapshot,
            nextSnapshot: nextSnapshot,
            reason: reason
        ).shouldRequest
    }

    static func widgetReloadDecision(
        previousSnapshot: AppGroupData,
        nextSnapshot: AppGroupData,
        reason: String
    ) -> WidgetReloadDecision {
        // "scan" 与 "scan-nochanges" 都走内容比较：无变化扫描的写回仅用于
        // 清除 isRefreshing，快照内容无实质变化时跳过 reload（空闲扫描每小时
        // 6–12 次都 reload 属于无意义开销；Widget 会在 60 秒内自愈重读）。
        guard reason == "scan" || reason == "scan-nochanges" else {
            return WidgetReloadDecision(
                shouldRequest: true,
                detail: "此次同步由 \(reason) 触发，不走扫描内容比较，已直接请求 Widget reload。"
            )
        }

        if hasMeaningfulSnapshotChanges(previousSnapshot: previousSnapshot, nextSnapshot: nextSnapshot) {
            return WidgetReloadDecision(
                shouldRequest: true,
                detail: "共享快照内容发生变化，已请求 Widget reload。"
            )
        }

        return WidgetReloadDecision(
            shouldRequest: false,
            detail: "共享快照无实质变化，本次跳过 Widget reload。"
        )
    }

    static func wakeRefreshDecision(
        lastScanAt: Date?,
        refreshPhase: RefreshPhase,
        sleepBeganAt: Date?,
        refreshStartedAt: Date?,
        refreshCompletedAt: Date?,
        now: Date = Date()
    ) -> WakeRefreshDecision {
        if refreshPhase == .refreshing,
            let sleepBeganAt,
            let refreshStartedAt,
            refreshStartedAt <= sleepBeganAt,
            refreshCompletedAt == nil || refreshCompletedAt.map({ $0 < sleepBeganAt }) == true
        {
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "系统休眠前刷新尚未完成，唤醒后立即补一次刷新恢复状态。"
            )
        }

        if refreshPhase == .failure {
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "上次刷新处于失败状态，唤醒后立即重试恢复。"
            )
        }

        if refreshPhase == .degraded {
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "上次只有部分仓库刷新成功，唤醒后立即重试未确认项目。"
            )
        }

        switch RefreshStatusFormatter.freshness(for: lastScanAt, now: now) {
        case .fresh:
            return WakeRefreshDecision(
                shouldRefreshImmediately: false,
                forceRepositoryDiscovery: false,
                detail: "当前共享快照仍然新鲜，唤醒后仅恢复后台定时器。"
            )
        case .stale:
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "共享快照已超过 10 分钟未刷新，唤醒后立即补一次刷新。"
            )
        case .expired:
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "共享快照已超过 30 分钟未刷新，唤醒后立即补一次刷新。"
            )
        case .unknown:
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "还没有可用的刷新记录，唤醒后立即执行首次恢复刷新。"
            )
        }
    }

    static func hasMeaningfulSnapshotChanges(
        previousSnapshot: AppGroupData,
        nextSnapshot: AppGroupData
    ) -> Bool {
        guard previousSnapshot.scanSummary == nextSnapshot.scanSummary,
            previousSnapshot.repositories.count == nextSnapshot.repositories.count
        else {
            return true
        }

        return zip(previousSnapshot.repositories, nextSnapshot.repositories)
            .contains { !isMeaningfullySameRepository(previous: $0, next: $1) }
    }

    private static func isMeaningfullySameRepository(
        previous: RepositorySnapshot,
        next: RepositorySnapshot
    ) -> Bool {
        previous.id == next.id
            && previous.name == next.name
            && previous.path == next.path
            && previous.branch == next.branch
            && previous.status == next.status
            && previous.modifiedFileCount == next.modifiedFileCount
            && previous.addedFileCount == next.addedFileCount
            && previous.deletedFileCount == next.deletedFileCount
            && previous.untrackedFileCount == next.untrackedFileCount
            && previous.stagedFileCount == next.stagedFileCount
            && previous.unstagedFileCount == next.unstagedFileCount
            && previous.conflictedFileCount == next.conflictedFileCount
            && previous.aheadCount == next.aheadCount
            && previous.behindCount == next.behindCount
            && previous.hasUpstream == next.hasUpstream
            && previous.changedFileCount == next.changedFileCount
            && previous.changedFilesPreview == next.changedFilesPreview
            && previous.risk == next.risk
            && previous.resolvedDataSource == next.resolvedDataSource
            && (previous.resolvedDataSource == .current
                || previous.resolvedLastSuccessfulScanAt == next.resolvedLastSuccessfulScanAt)
            && previous.lastChangedAt == next.lastChangedAt
            && previous.lastCommitID == next.lastCommitID
            && previous.lastCommitSummary == next.lastCommitSummary
            && previous.lastCommitMetadataAvailable == next.lastCommitMetadataAvailable
            && previous.lastActivityAt == next.lastActivityAt
            && previous.unavailableSince == next.unavailableSince
            && previous.errorMessage == next.errorMessage
            && previous.isPinned == next.isPinned
    }
}

struct ScanSelfCheckReport {
    let success: Bool
    let refreshPhase: RefreshPhase
    let snapshotStoreState: SnapshotStoreState
    let widgetReloadState: WidgetReloadState
    let generatedAt: String?
    let writtenAt: String?
    let reloadRequestedAt: Date?
    let sharedReadError: String?
    let sharedWriteError: String?
    let widgetSnapshotReadError: String?
    let validationIssues: [String]
    let repositoryCount: Int
    let scanMetrics: ScanMetrics?

    var renderedOutput: String {
        var lines = [
            "self_check.result=\(success ? "pass" : "fail")",
            "self_check.refresh_phase=\(label(for: refreshPhase))",
            "self_check.snapshot_store=\(label(for: snapshotStoreState))",
            "self_check.widget_reload=\(label(for: widgetReloadState))",
            "self_check.repository_count=\(repositoryCount)",
            "self_check.validation=\(validationIssues.isEmpty ? "pass" : "mismatch")",
        ]

        if let generatedAt {
            lines.append("self_check.generated_at=\(generatedAt)")
        }
        if let writtenAt {
            lines.append("self_check.written_at=\(writtenAt)")
        }
        if let reloadRequestedAt {
            lines.append("self_check.reload_requested_at=\(DateFormatting.displayString(from: reloadRequestedAt))")
        }
        if let sharedReadError, !sharedReadError.isEmpty {
            lines.append("self_check.shared_read_error=\(sharedReadError)")
        }
        if let sharedWriteError, !sharedWriteError.isEmpty {
            lines.append("self_check.shared_write_error=\(sharedWriteError)")
        }
        if let widgetSnapshotReadError, !widgetSnapshotReadError.isEmpty {
            lines.append("self_check.widget_snapshot_error=\(widgetSnapshotReadError)")
        }
        if !validationIssues.isEmpty {
            lines.append("self_check.validation_issues=\(validationIssues.joined(separator: " | "))")
        }
        if let scanMetrics {
            lines.append("self_check.scan_elapsed_ms=\(Int((scanMetrics.elapsed * 1_000).rounded()))")
            lines.append("self_check.scan_discovery=\(label(for: scanMetrics.discoveryMode))")
            lines.append("self_check.scan_discovery_ms=\(Int((scanMetrics.discoveryElapsed * 1_000).rounded()))")
            lines.append("self_check.scan_repository_count=\(scanMetrics.discoveredRepositoryCount)")
            lines.append("self_check.scan_repository_reads=\(scanMetrics.repositoryReadCount)")
            lines.append("self_check.scan_reused_snapshots=\(scanMetrics.reusedRepositorySnapshotCount)")
            lines.append("self_check.scan_git_calls=\(scanMetrics.gitCommandCount)")
            lines.append("self_check.scan_git_status_calls=\(scanMetrics.gitStatusCommandCount)")
            lines.append("self_check.scan_git_log_calls=\(scanMetrics.gitLogCommandCount)")
            lines.append("self_check.scan_git_timeouts=\(scanMetrics.gitTimeoutCount)")
            lines.append("self_check.scan_git_cancellations=\(scanMetrics.gitCancellationCount)")
            lines.append("self_check.scan_git_failures=\(scanMetrics.gitFailureCount)")
            lines.append("self_check.scan_peak_git_concurrency=\(scanMetrics.peakConcurrentGitCommandCount)")
            lines.append("self_check.scan_peak_full_concurrency=\(scanMetrics.peakConcurrentFullScanCount)")
        }

        return lines.joined(separator: "\n")
    }

    private func label(for refreshPhase: RefreshPhase) -> String {
        switch refreshPhase {
        case .idle:
            return "idle"
        case .refreshing:
            return "refreshing"
        case .success:
            return "success"
        case .degraded:
            return "degraded"
        case .failure:
            return "failure"
        }
    }

    private func label(for snapshotStoreState: SnapshotStoreState) -> String {
        switch snapshotStoreState {
        case .idle:
            return "idle"
        case .restored:
            return "restored"
        case .verified:
            return "verified"
        case .failed:
            return "failed"
        }
    }

    private func label(for widgetReloadState: WidgetReloadState) -> String {
        switch widgetReloadState {
        case .idle:
            return "idle"
        case .requested:
            return "requested"
        case .skipped:
            return "skipped"
        }
    }

    private func label(for discoveryMode: RepositoryDiscoveryMode) -> String {
        switch discoveryMode {
        case .empty:
            return "empty"
        case .reusedKnown:
            return "reused_known"
        case .reusedCache:
            return "reused_cache"
        case .walked:
            return "walked"
        case .incomplete:
            return "incomplete"
        }
    }
}

/// Serializes activity archive writes so an older asynchronous save cannot
/// publish after a newer round and overwrite it with stale content.
private actor ActivityEventSaveQueue {
    func save(
        _ events: [ActivityEvent],
        using store: ActivityEventStore
    ) -> Result<[ActivityEvent], ActivityEventStoreError> {
        store.save(events)
    }
}

enum StartupRestoreDetailBuilder {
    static func build(
        source: SharedSnapshotReadSource,
        persistenceState: SharedSnapshotPersistenceState,
        repositoryCount: Int
    ) -> String {
        switch (source, persistenceState) {
        case (.primary, .committed):
            return "启动时已恢复 \(repositoryCount) 个仓库的共享快照。"
        case (.migratedPrimary, .migrated):
            return "启动时已迁移旧版共享快照，并保守恢复 \(repositoryCount) 个仓库。"
        case (.migratedPrimary, .recovered):
            return "原共享快照不可用，启动时已重建空白恢复快照，等待重新扫描确认。"
        case (.backup, .recovered):
            return "主快照不可用，启动时已从最后验证备份恢复 \(repositoryCount) 个仓库；等待重新扫描确认。"
        case (.primary, .recovered):
            return "启动时已读取恢复快照，仓库状态待重新扫描确认。"
        default:
            return "启动时已读取共享快照，仓库状态待重新扫描确认。"
        }
    }
}

/// Shared synchronous root collection. Bookmark side effects remain with the
/// caller; no caching or security-scope lifetime changes are introduced here.
enum ScanRootResolver {
    enum WarningContext { case settings, scan }

    static func resolve(
        _ configuration: ScanLocationConfiguration,
        warningContext: WarningContext,
        resolveCustomURL: (CustomScanDirectory) -> URL?
    ) -> (roots: [String], warning: String?) {
        assemble(configuration, warningContext: warningContext) { index in
            resolveCustomURL(configuration.customDirectories[index])
        }
    }

    /// Resolves the custom-directory URLs with bounded concurrency and then
    /// assembles exactly like `resolve`. Each resolution is a synchronous XPC
    /// round trip to the bookmark agent, so a small pool overlaps the waits.
    ///
    /// Only the *timing* of the resolutions changes: every resolved URL is put
    /// back at its original index and the shared assembly walks the original
    /// order, so the root set, its order, the counters and the warning text are
    /// identical to the sequential path. Read-only resolution only — bookmark
    /// refresh/persist stays with the caller's sequential path.
    static func resolveConcurrently(
        _ configuration: ScanLocationConfiguration,
        warningContext: WarningContext,
        maximumConcurrentResolutions: Int = maximumConcurrentBookmarkResolutions,
        resolveCustomURL: @escaping @Sendable (CustomScanDirectory) -> URL?
    ) async -> (roots: [String], warning: String?) {
        let directories = configuration.customDirectories
        guard directories.count > 1 else {
            return resolve(configuration, warningContext: warningContext, resolveCustomURL: resolveCustomURL)
        }
        // A non-positive width must degrade to the sequential path rather than
        // skipping every fill iteration, which would return an all-nil buffer.
        let width = max(1, min(maximumConcurrentResolutions, directories.count))
        let resolvedURLs: [URL?] = await withTaskGroup(of: (offset: Int, url: URL?).self) { group in
            var buffer = [URL?](repeating: nil, count: directories.count)
            var pending = 0
            while pending < width {
                let offset = pending
                group.addTask { (offset, resolveCustomURL(directories[offset])) }
                pending += 1
            }
            while let finished = await group.next() {
                buffer[finished.offset] = finished.url
                if pending < directories.count {
                    let offset = pending
                    group.addTask { (offset, resolveCustomURL(directories[offset])) }
                    pending += 1
                }
            }
            return buffer
        }
        return assemble(configuration, warningContext: warningContext) { index in
            resolvedURLs[index]
        }
    }

    /// Concurrency width for security-scoped bookmark resolution. Bounded so the
    /// blocking XPC waits cannot saturate the cooperative pool or starve the UI.
    static let maximumConcurrentBookmarkResolutions = 6

    private static func assemble(
        _ configuration: ScanLocationConfiguration,
        warningContext: WarningContext,
        customURLAtIndex: (Int) -> URL?
    ) -> (roots: [String], warning: String?) {
        let enabledBuiltIns = ScanLocationProvider.builtInLocations
            .map(ScanLocationProvider.expandTilde)
            .filter { configuration.enabledBuiltInPaths.contains($0) }
        var roots: [String] = []
        var inaccessibleCount = 0
        var containerCount = 0

        func append(_ rawPath: String) {
            let path = ScanLocationProvider.canonicalExistingFilePath(rawPath)
            guard !ScanLocationProvider.isLikelySandboxContainerPath(path) else {
                containerCount += 1
                return
            }
            var isDirectory: ObjCBool = false
            if !(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                inaccessibleCount += 1
            }
            // Retain unavailable roots so a later scan can recover automatically.
            roots.append(path)
        }

        enabledBuiltIns.forEach(append)
        for (index, directory) in configuration.customDirectories.enumerated() {
            append(customURLAtIndex(index)?.path ?? directory.path)
        }

        let deduped = Array(Set(roots)).sorted()
        let warning: String?
        if deduped.isEmpty {
            warning =
                warningContext == .settings
                ? "未发现可用的扫描目录。请在 Settings 启用一个默认目录或添加真实的仓库根目录后再刷新。"
                : "没有找到可用的扫描目录。请在设置中添加一个真实的仓库根目录。"
        } else if containerCount > 0 {
            warning = "检测到沙盒容器路径，已忽略。请把扫描目录改回真实用户目录。"
        } else if inaccessibleCount > 0 {
            warning =
                warningContext == .settings
                ? "部分目录权限失效，请在 Settings 重新授权。"
                : "部分目录权限失效，请在设置中重新授权。"
        } else {
            warning = nil
        }
        return (deduped, warning)
    }
}

/// Manages background scan scheduling with low-power safeguards.
///
/// Key behaviors:
/// - Scan interval starts at 5 min, extends to 10/20/30 min when N consecutive
///   scans show no change.
/// - On low-power mode or battery, interval floor raises to 15 min.
/// - Per-git-command timeout enforced at 5s; overall scan timeout at 60s.
/// - Widget Extension only reads JSON, never scans.
@MainActor
final class ScanScheduler: ObservableObject {
    @Published var lastResult: AppGroupData = .empty()
    @Published var isScanning = false
    @Published var lastScanAt: Date?
    @Published var refreshPhase: RefreshPhase = .idle
    @Published var refreshFailureMessage: String?
    @Published private(set) var sharedSnapshotSyncFailureMessage: String?
    @Published var gitAvailable: Bool = true
    @Published var appGroupAvailable: Bool = true
    @Published var warnings: [String] = []
    @Published var scanRootAccessWarning: String?
    @Published private(set) var scanLocationConfiguration = ScanLocationConfiguration(
        enabledBuiltInPaths: [],
        customDirectories: []
    )
    var scanDirectories: [CustomScanDirectory] { scanLocationConfiguration.customDirectories }
    @Published var diagnostics = DiagnosticsSnapshot()
    @Published var diagnosticEvents: [DiagnosticEvent] = []
    @Published private(set) var activityEvents: [ActivityEvent] = []

    /// The activity event list that the archive is known to hold (or is being
    /// written with right now).
    ///
    /// `activityEvents` is the in-memory list and is updated as soon as a round
    /// merges its events; writes are asynchronous and can fail. A round only
    /// skips its write when `merged` equals this marker, so the marker must
    /// never claim more than the archive really holds:
    /// - it is set when a write of exactly that list is dispatched;
    /// - a failed write clears it again (while it is still the current marker),
    ///   so the next round retries instead of leaving `activity-events.json`
    ///   permanently stale;
    /// - a successful write re-affirms it.
    ///
    /// `nil` means "no archive confirmed on disk" (missing archive, load
    /// failure, or a failed save).
    private var lastPersistedActivityEvents: [ActivityEvent]?
    private let activityEventSaveQueue = ActivityEventSaveQueue()
    @Published private(set) var ignoredRepositories: [IgnoredRepository] = []
    @Published private(set) var retryingRepositoryIDs: Set<String> = []
    @Published private(set) var lastScanMetrics: ScanMetrics?
    @Published private(set) var lastRefreshDiagnostics: RefreshDiagnostics?
    @Published var scanIntervalSeconds: TimeInterval = 300
    @Published var powerState: String = "normal"

    /// Helper to compute a health assessment from history store data.
    func healthAssessment(
        for repositoryID: String,
        repositoryName: String
    ) async -> RepositoryHealthAssessment? {
        guard let historyStore else { return nil }
        switch historyStore.load(for: repositoryID) {
        case .success(let entries):
            return RepositoryHealthEngine.assess(
                repositoryID: repositoryID,
                repositoryName: repositoryName,
                entries: entries
            )
        case .failure:
            return nil
        }
    }

    var historyDiagnostics: HistoryDiagnosticsSnapshot? {
        historyStore?.diagnosticsSnapshot()
    }
    @Published private(set) var currentProgress: RefreshProgress?
    @Published var workspaces: [Workspace] = []
    @Published var workspaceAggregations: [String: WorkspaceAggregation] = [:]
    @Published private(set) var workspaceSuggestionCandidates: [WorkspaceAutoSuggestCandidate] = []
    @Published var pendingItems: [PendingItem] = []
    @Published var pendingItemWidgetSummary: PendingItemWidgetSummary = .empty()
    @Published var pendingItemEvaluationDurationMs: Double = 0
    private let workspaceStore: WorkspaceStore
    let pendingItemStore: PendingItemStore
    let pendingItemNotificationStore: PendingItemNotificationStore

    private var backgroundTimer: Timer?
    private var consecutiveNoChanges = 0
    private var backgroundScanningEnabled = false
    // Notification tokens are created, replaced, and normally removed on the
    // main actor. `deinit` is nonisolated in Swift 6, so these opaque,
    // non-Sendable handles need unsafe storage solely for final unregistering.
    nonisolated(unsafe) private var powerStateObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceSleepObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceWakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceSessionInactiveObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceSessionActiveObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceVolumeMountedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceVolumeUnmountedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var applicationDidBecomeActiveObserver: NSObjectProtocol?
    nonisolated(unsafe) private var applicationTerminateObserver: NSObjectProtocol?
    nonisolated(unsafe) private var systemClockDidChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var systemTimeZoneDidChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var calendarDayChangedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var lastSystemSleepAt: Date?
    private var lastWakeScanSubmittedAt: Date?
    private var lastWidgetReloadedAt: Date?
    private(set) var lastFreshnessRecalculationAt: Date?
    private var refreshCoordinator = ScanRefreshCoordinator()
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var selfCheckTask: Task<ScanSelfCheckReport, Never>?
    private var selfCheckGeneration = 0
    private var refreshDebounceTask: Task<Void, Never>?
    private var workspaceAggregationGeneration: UInt64 = 0
    private var pendingItemEvaluationGeneration: UInt64 = 0
    private var workspaceSuggestionGeneration: UInt64 = 0
    private var deferredScanRefresh: DeferredScanRefresh?
    private var workSuspended = false
    private var sessionInactive = false
    private var terminating = false
    private let scanExecution: ScanExecution
    private var repositoryRetryExecution: RepositoryRetryExecution
    private var repositoryRetryTasks: [String: Task<Void, Never>] = [:]
    private var pendingRepositoryRefreshRequirements: [String: Bool] = [:]
    private var repositoryRetryGeneration = 0
    private var repositoryRetryDrainTask: Task<Void, Never>?
    private var repositoryRetryDrainGeneration = 0
    private var repositoryRetryDrainWaiters: [CheckedContinuation<Void, Never>] = []
    /// Timeout in seconds for waiting on repository retry drain before
    /// proceeding with a new scan regardless.
    private static let repositoryRetryDrainTimeout: TimeInterval = 2.0
    /// Entry count above which recording history also trims the archive. The trim is
    /// part of the same save, so the round's returned archive view still matches disk.
    private static let backgroundHistoryCompactionThreshold = 8000
    private let activityEventStore: ActivityEventStore?
    private let measurementObserver: RefreshMeasurementSink?
    let historyStore: RepositoryHistoryStore?
    private var workspaceLoadingAttempted = false
    private var pendingItemsLoadingAttempted = false
    private var configLoadedFromPersistence = false
    private var activityRepositoryIDMigrations: [String: String] = [:]
    private var requiresStartupScopeRefresh = false

    // Config persistence
    private let configKey = "scan_config_json"
    private let scanDirectoriesKey = "scan_directories_json"
    private let scanLocationsKey = "scan_locations_v1_json"
    private let pinnedKey = "pinned_repo_ids"
    private let lastScanIntervalKey = "last_scan_interval"
    private let lastRepositoryDiscoveryAtKey = "last_repository_discovery_at"
    private let lastDiscoveredRepositoryPathsKey = "last_discovered_repository_paths"
    private let lastRepositoryDiscoveryScanRootsKey = "last_repository_discovery_scan_roots"
    private let ignoredRepositoriesKey = "ignored_repositories_v1_json"
    private let legacyIgnoredRepositoryPathsKey = "ignored_repository_paths"

    // MARK: - Workspace management

    func loadWorkspaces() {
        guard !workspaceLoadingAttempted else { return }
        workspaceLoadingAttempted = true
        switch workspaceStore.load() {
        case .success(let archive):
            self.workspaces = archive.workspaces
            // Run initial migration for pinned repos not yet in workspaces
            let result = WorkspaceMigrationEngine.migrateFromExistingData(
                pinnedRepositoryIDs: pinnedRepoIDs,
                allRepositories: lastResult.repositories,
                existingWorkspaces: archive.workspaces
            )
            if result.workspacesCreated > 0 {
                for ws in archive.workspaces {
                    _ = workspaceStore.upsertWorkspace(ws)
                }
                // Create new workspaces for pinned repos
                for i in 0..<result.workspacesCreated {
                    let pinnedRepoIDs = Array(pinnedRepoIDs).sorted()
                    if i < pinnedRepoIDs.count {
                        let repoID = pinnedRepoIDs[i]
                        if let repo = lastResult.repositories.first(where: { $0.id == repoID }) {
                            let ws = Workspace(
                                name: repo.name,
                                sortOrder: workspaces.count + i,
                                isPinned: true,
                                repositoryIDs: [repoID],
                                groupingBasis: .singleRepository,
                                autoSuggestConfirmed: true
                            )
                            _ = workspaceStore.upsertWorkspace(ws)
                        }
                    }
                }
                // Reload
                if case .success(let updated) = workspaceStore.load() {
                    self.workspaces = updated.workspaces
                }
            }
        case .failure:
            self.workspaces = []
        }
    }

    /// Recompute workspace aggregations after a scan completes.
    ///
    /// Returns the round's task so a derivation of the same scan result (the
    /// pending-item evaluation started right after) can consume the confirmed
    /// subset instead of aggregating the confirmed workspaces a second time.
    @discardableResult
    private func refreshWorkspaceAggregations() -> Task<WorkspaceAggregationRound, Never> {
        let repos = lastResult.repositories
        // Both consumers of this round read the same list. Confirmed workspaces
        // stay first so a duplicated workspace id still resolves to its
        // unconfirmed entry for the published map, which is the precedence the
        // previous two-call merge produced.
        let allWorkspaces =
            workspaces.filter(\.autoSuggestConfirmed)
            + workspaces.filter { !$0.autoSuggestConfirmed }
        workspaceAggregationGeneration &+= 1
        let generation = workspaceAggregationGeneration

        return Task.detached(priority: .utility) { @Sendable [weak self] in
            let round = WorkspaceAggregationEngine.aggregateAllPartitioned(
                workspaces: allWorkspaces,
                allRepositories: repos
            )
            await MainActor.run { [weak self] in
                guard let self,
                    !self.terminating,
                    self.workspaceAggregationGeneration == generation
                else { return }
                self.workspaceAggregations = round.all
            }
            return round
        }
    }

    /// Load pending items from disk.
    /// Load pending items from disk into memory.
    /// Safe to call multiple times — first call populates, subsequent calls
    /// are no-ops unless cache was evicted.
    func loadPendingItems() {
        guard !pendingItemsLoadingAttempted else { return }
        pendingItemsLoadingAttempted = true
        switch pendingItemStore.load() {
        case .success(let archive):
            self.pendingItems = archive.items
            self.pendingItemWidgetSummary = PendingItemWidgetSummary.build(from: archive.items)
        case .failure:
            self.pendingItems = []
            self.pendingItemWidgetSummary = .empty()
        }
    }

    /// Ensure pending items are loaded when first accessed from the UI.
    /// Call this from view entry points (PendingCenterView, widget) rather
    /// than in the scheduler init, so memory is not consumed at startup.
    func ensurePendingItemsLoaded() {
        loadPendingItems()
    }

    /// Refresh pending items after a scan completes, in background.
    ///
    /// `aggregationRound` is the workspace aggregation already computed for this
    /// scan result by `refreshWorkspaceAggregations()`. Supplying it reuses the
    /// confirmed subset instead of aggregating those workspaces again; without it
    /// (a time-based re-evaluation with no fresh scan) the aggregation is
    /// computed here.
    ///
    /// `historyEntriesRound` is the history recording for this same scan result.
    /// Supplying it reuses the archive view that recording just wrote instead of
    /// decoding that file again; without it the archive is read from disk here.
    func refreshPendingItems(
        skipHealthAssessments: Bool = false,
        aggregationRound: Task<WorkspaceAggregationRound, Never>? = nil,
        historyEntriesRound: Task<Result<[String: [RepositoryHistoryEntry]], HistoryStoreError>, Never>? = nil
    ) {
        let repos = lastResult.repositories
        let confirmedWorkspaces = workspaces.filter { $0.autoSuggestConfirmed }
        let historyStore = self.historyStore
        let pendingItemStore = self.pendingItemStore
        pendingItemEvaluationGeneration &+= 1
        let generation = pendingItemEvaluationGeneration

        Task.detached(priority: .utility) { @Sendable [weak self] in
            // Gather health assessments for all repos.
            // Skip this expensive loading when repo state hasn't changed —
            // time-based rules (escalation, auto-recovery) still work from
            // previous items alone and don't need fresh health data.
            var healthAssessments: [String: RepositoryHealthAssessment] = [:]
            var historyLoadErrors: [String] = []
            if !skipHealthAssessments, let historyStore {
                // The recording round for this same snapshot already decoded the
                // archive and returns the view it wrote; reuse it rather than
                // decoding the identical file again. A missing or failed round
                // falls back to reading the archive, as before.
                let recordedEntries: Result<[String: [RepositoryHistoryEntry]], HistoryStoreError>?
                if let historyEntriesRound {
                    switch await historyEntriesRound.value {
                    case .success(let entriesByRepository):
                        recordedEntries = .success(entriesByRepository)
                    case .failure:
                        recordedEntries = nil
                    }
                } else {
                    recordedEntries = nil
                }
                switch recordedEntries ?? historyStore.loadGrouped() {
                case .success(let entriesByRepository):
                    for repo in repos {
                        let assessment = RepositoryHealthEngine.assess(
                            repositoryID: repo.id,
                            repositoryName: repo.name,
                            entries: entriesByRepository[repo.id] ?? []
                        )
                        healthAssessments[repo.id] = assessment
                    }
                case .failure:
                    historyLoadErrors = repos.map(\.id)
                }
            }

            let isCurrent = await MainActor.run { [weak self] in
                guard let self else { return false }
                return !self.terminating && self.pendingItemEvaluationGeneration == generation
            }
            guard isCurrent else { return }

            if !historyLoadErrors.isEmpty {
                await MainActor.run { [weak self] in
                    guard let self, self.pendingItemEvaluationGeneration == generation else { return }
                    self.recordEvent(.validationFailed, "历史记录加载失败，影响 \(historyLoadErrors.count) 个仓库的健康评估")
                }
            }

            // Build aggregations from the same repository/workspace snapshot as
            // this evaluation. Reading the published UI aggregation here could
            // pair a new scan with an older asynchronous aggregation result, so
            // the round's own task is awaited instead: it was started from the
            // same snapshot that is evaluated here.
            let workspaceAggregations: [String: WorkspaceAggregation]
            if let aggregationRound {
                workspaceAggregations = await aggregationRound.value.confirmed
            } else {
                workspaceAggregations = WorkspaceAggregationEngine.aggregateAll(
                    workspaces: confirmedWorkspaces,
                    allRepositories: repos
                )
            }

            let previousArchive: PendingItemArchive?
            switch pendingItemStore.load() {
            case .success(let archive):
                previousArchive = archive
            case .failure:
                previousArchive = nil
            }

            let context = PendingItemEvaluationContext(
                repositories: repos,
                workspaceAggregations: workspaceAggregations,
                workspaces: confirmedWorkspaces,
                healthAssessments: healthAssessments,
                previousItems: previousArchive?.items ?? []
            )
            let result = PendingItemEvaluator.evaluate(
                context: context,
                previousArchive: previousArchive
            )

            let canCommit = await MainActor.run { [weak self] in
                guard let self else { return false }
                return !self.terminating && self.pendingItemEvaluationGeneration == generation
            }
            guard canCommit else { return }

            // `replaceAll` performs a fresh read/merge/write under one file
            // lock, preserving any user action that raced this evaluation.
            guard case .success(let savedArchive) = pendingItemStore.replaceAll(with: result.items) else {
                return
            }
            let summary = PendingItemWidgetSummary.build(from: savedArchive.items)

            await MainActor.run { [weak self] in
                guard let self,
                    !self.terminating,
                    self.pendingItemEvaluationGeneration == generation
                else { return }
                let summaryChanged = self.pendingItemWidgetSummary != summary
                self.pendingItems = savedArchive.items
                self.pendingItemWidgetSummary = summary
                self.pendingItemEvaluationDurationMs = result.durationMs
                if summaryChanged {
                    self.syncSharedSnapshot(from: self.lastResult, reason: "pending-items")
                }
            }
        }
    }

    /// Apply a user action to a pending item.
    func applyUserAction(to itemID: String, action: PendingItemUserAction, snoozeDuration: TimeInterval? = nil) {
        // Supersede any background evaluation based on the pre-action state.
        pendingItemEvaluationGeneration &+= 1

        // For stale-repository cleanup, look up the repository path and
        // add it to the ignored set before marking the item as resolved.
        if action == .cleanupStaleRepository {
            if let item = pendingItems.first(where: { $0.id == itemID }),
                let repoID = item.repositoryID,
                let repoPath = lastResult.repositories.first(where: { $0.id == repoID })?.path
            {
                ignoreRepository(path: repoPath)
            }
        }

        switch pendingItemStore.applyUserAction(itemID: itemID, action: action, snoozeDuration: snoozeDuration) {
        case .success(let archive):
            let previousSummary = pendingItemWidgetSummary
            self.pendingItems = archive.items
            self.pendingItemWidgetSummary = PendingItemWidgetSummary.build(from: archive.items)
            if previousSummary != pendingItemWidgetSummary {
                syncSharedSnapshot(from: lastResult, reason: "pending-user-action")
            }
        case .failure:
            break
        }
    }

    /// Generate auto-suggest candidates for workspace grouping.
    func refreshWorkspaceSuggestions() {
        let repos = lastResult.repositories
        let dismissedHashes: Set<String>
        switch workspaceStore.load() {
        case .success(let archive):
            dismissedHashes = archive.dismissedSuggestionHashes
        case .failure:
            dismissedHashes = []
        }
        let context = WorkspaceAutoSuggestEngine.SuggestionContext(
            repositories: repos,
            existingWorkspaces: workspaces,
            dismissedHashes: dismissedHashes
        )
        workspaceSuggestionGeneration &+= 1
        let generation = workspaceSuggestionGeneration

        Task.detached(priority: .utility) { @Sendable [weak self] in
            let candidates = WorkspaceAutoSuggestEngine.generateCandidates(context: context)
            await MainActor.run { [weak self] in
                guard let self,
                    !self.terminating,
                    self.workspaceSuggestionGeneration == generation
                else { return }
                self.workspaceSuggestionCandidates = candidates
            }
        }
    }

    func createWorkspace(name: String, repositoryIDs: [String], groupingBasis: WorkspaceGroupingBasis) {
        let ws = Workspace(
            name: name,
            sortOrder: workspaces.count,
            repositoryIDs: repositoryIDs,
            groupingBasis: groupingBasis
        )
        _ = workspaceStore.upsertWorkspace(ws)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
    }

    func deleteWorkspace(id: String) {
        _ = workspaceStore.deleteWorkspace(id: id)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
    }

    func renameWorkspace(id: String, name: String) {
        switch workspaceStore.load() {
        case .success(var archive):
            if let idx = archive.workspaces.firstIndex(where: { $0.id == id }) {
                archive.workspaces[idx].name = name
                archive.workspaces[idx].updatedAt = ISO8601DateFormatter().string(from: Date())
                _ = workspaceStore.save(archive)
                loadWorkspacesFromStore()
            }
        case .failure:
            break
        }
    }

    func moveRepositoryToWorkspace(repositoryID: String, fromWorkspaceID: String?, toWorkspaceID: String?) {
        _ = workspaceStore.moveRepository(id: repositoryID, from: fromWorkspaceID, to: toWorkspaceID)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
    }

    func confirmWorkspaceSuggestion(_ candidate: WorkspaceAutoSuggestCandidate) {
        let ws = Workspace(
            name: candidate.name,
            sortOrder: workspaces.count,
            repositoryIDs: candidate.repositoryIDs,
            groupingBasis: candidate.groupingBasis,
            autoSuggestConfirmed: true
        )
        _ = workspaceStore.upsertWorkspace(ws)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
        refreshWorkspaceSuggestions()
    }

    func dismissWorkspaceSuggestion(_ candidate: WorkspaceAutoSuggestCandidate) {
        _ = workspaceStore.addDismissedSuggestion(hash: candidate.id)
        refreshWorkspaceSuggestions()
    }

    func permanentlyIgnoreWorkspaceSuggestion(_ candidate: WorkspaceAutoSuggestCandidate) {
        _ = workspaceStore.addDismissedSuggestion(hash: candidate.id)
        refreshWorkspaceSuggestions()
    }

    func confirmUnconfirmedWorkspace(_ workspace: Workspace) {
        let updated = Workspace(
            id: workspace.id,
            name: workspace.name,
            sortOrder: workspace.sortOrder,
            isPinned: workspace.isPinned,
            repositoryIDs: workspace.repositoryIDs,
            groupingBasis: workspace.groupingBasis,
            autoSuggestConfirmed: true
        )
        _ = workspaceStore.upsertWorkspace(updated)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
        refreshWorkspaceSuggestions()
    }

    private func loadWorkspacesFromStore() {
        switch workspaceStore.load() {
        case .success(let archive):
            self.workspaces = archive.workspaces
        case .failure:
            break
        }
    }

    func mergeWorkspaces(fromID: String, intoID: String) {
        _ = workspaceStore.mergeWorkspaces(fromID: fromID, intoID: intoID)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
    }

    func splitWorkspace(sourceID: String, newName: String, moveRepositoryIDs: [String]) {
        _ = workspaceStore.splitWorkspace(sourceID: sourceID, newName: newName, moveRepositoryIDs: moveRepositoryIDs)
        loadWorkspacesFromStore()
        refreshWorkspaceAggregations()
    }

    func reorderWorkspaces(ids: [String]) {
        _ = workspaceStore.reorderWorkspaces(ids: ids)
        loadWorkspacesFromStore()
    }

    func toggleWorkspacePin(id: String) {
        switch workspaceStore.load() {
        case .success(var archive):
            if let idx = archive.workspaces.firstIndex(where: { $0.id == id }) {
                archive.workspaces[idx].isPinned.toggle()
                archive.workspaces[idx].updatedAt = ISO8601DateFormatter().string(from: Date())
                _ = workspaceStore.save(archive)
                loadWorkspacesFromStore()
            }
        case .failure:
            break
        }
    }

    /// Aggregation for a single workspace with drill-down support.
    func aggregation(for workspaceID: String) -> WorkspaceAggregation? {
        workspaceAggregations[workspaceID]
    }

    // MARK: - Adaptive interval constants

    private static let baseInterval: TimeInterval = 300  // 5 min
    private static let extendedInterval1: TimeInterval = 600  // 10 min
    private static let extendedInterval2: TimeInterval = 1200  // 20 min
    private static let maxInterval: TimeInterval = 1800  // 30 min (AC power)
    private static let batteryMaxInterval: TimeInterval = 3600  // 60 min (battery)
    private static let lowPowerBaseInterval: TimeInterval = 900  // 15 min
    private static let lowPowerMaxInterval: TimeInterval = 7200  // 120 min (low-power mode)
    private static let noChangeThreshold1 = 3  // scans w/o change → 10 min
    private static let noChangeThreshold2 = 8  // scans w/o change → 20 min
    private static let noChangeThreshold3 = 15  // scans w/o change → maxInterval
    private static let refreshCoalescingNanoseconds: UInt64 = 200_000_000
    /// Minimum interval between wake-triggered scan submissions.
    /// Prevents excessive full scans during rapid sleep/wake cycles.
    private static let minimumWakeScanInterval: TimeInterval = 15

    @Published private(set) var config: ScanConfig = .default

    var pinnedRepoIDs: Set<String> {
        get {
            let raw =
                AppGroupStore.defaults?
                .stringArray(forKey: pinnedKey) ?? []
            return Set(raw)
        }
        set {
            AppGroupStore.defaults?
                .set(newValue.sorted(), forKey: pinnedKey)
        }
    }

    private var ignoredRepositoryPaths: Set<String> {
        RepositoryScope.canonicalPathSet(ignoredRepositories.map(\.path))
    }

    init(
        commandMode: Bool = false,
        activityEventStore: ActivityEventStore? = nil,
        historyStore: RepositoryHistoryStore? = nil,
        measurementObserver: RefreshMeasurementSink? = nil,
        scanExecution: @escaping ScanExecution = { request in
            let engine = RefreshEngine()

            // Forward progress reports if a handler is set. The for-await loop
            // runs in its own Task so it does not block execute(). The stream is
            // finished by the engine on every terminal path; explicit cancellation
            // below also covers an early scheduler shutdown.
            var progressTask: Task<Void, Never>?
            if let handler = request.progressHandler {
                progressTask = Task {
                    for await progress in engine.progress {
                        // Stop promptly if the scheduler is shutting down.
                        guard !Task.isCancelled else { break }
                        handler(progress)
                    }
                }
            }

            let result = await engine.execute(
                config: request.config,
                scanRoots: request.roots,
                knownRepositoryPaths: request.knownRepositoryPaths,
                ignoredRepositoryPaths: request.ignoredRepositoryPaths,
                forceRepositoryDiscovery: request.forceRepositoryDiscovery,
                previousSnapshot: request.previousSnapshot,
                source: request.source
            )
            // Ensure no forwarding task outlives this scan execution, including
            // an early cancellation path where the engine may be deallocated later.
            progressTask?.cancel()
            return (
                data: result.data, warnings: result.warnings,
                discoveredRepositoryPaths: result.discoveredRepositoryPaths
            )
        }
    ) {
        self.scanExecution = scanExecution
        self.repositoryRetryExecution = { config, previousSnapshot in
            await GitRepositoryScanner.retryRepository(
                config: config,
                previousSnapshot: previousSnapshot
            )
        }
        self.activityEventStore = commandMode ? nil : activityEventStore
        self.measurementObserver = measurementObserver
        self.historyStore = commandMode ? nil : (historyStore ?? RepositoryHistoryStore.live())
        self.workspaceStore =
            commandMode ? WorkspaceStore(fileURL: URL(fileURLWithPath: "/dev/null")) : WorkspaceStore.live()
        self.pendingItemStore =
            commandMode ? PendingItemStore(fileURL: URL(fileURLWithPath: "/dev/null")) : PendingItemStore.live()
        self.pendingItemNotificationStore =
            commandMode
            ? PendingItemNotificationStore(fileURL: URL(fileURLWithPath: "/dev/null"))
            : PendingItemNotificationStore.live()
        if commandMode {
            appGroupAvailable = AppGroupStore.isAvailable
            gitAvailable = ProcessRunner.isGitAvailable()
            updatePowerState()
            return
        }

        loadWorkspaces()

        loadConfig()
        loadScanDirectories()
        loadIgnoredRepositories()
        loadWorkspaces()
        syncStoreInspection()
        appGroupAvailable = AppGroupStore.isAvailable
        gitAvailable = ProcessRunner.isGitAvailable()
        restorePersistedSnapshot()
        restoreActivityEvents()
        updatePowerState()
        startPowerMonitoring()
        startSleepWakeMonitoring()
        startApplicationLifecycleMonitoring()
        startMemoryPressureMonitoring()
        // Enable the background scan timer so the widget receives periodic
        // data updates. refreshIfNeeded: false defers the first scan to the
        // caller's lifecycle recovery scan, avoiding a redundant scan at startup.
        startBackgroundScanning(refreshIfNeeded: false)
    }

    convenience init(
        commandMode: Bool,
        activityEventStore: ActivityEventStore? = nil,
        repositoryRetryExecution: @escaping RepositoryRetryExecution,
        scanExecution: @escaping ScanExecution
    ) {
        self.init(
            commandMode: commandMode,
            activityEventStore: activityEventStore,
            scanExecution: scanExecution
        )
        self.repositoryRetryExecution = repositoryRetryExecution
    }

    deinit {
        scanTask?.cancel()
        selfCheckTask?.cancel()
        snapshotSyncTask?.cancel()
        repositoryRetryDrainTask?.cancel()
        repositoryRetryDrainWaiters.forEach { $0.resume() }
        refreshDebounceTask?.cancel()
        repositoryRetryTasks.values.forEach { $0.cancel() }
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }
        if let applicationTerminateObserver {
            NotificationCenter.default.removeObserver(applicationTerminateObserver)
        }
        if let applicationDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(applicationDidBecomeActiveObserver)
        }
        if let systemClockDidChangeObserver {
            NotificationCenter.default.removeObserver(systemClockDidChangeObserver)
        }
        if let systemTimeZoneDidChangeObserver {
            NotificationCenter.default.removeObserver(systemTimeZoneDidChangeObserver)
        }
        if let calendarDayChangedObserver {
            NotificationCenter.default.removeObserver(calendarDayChangedObserver)
        }
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        if let workspaceSleepObserver {
            workspaceCenter.removeObserver(workspaceSleepObserver)
        }
        if let workspaceWakeObserver {
            workspaceCenter.removeObserver(workspaceWakeObserver)
        }
        if let workspaceSessionInactiveObserver {
            workspaceCenter.removeObserver(workspaceSessionInactiveObserver)
        }
        if let workspaceSessionActiveObserver {
            workspaceCenter.removeObserver(workspaceSessionActiveObserver)
        }
        if let workspaceVolumeMountedObserver {
            workspaceCenter.removeObserver(workspaceVolumeMountedObserver)
        }
        if let workspaceVolumeUnmountedObserver {
            workspaceCenter.removeObserver(workspaceVolumeUnmountedObserver)
        }
    }

    var isWorkSuspended: Bool { workSuspended }
    var hasScheduledTimer: Bool { backgroundTimer != nil }
    var hasPendingLocationRefresh: Bool {
        refreshDebounceTask != nil && deferredScanRefresh?.source == .configuration
    }
    var pendingRepositoryRetryDrainWaiterCount: Int { repositoryRetryDrainWaiters.count }
    var pendingPathRefreshCount: Int { pendingRepositoryRefreshRequirements.count }
    var isSessionInactive: Bool { sessionInactive }
    var isShuttingDown: Bool { terminating }

    var lastSuccessfulRefreshAt: Date? {
        lastResult.lastSuccessfulRefreshAt.flatMap(DateFormatting.date(from:))
    }

    var snapshotFreshness: SnapshotFreshness? {
        RefreshStatusFormatter.freshness(for: lastSuccessfulRefreshAt)
    }

    var refreshTrustAssessment: SnapshotTrustAssessment {
        if refreshPhase == .failure {
            return RefreshStatusFormatter.refreshAssessment(
                lastUpdatedAt: lastSuccessfulRefreshAt,
                failureMessage: refreshFailureMessage
            )
        }
        // 非失败阶段与 Widget 使用同一份 snapshotAssessment：内容级降级
        // （仓库读取错误 / 未确认路径）优先于按冻结的 lastSuccessfulRefreshAt
        // 判 stale/expired，避免同一份快照 App 显示"数据过期"而 Widget 显示
        // "部分仓库待确认"。phase 在取消/自检中断时会被重置为 .idle，只有
        // 内容感知判定能覆盖这个窗口。
        return RefreshStatusFormatter.snapshotAssessment(snapshot: lastResult)
    }

    var refreshStatusText: String {
        let freshness = DataFreshnessBuilder.build(
            refreshPhase: refreshPhase,
            trustAssessment: refreshTrustAssessment,
            persistenceState: lastResult.persistenceState,
            repositories: lastResult.repositories,
            isRefreshing: isScanning
        )
        return freshness.label
    }

    var refreshDetailText: String? {
        let freshness = DataFreshnessBuilder.build(
            refreshPhase: refreshPhase,
            trustAssessment: refreshTrustAssessment,
            persistenceState: lastResult.persistenceState,
            repositories: lastResult.repositories,
            isRefreshing: isScanning
        )
        switch freshness {
        case .normal(let reason):
            return reason
        case .refreshing(let reason):
            return reason
        case .stale(let reason):
            return reason
        case .degraded(let reason):
            return reason
        case .failed(let reason):
            return reason
        }
    }

    func freshness(at now: Date) -> SnapshotFreshness {
        RefreshStatusFormatter.freshness(
            for: lastSuccessfulRefreshAt,
            now: now
        )
    }

    func handleLifecycleRefresh(
        _ event: ScanLifecycleRefreshEvent,
        now: Date = Date()
    ) {
        guard !terminating else { return }

        switch event {
        case .systemTimeChanged:
            lastFreshnessRecalculationAt = now
            objectWillChange.send()

        case .startup, .lifecycleRecovery:
            let decision = ScanSchedulerPolicy.startupRefreshDecision(
                snapshotIsFresh: !shouldRunImmediateStartupScan,
                currentRootsSignature: ScanSchedulerPolicy.scanRootsSignature(scanRoots().roots),
                lastDiscoveryRootsSignature: lastRepositoryDiscoveryScanRootsSignature
            )
            if !decision.forceRepositoryDiscovery {
                let recoveredCount = requestPathAvailabilityRefreshes(
                    under: nil,
                    isAvailable: true
                )
                if recoveredCount > 0, freshness(at: now) == .fresh {
                    return
                }
            }
            if decision.shouldRefreshImmediately {
                submitScanRequest(
                    forceRepositoryDiscovery: decision.forceRepositoryDiscovery,
                    source: event == .lifecycleRecovery ? .lifecycleRecovery : .startup,
                    coalescingNanoseconds: Self.refreshCoalescingNanoseconds
                )
            }

        case .windowReopened, .applicationBecameActive:
            let recoveredCount = requestPathAvailabilityRefreshes(
                under: nil,
                isAvailable: true
            )
            if recoveredCount > 0, freshness(at: now) == .fresh {
                return
            }
            guard
                ScanSchedulerPolicy.shouldRefreshForLifecycle(
                    lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
                    refreshPhase: refreshPhase,
                    now: now
                )
            else {
                return
            }
            submitScanRequest(
                forceRepositoryDiscovery: false,
                source: event == .windowReopened ? .windowReopen : .foreground,
                coalescingNanoseconds: Self.refreshCoalescingNanoseconds
            )

        case .wake:
            // Throttle wake-triggered scan submissions to prevent repeated
            // full scans during rapid sleep/wake cycles (e.g. lid close/open
            // spam). The snapshot freshness check inside the decision already
            // suppresses scans when data is fresh, but when stale we still
            // want at most one scan per minimumWakeScanInterval.
            if let lastWakeScanSubmittedAt,
                now.timeIntervalSince(lastWakeScanSubmittedAt) < Self.minimumWakeScanInterval
            {
                return
            }

            // Wake-triggered scan should not depend on backgroundScanningEnabled.
            // The background flag controls the periodic timer, not lifecycle
            // events. After sleep the snapshot may be stale regardless of
            // whether background scanning was requested, so we always
            // evaluate the wake refresh decision directly.
            let decision = ScanSchedulerPolicy.wakeRefreshDecision(
                lastScanAt: lastSuccessfulRefreshAt,
                refreshPhase: refreshPhase,
                sleepBeganAt: lastSystemSleepAt,
                refreshStartedAt: diagnostics.lastRefreshStartedAt,
                refreshCompletedAt: diagnostics.lastRefreshCompletedAt,
                now: now
            )
            if decision.shouldRefreshImmediately {
                // When a full scan is needed, skip individual path-level
                // retries — the full scan will handle all repositories.
                // This prevents the scan from being blocked by retries.
                submitScanRequest(
                    forceRepositoryDiscovery: decision.forceRepositoryDiscovery,
                    source: .wake,
                    coalescingNanoseconds: Self.refreshCoalescingNanoseconds
                )
                lastWakeScanSubmittedAt = now
            } else {
                // No full scan needed — only recover individual repos
                // whose paths were previously unavailable.
                let recoveredCount = requestPathAvailabilityRefreshes(
                    under: nil,
                    isAvailable: true
                )
                if recoveredCount > 0, freshness(at: now) == .fresh {
                    return
                }
            }

        case .pathAvailabilityChanged(let rootPath, let isAvailable):
            if isAvailable,
                pathRecoveryRequiresDiscovery(under: rootPath)
            {
                submitScanRequest(
                    forceRepositoryDiscovery: true,
                    source: .pathRecovery,
                    coalescingNanoseconds: Self.refreshCoalescingNanoseconds
                )
                return
            }
            _ = requestPathAvailabilityRefreshes(
                under: rootPath,
                isAvailable: isAvailable
            )
        }
    }

    // MARK: - Scan (async, non-blocking)

    func scanNow(
        forceRepositoryDiscovery: Bool = false,
        source: ScanRefreshSource = .manual
    ) {
        submitScanRequest(
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            source: source
        )
    }

    private func submitScanRequest(
        forceRepositoryDiscovery: Bool,
        source: ScanRefreshSource,
        coalescingNanoseconds: UInt64? = nil
    ) {
        guard !terminating else { return }

        if let coalescingNanoseconds {
            if let deferredScanRefresh {
                self.deferredScanRefresh = deferredScanRefresh.merging(
                    forceRepositoryDiscovery: forceRepositoryDiscovery,
                    source: source
                )
            } else {
                deferredScanRefresh = DeferredScanRefresh(
                    forceRepositoryDiscovery: forceRepositoryDiscovery,
                    source: source
                )
            }

            refreshDebounceTask?.cancel()
            refreshDebounceTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(nanoseconds: coalescingNanoseconds)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, !self.terminating else { return }
                self.flushDeferredScanRequest()
            }
            return
        }

        var mergedRequest = DeferredScanRefresh(
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            source: source
        )
        if let deferredScanRefresh {
            // Use incoming source to preserve retry semantics: merging() may upcast
            // the source via rawValue comparison (e.g. .configuration over .timer),
            // which would change whether the merged request waits for in-flight
            // repository retries.
            mergedRequest = DeferredScanRefresh(
                forceRepositoryDiscovery: deferredScanRefresh.forceRepositoryDiscovery || forceRepositoryDiscovery,
                source: source
            )
        }
        refreshDebounceTask?.cancel()
        refreshDebounceTask = nil
        deferredScanRefresh = nil
        enqueueScanRequest(mergedRequest)
    }

    private func flushDeferredScanRequest() {
        guard let deferredScanRefresh else {
            refreshDebounceTask = nil
            return
        }
        self.deferredScanRefresh = nil
        refreshDebounceTask = nil
        enqueueScanRequest(deferredScanRefresh)
    }

    private func enqueueScanRequest(_ request: DeferredScanRefresh) {
        guard !terminating else { return }

        // Wake and path-recovery scans must not wait for individual
        // repository retries — they need a fresh full scan to supersede
        // stale retry state. All other automatic scans (timer, startup,
        // etc.) wait for in-flight retries to avoid redundant work.
        let shouldCancelRetries =
            !request.source.isAutomatic
            || request.source == .wake
            || request.source == .pathRecovery
        if shouldCancelRetries {
            cancelRepositoryRetries()
        }
        // Lightweight signature from configured paths, no file-system access.
        let lightweightRoots = ScanLocationProvider.expandAll(
            Array(scanLocationConfiguration.enabledBuiltInPaths)
                + scanLocationConfiguration.customDirectories.map(\.path)
        )
        let signature = ScanSchedulerPolicy.scanRootsSignature(lightweightRoots)
        // Wake and path-recovery scans must always force a new scan even when
        // the same-signature check would otherwise deduplicate them — after
        // sleep or device reconnection the filesystem state may have changed
        // and the previous in-flight scan result would be stale.
        let mustForceRequest =
            request.forceRepositoryDiscovery
            || request.source == .wake
            || request.source == .pathRecovery
        let queued: Bool
        if mustForceRequest {
            queued = refreshCoordinator.requestForced(
                signature: signature,
                source: request.source
            )
        } else {
            queued = refreshCoordinator.request(
                signature: signature,
                forceRepositoryDiscovery: false,
                source: request.source
            )
        }
        if queued, isScanning {
            // A newer roots/configuration request supersedes the current scan.
            // The scanner propagates cancellation into its Git processes, so
            // the old run stops before the queued request starts.
            refreshCoordinator.markRunningCancelled()
            scanTask?.cancel()
        }
        startNextCoalescedScanIfNeeded()
    }

    private func startNextCoalescedScanIfNeeded() {
        guard !terminating, !workSuspended else { return }
        // A self-check uses the same scanner and snapshot writer. Keep queued
        // requests scheduled until it has fully unwound instead of consuming
        // one into an unstartable coordinator running state.
        guard !isScanning else { return }
        // A cancelled repository retry may still be terminating its Git
        // process. Do not overlap it with the next full scan.
        guard repositoryRetryTasks.isEmpty, repositoryRetryDrainTask == nil else { return }
        if sessionInactive, refreshCoordinator.nextRequest?.isAutomatic == true {
            return
        }
        guard let request = refreshCoordinator.beginNext() else { return }
        performScanNow(request: request)
    }

    private func performScanNow(request: ScanRefreshCoordinator.Request) {
        guard !isScanning else { return }
        let roundStartedAt = ProcessInfo.processInfo.systemUptime
        pendingRepositoryRefreshRequirements.removeAll()

        isScanning = true
        diagnostics.lastRefreshStartedAt = Date()
        diagnostics.lastRefreshCompletedAt = nil
        refreshPhase = .refreshing
        refreshFailureMessage = nil
        sharedSnapshotSyncFailureMessage = nil
        warnings = []
        diagnostics.validationIssues = []
        diagnostics.sharedDataWriteError = nil
        diagnostics.sharedDataReadError = nil
        diagnostics.widgetSnapshotReadError = nil
        diagnostics.snapshotDecodable = false
        lastScanMetrics = nil

        // A full scan supersedes any queued retry/UI snapshot write.
        invalidatePendingSnapshotSync()

        // Write an isRefreshing snapshot so Widget can distinguish a running scan from stale/degraded data.
        let refreshingSnapshot =
            lastResult
            .withWrittenAt(DateFormatting.nowISO())
            .withIsRefreshing(true)
        switch AppGroupStore.write(
            refreshingSnapshot,
            observedStorageRevision: lastResult.storageRevision
        ) {
        case .success(let written):
            // Update lastResult's storageRevision to match the on-disk value
            // so subsequent syncSharedSnapshot calls use the correct observed
            // revision. Without this, every post-scan write would be rejected
            // by the cross-process guard (observed != actual).
            lastResult = lastResult.withStorageRevision(written.storageRevision)
            lastCommittedStorageRevision = max(
                lastCommittedStorageRevision,
                written.storageRevision
            )
            diagnostics.sharedDataWriteError = nil
            diagnostics.lastSharedWriteAt = Date()
            diagnostics.lastSnapshotStoreTrigger = "refresh-start"
            // Throttle scan-start widget reload: avoid redundant WidgetCenter
            // calls when scans are triggered in rapid succession. 5-second
            // interval is sufficient for showing the loading indicator.
            let now = Date()
            if lastWidgetReloadedAt == nil
                || now.timeIntervalSince(lastWidgetReloadedAt!) > 5
            {
                lastWidgetReloadedAt = now
                AppGroupStore.reloadWidgets()
            }
        case .failure(let error):
            // 刷新起点写入失败必须如实汇报，不能被静默吞掉：Widget 仍停留在
            // 上一次快照，而诊断需要显示真实原因。本轮扫描继续执行。
            diagnostics.sharedDataWriteError = error.localizedDescription
            diagnostics.lastSnapshotStoreState = .failed
            diagnostics.lastSnapshotStoreDetail =
                "刷新开始时写入共享快照失败：\(error.localizedDescription)"
            diagnostics.lastSnapshotStoreTrigger = "refresh-start"
            recordEvent(
                .sharedDataWriteFailed,
                "Refresh-start shared snapshot write failed: \(error.localizedDescription)"
            )
        }

        // The synchronous main-actor prelude a refresh start costs, including
        // the shared-snapshot commit that publishes the refreshing banner.
        // State capture and task creation follow on the main actor as well, so
        // this span covers only the part before them.
        measurementObserver?.record(
            name: "scheduler_scan_start_main",
            duration: ProcessInfo.processInfo.systemUptime - roundStartedAt,
            calls: 1
        )

        // Capture all values needed by the background task while on the
        // main actor so the detached task never touches isolated state.
        let capturedConfig = config
        let capturedLocationConfig = scanLocationConfiguration
        let capturedIgnoredPaths = ignoredRepositoryPaths
        let knownRepositoryPaths = lastDiscoveredRepositoryPaths
        let previousSnapshot = lastResult
        // 载荷来源的重基代必须与来源快照在同一刻捕获：扫描穿过 await 期间，本实例
        // 可能已因另一次写入的冲突把基线换成磁盘现状，那种结果不能再发布。
        let capturedSourceRebaseEpoch = snapshotRebaseEpoch
        let capturedRootsSignature = lastRepositoryDiscoveryScanRootsSignature
        let capturedDiscoveryAt = lastRepositoryDiscoveryAt
        let execution = scanExecution
        let metricsCollector = ScanMetricsCollector()
        scanGeneration &+= 1
        let generation = scanGeneration
        let scanTimeoutSeconds = max(30, capturedConfig.scanTimeout)
        recordEvent(.scanStarted, "Scan started")

        // Schedule a watchdog that force-resets scanning state if the scan
        // task hangs or crashes.  The grace period (scanTimeout + 30 s) gives
        // Git processes their full timeout plus a cushion for merge/persist.
        let watchdogTimeout = scanTimeoutSeconds + 30.0
        let watchdogTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(watchdogTimeout * 1_000_000_000))
            } catch { return }  // Cancelled — scan finished normally.
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == generation, self.isScanning else { return }
                self.recordEvent(.scanFailed, "Scan watchdog fired after \(watchdogTimeout)s — forcing scan completion")
                // Invalidate the detached scan before starting any queued
                // successor. Without a generation change, the stale task can
                // still return later and overwrite the watchdog's recovered
                // state or complete the coordinator a second time.
                self.scanGeneration &+= 1
                self.refreshCoordinator.markRunningCancelled()
                self.scanTask?.cancel()
                self.isScanning = false
                self.currentProgress = nil
                self.refreshPhase = .failure
                self.refreshFailureMessage = "扫描超时，看门狗已强制结束"
                self.scanTask = nil
                let safeSnapshot = self.lastResult
                    .withWrittenAt(DateFormatting.nowISO())
                    .withIsRefreshing(false)
                self.invalidatePendingSnapshotSync()
                switch AppGroupStore.write(
                    safeSnapshot,
                    observedStorageRevision: self.lastResult.storageRevision
                ) {
                case .success(let written):
                    self.lastResult = self.applyPins(written)
                    self.lastCommittedStorageRevision = max(
                        self.lastCommittedStorageRevision,
                        written.storageRevision
                    )
                    // 兜底写入成功时，上一次失败留下的错误必须清掉：否则诊断
                    // 会一直停在 .failed 上，与磁盘现状矛盾。
                    self.diagnostics.sharedDataWriteError = nil
                    self.diagnostics.lastSnapshotStoreState = .verified
                    self.diagnostics.lastSnapshotStoreDetail =
                        "看门狗已清除残留的刷新标记并回写兜底快照：\(written.repositories.count) 个仓库。"
                    self.diagnostics.lastSnapshotStoreTrigger = "watchdog-timeout"
                    let writtenAt =
                        written.writtenAt
                        .flatMap(DateFormatting.date(from:)) ?? Date()
                    self.diagnostics.lastSharedWriteAt = writtenAt
                    self.diagnostics.lastGeneratedAt = written.generatedAt
                    self.diagnostics.lastWrittenAt = written.writtenAt
                    AppGroupStore.reloadWidgets()
                case .failure(let err):
                    // 兜底写入失败不能只记事件：必须让诊断与真相同步。
                    self.diagnostics.sharedDataWriteError = err.localizedDescription
                    self.diagnostics.lastSnapshotStoreState = .failed
                    self.diagnostics.lastSnapshotStoreDetail =
                        "看门狗回写兜底快照失败：\(err.localizedDescription)"
                    self.diagnostics.lastSnapshotStoreTrigger = "watchdog-timeout"
                    self.recordEvent(.scanFailed, "Watchdog could not write fallback snapshot: \(err)")
                }
                self.completeCurrentScanAndDrain()
            }
        }

        scanTask = Task.detached(priority: request.taskPriority) {
            defer { watchdogTask.cancel() }
            // ---- Everything below runs OFF the main actor ----
            let taskStartedAt = ProcessInfo.processInfo.systemUptime

            // 1. Git availability check (synchronous file check, off-main).
            let gitAvailable = ProcessRunner.isGitAvailable()
            guard gitAvailable else {
                await MainActor.run { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.failRefresh("Git is not available", persistRepositoryTrustFailure: true)
                    self.completeCurrentScanAndDrain()
                }
                return
            }

            // 2. Resolve scan roots (synchronous FileManager checks, off-main).
            //    Bookmark resolutions are overlapped with bounded concurrency.
            let resolvedRoots = await Self.resolveScanRootsOffMain(
                locationConfig: capturedLocationConfig
            )
            let executionConfig: ScanConfig = {
                var c = capturedConfig
                c.enabledBuiltInPaths = capturedLocationConfig.enabledBuiltInPaths
                c.customPaths = capturedLocationConfig.customDirectories.map(\.path)
                return c
            }()
            let rootsSignature = ScanSchedulerPolicy.scanRootsSignature(resolvedRoots.roots)
            let forceDiscovery = request.forceRepositoryDiscovery
            let shouldRediscover = ScanSchedulerPolicy.shouldRediscoverRepositories(
                forceRepositoryDiscovery: forceDiscovery,
                knownRepositoryPaths: knownRepositoryPaths,
                lastRepositoryDiscoveryAt: capturedDiscoveryAt,
                currentScanRootsSignature: rootsSignature,
                lastScanRootsSignature: capturedRootsSignature
            )

            // 3. Run the actual scan (all I/O happens through the scanner inside).
            let progressHandler: (@Sendable (RefreshProgress) -> Void)? = { [weak scheduler = self] progress in
                Task { @MainActor in
                    scheduler?.currentProgress = progress
                }
            }
            let requestObj = ScanExecutionRequest(
                config: executionConfig,
                roots: resolvedRoots.roots,
                rootsSignature: rootsSignature,
                knownRepositoryPaths: knownRepositoryPaths,
                ignoredRepositoryPaths: capturedIgnoredPaths,
                forceRepositoryDiscovery: shouldRediscover,
                previousSnapshot: previousSnapshot,
                source: request.source,
                metrics: metricsCollector,
                progressHandler: progressHandler
            )
            let engineCallStartedAt = ProcessInfo.processInfo.systemUptime
            self.measurementObserver?.record(
                name: "scheduler_scan_task_startup",
                duration: engineCallStartedAt - taskStartedAt,
                calls: 1
            )
            let result = await execution(requestObj)
            let wasCancelled = Task.isCancelled

            // ---- Back on the main actor for result plumbing ----
            await MainActor.run { [weak self] in
                guard let self else { return }
                // If a newer scan generation already advanced, our result is
                // stale — the newer scan owns `isScanning`.
                guard self.scanGeneration == generation else { return }
                let postScanStartedAt = ProcessInfo.processInfo.systemUptime
                // Recorded only for a result this round owns, and before
                // `completeCurrentScanAndDrain()` can synchronously start the
                // queued successor — otherwise the next round's start-up would
                // be charged to this round's tail.
                func recordResultHandling() {
                    self.measurementObserver?.record(
                        name: "scheduler_post_scan_main",
                        duration: ProcessInfo.processInfo.systemUptime - postScanStartedAt,
                        calls: 1
                    )
                    self.measurementObserver?.record(
                        name: "scheduler_round_total",
                        duration: ProcessInfo.processInfo.systemUptime - roundStartedAt,
                        calls: 1
                    )
                }
                self.scanTask = nil
                self.lastScanMetrics = metricsCollector.snapshot()
                self.gitAvailable = true
                self.diagnostics.scanRoots = resolvedRoots.roots
                self.diagnostics.scanRootWarnings = resolvedRoots.warning.map { [$0] } ?? []

                if wasCancelled {
                    self.isScanning = false
                    self.currentProgress = nil
                    self.refreshPhase = .idle
                    self.refreshFailureMessage = nil
                    self.recordEvent(.scanFailed, "Scan cancelled by a newer refresh request")
                    // Write back the previous snapshot without isRefreshing so the
                    // Widget does not remain stuck in "refreshing" state after a
                    // cancelled scan. If a newer scan already started and advanced
                    // the on-disk revision this write will be rejected by the
                    // cross-process guard — that is safe because the new scan will
                    // produce its own final snapshot.
                    self.syncSharedSnapshot(from: self.lastResult, reason: "cancel")
                    recordResultHandling()
                    self.completeCurrentScanAndDrain()
                    return
                }

                if let failureMessage = self.scanFailureMessage(
                    for: result.data,
                    scanRoots: resolvedRoots,
                    warnings: result.warnings
                ) {
                    let previous = self.lastResult
                    let combinedWarnings = self.summarizeWarnings(
                        result.warnings,
                        accessWarning: resolvedRoots.warning
                    )

                    self.isScanning = false
                    self.currentProgress = nil
                    self.refreshPhase = .failure
                    self.refreshFailureMessage = failureMessage
                    self.scanRootAccessWarning = resolvedRoots.warning
                    self.warnings = [failureMessage] + combinedWarnings.filter { $0 != failureMessage }
                    self.diagnostics.validationIssues = self.warnings
                    self.recordEvent(.scanFailed, failureMessage)
                    self.lastDiscoveredRepositoryPaths = result.discoveredRepositoryPaths
                    if shouldRediscover,
                        GitRepositoryScanner.discoveryWasIncomplete(result.warnings)
                    {
                        self.lastRepositoryDiscoveryAt =
                            ScanSchedulerPolicy
                                .shouldPreserveDiscoveryScopeAfterIncompleteRefresh(
                                    knownRepositoryPaths: knownRepositoryPaths,
                                    currentScanRootsSignature: rootsSignature,
                                    lastScanRootsSignature: self.lastRepositoryDiscoveryScanRootsSignature
                                ) ? Date() : nil
                    }

                    // 失败汇报保持不变，但本轮快照若早于一次冲突重基，就不再写出去。
                    if self.discardSupersededRound(
                        capturedSourceEpoch: capturedSourceRebaseEpoch,
                        phase: .failure
                    ) {
                        recordResultHandling()
                        self.completeCurrentScanAndDrain()
                        return
                    }
                    self.persistRepositoryTrustFailure(
                        failureMessage,
                        fallbackSnapshot: result.data
                    )
                    self.cleanupRemovedRepositoryPins(
                        previous: previous,
                        current: self.lastResult
                    )
                    recordResultHandling()
                    self.completeCurrentScanAndDrain()
                    return
                }

                // 来源快照已被一次冲突重基取代时，本轮结果一律不发布：保留重基后
                // 的 `lastResult` 作为下一次刷新的推导基线。
                if self.discardSupersededRound(
                    capturedSourceEpoch: capturedSourceRebaseEpoch,
                    phase: .idle
                ) {
                    recordResultHandling()
                    self.completeCurrentScanAndDrain()
                    return
                }

                let previous = self.lastResult
                let discoveryWasIncomplete = GitRepositoryScanner.discoveryWasIncomplete(result.warnings)
                let applyPinsStartedAt = ProcessInfo.processInfo.systemUptime
                // One canonical-path reuse map for this scan's whole derivation
                // sequence: the scan result, the expected pre-write snapshot,
                // the post-write read-back, the widget projection and the
                // shared-snapshot sync all derive from the same repositories
                // inside one scan generation. The passes themselves are
                // unchanged; only the filesystem resolution of a path they
                // share is reused.
                let derivationScope = RepositoryIdentity.CanonicalizationScope()
                let pinned = self.applyPins(result.data, using: derivationScope).withDiscoveryWasIncomplete(
                    discoveryWasIncomplete ? true : nil
                )
                self.measurementObserver?.record(
                    name: "scheduler_apply_pins", duration: ProcessInfo.processInfo.systemUptime - applyPinsStartedAt,
                    calls: 1)
                let completedAt = DateFormatting.date(from: pinned.generatedAt)
                let isDegraded =
                    pinned.scanSummary.errorRepositories > 0
                    || discoveryWasIncomplete
                let trustedResult = pinned.withLastSuccessfulRefreshAt(
                    !isDegraded && completedAt != nil
                        ? pinned.generatedAt
                        : previous.lastSuccessfulRefreshAt
                )
                let combinedWarnings = self.summarizeWarnings(
                    result.warnings,
                    accessWarning: resolvedRoots.warning
                )
                self.warnings = combinedWarnings
                let hadChanges = self.hadChanges(before: previous, after: trustedResult)
                let recorded =
                    hadChanges
                    ? self.recordActivityEvents(
                        previous: previous,
                        current: trustedResult,
                        observedAt: trustedResult.generatedAt
                    )
                    : trustedResult
                self.cleanupRemovedRepositoryPins(previous: previous, current: recorded)

                if hadChanges {
                    self.lastResult = recorded
                }
                // Record repository state history in background (skip when nothing changed).
                // The round's own task is handed to the pending-item evaluation below so
                // that evaluation reuses the archive view this round wrote instead of
                // decoding the same history file a second time.
                var historyEntriesRound: Task<Result<[String: [RepositoryHistoryEntry]], HistoryStoreError>, Never>?
                if hadChanges {
                    historyEntriesRound = self.recordHistoryFromSnapshot(recorded)
                }
                self.lastScanAt = completedAt
                self.diagnostics.lastScanAt = self.lastScanAt
                self.isScanning = false
                self.currentProgress = nil
                self.refreshPhase = isDegraded ? .degraded : .success
                self.refreshFailureMessage = nil
                self.scanRootAccessWarning = resolvedRoots.warning
                self.diagnostics.validationIssues = self.warnings
                self.lastDiscoveredRepositoryPaths = result.discoveredRepositoryPaths
                if shouldRediscover {
                    if GitRepositoryScanner.discoveryWasIncomplete(result.warnings) {
                        self.lastRepositoryDiscoveryAt =
                            ScanSchedulerPolicy
                                .shouldPreserveDiscoveryScopeAfterIncompleteRefresh(
                                    knownRepositoryPaths: knownRepositoryPaths,
                                    currentScanRootsSignature: rootsSignature,
                                    lastScanRootsSignature: self.lastRepositoryDiscoveryScanRootsSignature
                                ) ? Date() : nil
                    } else {
                        self.lastRepositoryDiscoveryAt = Date()
                        self.lastRepositoryDiscoveryScanRootsSignature = rootsSignature
                    }
                }
                if hadChanges {
                    // Refresh workspace aggregations in background, then hand the
                    // same round's confirmed subset to the pending-item evaluation
                    // so no workspace is aggregated twice per refresh.
                    let aggregationRound = self.refreshWorkspaceAggregations()
                    self.refreshWorkspaceSuggestions()
                    // Refresh pending items (uses health assessments and workspace aggregations)
                    self.refreshPendingItems(
                        aggregationRound: aggregationRound,
                        historyEntriesRound: historyEntriesRound
                    )
                } else {
                    // Still refresh pending items for time-based rule evaluation (escalation, auto-recovery)
                    // but skip the expensive per-repo history loading since no state changed.
                    self.refreshPendingItems(skipHealthAssessments: true)
                }

                if self.warnings.isEmpty {
                    self.recordEvent(
                        .scanSucceeded,
                        "Scan success: \(recorded.scanSummary.totalRepositories) repos, \(recorded.scanSummary.changedRepositories) changed, \(recorded.scanSummary.totalChangedFiles) files"
                    )
                } else {
                    self.recordEvent(
                        .scanSucceeded,
                        "Scan success with \(self.warnings.count) warning(s): \(recorded.scanSummary.totalRepositories) repos"
                    )
                }

                if hadChanges {
                    self.consecutiveNoChanges = 0
                } else {
                    self.consecutiveNoChanges += 1
                }
                self.updateScanInterval()

                // The background timer is deliberately NOT stopped after
                // prolonged inactivity: the Widget depends on periodic
                // snapshot writes to stay inside its freshness window, and
                // stopping the timer permanently let the shared snapshot age
                // to "已过期" with no recovery path except user interaction.
                // updateScanInterval() bounds the cadence to the stale
                // threshold in every power state.
                if hadChanges {
                    self.syncSharedSnapshot(
                        from: recorded,
                        previousSnapshot: previous,
                        reason: "scan",
                        canonicalizationScope: derivationScope
                    )
                } else {
                    // Even when no data changed we must still write back the snapshot
                    // to clear the isRefreshing flag that was set at scan start;
                    // otherwise the Widget sees isRefreshing == true forever.
                    self.syncSharedSnapshot(
                        from: recorded,
                        previousSnapshot: previous,
                        reason: "scan-nochanges",
                        canonicalizationScope: derivationScope
                    )
                    // 本轮刷新确实在此结束，但共享快照只是“已排队写入”：
                    // .verified/.failed 只能由真正的写入结果（handleSyncSnapshot*
                    // 与 syncSharedSnapshot 设置的 trigger）给出。
                    self.diagnostics.lastRefreshCompletedAt = Date()
                }
                recordResultHandling()
                self.completeCurrentScanAndDrain()
            }
        }
    }

    func rescan() {
        // Reset adaptive state so user gets a fresh full scan
        consecutiveNoChanges = 0
        updateScanInterval()
        scanNow(forceRepositoryDiscovery: true, source: .manual)
    }

    func isRetryingRepository(_ repositoryID: String) -> Bool {
        retryingRepositoryIDs.contains(repositoryID)
    }

    func retryRepository(_ repositoryID: String) {
        _ = startRepositoryRefresh(
            repositoryID,
            requiresRetryState: true
        )
    }

    @discardableResult
    private func startRepositoryRefresh(
        _ repositoryID: String,
        requiresRetryState: Bool
    ) -> Bool {
        let retryConfig = scanConfigForExecution()
        let maximumRetryCount = min(12, max(1, retryConfig.maxConcurrentGitOps))
        guard !terminating,
            !isScanning,
            repositoryRetryDrainTask == nil,
            !refreshCoordinator.hasWork,
            repositoryRetryTasks.count < maximumRetryCount,
            !retryingRepositoryIDs.contains(repositoryID),
            let previousRepository = lastResult.repositories.first(where: { $0.id == repositoryID }),
            !requiresRetryState || previousRepository.needsReadRetry
        else {
            return false
        }

        let execution = repositoryRetryExecution
        let generation = repositoryRetryGeneration
        // 重试载荷同样跨过 await：来源的重基代必须在此刻捕获。
        let capturedSourceRebaseEpoch = snapshotRebaseEpoch
        retryingRepositoryIDs.insert(repositoryID)

        // Automatic retries use utility priority to avoid competing with
        // user-facing work. User-initiated retries (via retryRepository) still
        // use .userInitiated to feel responsive.
        let retryPriority: TaskPriority = requiresRetryState ? .userInitiated : .utility
        let task = Task.detached(priority: retryPriority) { [weak self] in
            let retriedRepository = await execution(retryConfig, previousRepository)
            let wasCancelled = Task.isCancelled

            await MainActor.run { [weak self] in
                guard let self,
                    self.repositoryRetryGeneration == generation
                else {
                    return
                }

                self.repositoryRetryTasks[repositoryID] = nil
                self.retryingRepositoryIDs.remove(repositoryID)
                defer {
                    self.drainPendingRepositoryRefreshes()
                    if self.repositoryRetryTasks.isEmpty, !self.terminating {
                        self.startNextCoalescedScanIfNeeded()
                    }
                }

                guard !wasCancelled,
                    var retriedRepository,
                    let currentRepository = self.lastResult.repositories.first(where: {
                        $0.id == repositoryID && $0.path == previousRepository.path
                    })
                else {
                    return
                }

                // 来源快照已被冲突重基取代时，本轮重试结果不发布；`defer` 照常收尾。
                guard
                    !self.discardSupersededRound(
                        capturedSourceEpoch: capturedSourceRebaseEpoch,
                        phase: .idle
                    )
                else { return }

                retriedRepository.isPinned = currentRepository.isPinned
                let previousSnapshot = self.lastResult
                let repositories = RepositorySorter.sort(
                    previousSnapshot.repositories.map {
                        $0.id == repositoryID ? retriedRepository : $0
                    }
                )
                var unavailableSinceByPath = previousSnapshot.repositoryUnavailableSinceByPath ?? [:]
                if retriedRepository.resolvedDataSource == .current,
                    retriedRepository.status != .error
                {
                    unavailableSinceByPath[retriedRepository.path] = nil
                } else if unavailableSinceByPath[retriedRepository.path] == nil {
                    unavailableSinceByPath[retriedRepository.path] =
                        retriedRepository.unavailableSince
                        ?? retriedRepository.lastScannedAt
                }

                let updated = AppGroupData(
                    schemaVersion: previousSnapshot.schemaVersion,
                    generatedAt: previousSnapshot.generatedAt,
                    writtenAt: previousSnapshot.writtenAt,
                    lastSuccessfulRefreshAt: previousSnapshot.lastSuccessfulRefreshAt,
                    historySchemaVersion: previousSnapshot.historySchemaVersion,
                    historyRecordingEnabled: previousSnapshot.historyRecordingEnabled,
                    scanSummary: ScanSummary.build(
                        from: repositories,
                        totalRepositories: max(
                            previousSnapshot.scanSummary.totalRepositories,
                            repositories.count
                        )
                    ),
                    repositories: repositories,
                    recentActivityEvents: previousSnapshot.recentActivityEvents,
                    repositoryUnavailableSinceByPath: unavailableSinceByPath.isEmpty
                        ? nil
                        : unavailableSinceByPath,
                    storageRevision: previousSnapshot.storageRevision,
                    persistenceState: repositories.contains {
                        $0.resolvedDataSource == .current && $0.status != .error
                    } ? .committed : previousSnapshot.persistenceState,
                    pendingItemWidgetSummary: previousSnapshot.pendingItemWidgetSummary,
                    isRefreshing: previousSnapshot.isRefreshing,
                    discoveryWasIncomplete: previousSnapshot.discoveryWasIncomplete,
                    appVersion: previousSnapshot.appVersion,
                    storageFormatVersion: previousSnapshot.storageFormatVersion
                )
                let recorded = self.recordActivityEvents(
                    previous: previousSnapshot,
                    current: updated,
                    observedAt: retriedRepository.lastScannedAt
                )
                let completeWatermark =
                    recorded.scanSummary.errorRepositories == 0
                    ? recorded.completeRepositorySuccessWatermark
                    : nil
                let finalSnapshot =
                    completeWatermark == nil
                    ? recorded
                    : recorded.withLastSuccessfulRefreshAt(completeWatermark)
                self.lastResult = finalSnapshot

                let hasCurrentData = finalSnapshot.repositories.contains {
                    $0.resolvedDataSource == .current && $0.status != .error
                }
                if hasCurrentData {
                    if finalSnapshot.scanSummary.errorRepositories > 0 {
                        self.refreshPhase = .degraded
                    } else {
                        self.refreshPhase = completeWatermark == nil ? .idle : .success
                    }
                    self.refreshFailureMessage = nil
                } else {
                    self.refreshPhase = .failure
                    if self.refreshFailureMessage == nil {
                        self.refreshFailureMessage = "本轮未能读取任何仓库的当前 Git 状态"
                    }
                }

                self.syncSharedSnapshot(
                    from: finalSnapshot,
                    previousSnapshot: previousSnapshot,
                    reason: "repository-retry"
                )
            }
        }
        repositoryRetryTasks[repositoryID] = task
        return true
    }

    private func requestPathAvailabilityRefreshes(
        under rootPath: String?,
        isAvailable: Bool
    ) -> Int {
        var candidates = ScanSchedulerPolicy.repositoriesNeedingPathRefresh(
            lastResult.repositories,
            under: rootPath,
            isAvailable: isAvailable,
            pathIsReachable: { [weak self] path in
                self?.isAccessibleScanRoot(path) == true
            }
        )

        // A mount can race the read that was started by the matching unmount.
        // Until that read finishes, the in-memory snapshot still looks current,
        // so retain a follow-up intent for affected in-flight repositories.
        if isAvailable {
            let canonicalRoot = rootPath.map(RepositoryIdentity.canonicalPath)
            var candidateIDs = Set(candidates.map(\.id))
            let inFlightCandidates = lastResult.repositories.filter { repository in
                guard retryingRepositoryIDs.contains(repository.id),
                    isAccessibleScanRoot(repository.path)
                else {
                    return false
                }
                guard let canonicalRoot else { return true }
                return RepositoryIdentity.isSameOrDescendantPath(
                    repository.path,
                    of: canonicalRoot
                )
            }
            for repository in inFlightCandidates where candidateIDs.insert(repository.id).inserted {
                candidates.append(repository)
            }
        }

        for repository in candidates {
            let existingRequirement = pendingRepositoryRefreshRequirements[repository.id]
            pendingRepositoryRefreshRequirements[repository.id] =
                existingRequirement.map {
                    $0 && isAvailable
                } ?? isAvailable
        }
        drainPendingRepositoryRefreshes()
        return candidates.count
    }

    private func drainPendingRepositoryRefreshes() {
        guard !terminating,
            !workSuspended,
            !sessionInactive,
            !isScanning,
            !refreshCoordinator.hasWork,
            repositoryRetryDrainTask == nil
        else {
            return
        }

        let maximumRetryCount = min(12, max(1, scanConfigForExecution().maxConcurrentGitOps))
        guard repositoryRetryTasks.count < maximumRetryCount else { return }

        // This MainActor turn does not suspend; starts cannot enqueue new intents
        // or finish retries until the drain returns. Sort once, then walk once.
        for repositoryID in pendingRepositoryRefreshRequirements.keys.sorted() {
            guard repositoryRetryTasks.count < maximumRetryCount else { break }
            guard !retryingRepositoryIDs.contains(repositoryID),
                let requiresRetryState = pendingRepositoryRefreshRequirements.removeValue(
                    forKey: repositoryID
                )
            else {
                continue
            }
            _ = startRepositoryRefresh(
                repositoryID,
                requiresRetryState: requiresRetryState
            )
        }
    }

    private func pathRecoveryRequiresDiscovery(under rootPath: String?) -> Bool {
        guard let rootPath else { return false }
        let canonicalRoot = RepositoryIdentity.canonicalPath(rootPath)
        let configuredRootAffected = scanRoots().roots.contains { configuredRoot in
            RepositoryIdentity.isSameOrDescendantPath(configuredRoot, of: canonicalRoot)
                || RepositoryIdentity.isSameOrDescendantPath(canonicalRoot, of: configuredRoot)
        }
        guard configuredRootAffected else { return false }

        let affectedKnownPaths = lastDiscoveredRepositoryPaths.filter {
            RepositoryIdentity.isSameOrDescendantPath($0, of: canonicalRoot)
        }
        let visiblePaths = Set(
            lastResult.repositories.map {
                RepositoryIdentity.canonicalPath($0.path)
            })
        if affectedKnownPaths.contains(where: { !visiblePaths.contains($0) }) {
            return true
        }

        return affectedKnownPaths.isEmpty
    }

    private func cancelRepositoryRetries() {
        let tasks = Array(repositoryRetryTasks.values)
        guard !tasks.isEmpty else { return }
        repositoryRetryGeneration &+= 1
        tasks.forEach { $0.cancel() }
        repositoryRetryTasks.removeAll()
        retryingRepositoryIDs.removeAll()

        // Cancel any ongoing drain task before creating a new one.
        // This prevents stale drain tasks from holding references
        // to cancelled retry tasks after the generation has advanced.
        repositoryRetryDrainTask?.cancel()

        repositoryRetryDrainGeneration &+= 1
        let generation = repositoryRetryDrainGeneration
        let drainTask = Task.detached(priority: .utility) { [weak self] in
            for task in tasks {
                // If the drain task itself was cancelled, stop waiting.
                guard !Task.isCancelled else { break }
                await task.value
            }
            await MainActor.run { [weak self] in
                self?.finishRepositoryRetryDrain(generation: generation)
            }
        }
        repositoryRetryDrainTask = drainTask
    }

    private func finishRepositoryRetryDrain(generation: Int) {
        guard repositoryRetryDrainGeneration == generation else { return }
        repositoryRetryDrainTask = nil
        resumeRepositoryRetryDrainWaiters()
        // After drain completes, resume pending work regardless of
        // termination — the termination path clears state separately.
        if !terminating {
            startNextCoalescedScanIfNeeded()
            drainPendingRepositoryRefreshes()
        }
    }

    /// Wait for the repository retry drain to complete.
    private func waitForRepositoryRetryDrain() async {
        guard repositoryRetryDrainTask != nil else { return }
        await withCheckedContinuation { continuation in
            if repositoryRetryDrainTask == nil {
                continuation.resume()
            } else {
                repositoryRetryDrainWaiters.append(continuation)
            }
        }
    }

    private func resumeRepositoryRetryDrainWaiters() {
        let waiters = repositoryRetryDrainWaiters
        repositoryRetryDrainWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func runSelfCheck() async -> ScanSelfCheckReport {
        guard !terminating, !workSuspended else { return makeSelfCheckReport() }
        if let selfCheckTask {
            return await selfCheckTask.value
        }
        if let scanTask {
            await scanTask.value
            return await runSelfCheck()
        }

        selfCheckGeneration &+= 1
        let generation = selfCheckGeneration
        let task = Task { @MainActor [self] in
            await performSelfCheck()
        }
        selfCheckTask = task

        return await withTaskCancellationHandler {
            let report = await task.value
            if selfCheckGeneration == generation {
                selfCheckTask = nil
                if !terminating {
                    startNextCoalescedScanIfNeeded()
                    drainPendingRepositoryRefreshes()
                }
            }
            return report
        } onCancel: {
            task.cancel()
        }
    }

    private func performSelfCheck() async -> ScanSelfCheckReport {
        guard !terminating else { return makeSelfCheckReport() }
        isScanning = true
        pendingRepositoryRefreshRequirements.removeAll()
        cancelRepositoryRetries()
        await waitForRepositoryRetryDrain()
        if Task.isCancelled || terminating {
            isScanning = false
            return makeSelfCheckReport()
        }
        gitAvailable = ProcessRunner.isGitAvailable()
        guard gitAvailable else {
            failRefresh("Git 不可用", persistRepositoryTrustFailure: true)
            return makeSelfCheckReport()
        }

        syncStoreInspection()
        appGroupAvailable = AppGroupStore.isAvailable
        diagnostics.validationIssues = []
        diagnostics.sharedDataWriteError = nil
        diagnostics.sharedDataReadError = nil
        diagnostics.widgetSnapshotReadError = nil
        diagnostics.snapshotDecodable = false
        diagnostics.lastRefreshStartedAt = Date()
        diagnostics.lastRefreshCompletedAt = nil
        isScanning = true
        refreshPhase = .refreshing
        refreshFailureMessage = nil
        sharedSnapshotSyncFailureMessage = nil
        warnings = []
        lastScanMetrics = nil

        let currentConfig = scanConfigForExecution()
        let currentScanRoots = scanRoots()
        let metricsCollector = ScanMetricsCollector()
        let execution = scanExecution
        // 与 performScanNow 一致：重基代与来源快照一起捕获。
        let capturedSourceRebaseEpoch = snapshotRebaseEpoch
        let result = await execution(
            ScanExecutionRequest(
                config: currentConfig,
                roots: currentScanRoots.roots,
                rootsSignature: ScanSchedulerPolicy.scanRootsSignature(currentScanRoots.roots),
                knownRepositoryPaths: [],
                ignoredRepositoryPaths: ignoredRepositoryPaths,
                forceRepositoryDiscovery: true,
                previousSnapshot: lastResult,
                source: .manual,
                metrics: metricsCollector
            ))
        lastScanMetrics = metricsCollector.snapshot()

        if Task.isCancelled || terminating {
            isScanning = false
            if refreshPhase == .refreshing {
                refreshPhase = .idle
                refreshFailureMessage = nil
            }
            diagnostics.lastRefreshCompletedAt = Date()
            return makeSelfCheckReport()
        }

        if let failureMessage = scanFailureMessage(
            for: result.data,
            scanRoots: currentScanRoots,
            warnings: result.warnings
        ) {
            let previousSnapshot = lastResult
            let combinedWarnings = summarizeWarnings(
                result.warnings,
                accessWarning: currentScanRoots.warning
            )

            isScanning = false
            refreshPhase = .failure
            refreshFailureMessage = failureMessage
            scanRootAccessWarning = currentScanRoots.warning
            warnings = [failureMessage] + combinedWarnings.filter { $0 != failureMessage }
            diagnostics.validationIssues = warnings
            diagnostics.nextSteps = suggestedNextSteps(from: warnings)
            recordEvent(.scanFailed, "Self-check failed: \(failureMessage)")
            lastDiscoveredRepositoryPaths = result.discoveredRepositoryPaths
            lastRepositoryDiscoveryAt = nil
            // 快照若已早于一次冲突重基，只跳过快照写入，失败汇报保持不变。
            if discardSupersededRound(
                capturedSourceEpoch: capturedSourceRebaseEpoch,
                phase: .failure
            ) {
                return makeSelfCheckReport()
            }
            persistRepositoryTrustFailure(
                failureMessage,
                fallbackSnapshot: result.data
            )
            cleanupRemovedRepositoryPins(previous: previousSnapshot, current: lastResult)
            return makeSelfCheckReport()
        }

        if discardSupersededRound(
            capturedSourceEpoch: capturedSourceRebaseEpoch,
            phase: .idle
        ) {
            return makeSelfCheckReport()
        }

        let previousSnapshot = lastResult
        let pinned = applyPins(result.data)
        let completedAt = DateFormatting.date(from: pinned.generatedAt)
        let isDegraded =
            pinned.scanSummary.errorRepositories > 0
            || GitRepositoryScanner.discoveryWasIncomplete(result.warnings)
        let trustedResult = pinned.withLastSuccessfulRefreshAt(
            !isDegraded && completedAt != nil
                ? pinned.generatedAt
                : previousSnapshot.lastSuccessfulRefreshAt
        )
        let combinedWarnings = summarizeWarnings(
            result.warnings,
            accessWarning: currentScanRoots.warning
        )
        warnings = combinedWarnings
        let recorded = recordActivityEvents(
            previous: previousSnapshot,
            current: trustedResult,
            observedAt: trustedResult.generatedAt
        )
        cleanupRemovedRepositoryPins(previous: previousSnapshot, current: recorded)

        lastResult = recorded
        lastScanAt = completedAt
        diagnostics.lastScanAt = lastScanAt
        isScanning = false
        refreshPhase = isDegraded ? .degraded : .success
        refreshFailureMessage = nil
        scanRootAccessWarning = currentScanRoots.warning
        diagnostics.validationIssues = warnings
        lastDiscoveredRepositoryPaths = result.discoveredRepositoryPaths
        if GitRepositoryScanner.discoveryWasIncomplete(result.warnings) {
            lastRepositoryDiscoveryAt = nil
        } else {
            lastRepositoryDiscoveryAt = Date()
            lastRepositoryDiscoveryScanRootsSignature = ScanSchedulerPolicy.scanRootsSignature(
                currentScanRoots.roots
            )
        }

        syncSharedSnapshot(from: recorded, previousSnapshot: previousSnapshot, reason: "self-check")
        recordEvent(.scanSucceeded, "Self-check refreshed \(recorded.scanSummary.totalRepositories) repos")

        return makeSelfCheckReport()
    }

    // MARK: - Background scheduling

    func startBackgroundScanning(refreshIfNeeded: Bool = true) {
        guard !terminating else { return }
        stopBackgroundScanning()
        backgroundScanningEnabled = true
        if refreshIfNeeded {
            handleLifecycleRefresh(.startup)
        }
        scheduleNextTimer()
    }

    func stopBackgroundScanning() {
        backgroundScanningEnabled = false
        backgroundTimer?.invalidate()
        backgroundTimer = nil
    }

    private func scheduleNextTimer() {
        guard backgroundScanningEnabled,
            !terminating,
            !workSuspended,
            !sessionInactive
        else {
            backgroundTimer?.invalidate()
            backgroundTimer = nil
            return
        }
        backgroundTimer?.invalidate()
        let timer = Timer.scheduledTimer(
            withTimeInterval: scanIntervalSeconds,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                    self.backgroundScanningEnabled,
                    !self.terminating,
                    !self.workSuspended,
                    !self.sessionInactive
                else {
                    return
                }
                self.backgroundTimer = nil
                self.scanNow(source: .timer)
                self.scheduleNextTimer()
            }
        }
        // Allow power-coalescing tolerance: 10 % of the interval
        // enables the system to align this timer with other wake sources.
        timer.tolerance = scanIntervalSeconds * 0.1
        backgroundTimer = timer
    }

    // MARK: - Adaptive interval

    /// Bounded background scan cadence for the periodic timer.
    ///
    /// The shared snapshot has a hard freshness contract (stale at 10 min,
    /// expired at 30 min) and the Widget hides repository data once the
    /// snapshot ages past the stale threshold. The interval must therefore
    /// never exceed that threshold in any power state: unbounded adaptive
    /// extension (30–120 min on battery/low-power) lets the snapshot
    /// legitimately age to "已过期" while the app runs in the background,
    /// leaving the Widget stuck until the user interacts with it.
    static func effectiveScanInterval(
        consecutiveNoChanges: Int,
        powerState: String
    ) -> TimeInterval {
        let newInterval: TimeInterval

        switch consecutiveNoChanges {
        case noChangeThreshold3...:
            newInterval = maxInterval
        case noChangeThreshold2...:
            newInterval = extendedInterval2
        case noChangeThreshold1...:
            newInterval = extendedInterval1
        default:
            newInterval = baseInterval
        }

        // Power-aware floor and ceiling
        let floor: TimeInterval
        let ceiling: TimeInterval?
        switch powerState {
        case "low-power":
            floor = lowPowerBaseInterval
            ceiling = lowPowerMaxInterval
        case "battery":
            floor = lowPowerBaseInterval
            ceiling = batteryMaxInterval
        default:
            floor = baseInterval
            ceiling = nil
        }

        let clamped = max(newInterval, floor)
        let powerClamped = ceiling.map { min(clamped, $0) } ?? clamped
        // Freshness cap: a scan must always land before the snapshot crosses
        // the stale threshold, in every power state.
        return min(powerClamped, RefreshStatusFormatter.staleThreshold)
    }

    private func updateScanInterval() {
        updatePowerState()
        scanIntervalSeconds = Self.effectiveScanInterval(
            consecutiveNoChanges: consecutiveNoChanges,
            powerState: powerState
        )
        AppGroupStore.defaults?
            .set(scanIntervalSeconds, forKey: lastScanIntervalKey)

        // Re-schedule if timer is active
        if backgroundTimer != nil {
            scheduleNextTimer()
        }
    }

    // MARK: - Change detection

    private func hadChanges(before: AppGroupData, after: AppGroupData) -> Bool {
        ScanSchedulerPolicy.hasMeaningfulSnapshotChanges(
            previousSnapshot: before,
            nextSnapshot: after
        )
    }

    /// Background resolution deliberately does not refresh or persist bookmarks.
    private nonisolated static func resolveScanRootsOffMain(
        locationConfig: ScanLocationConfiguration
    ) async -> (roots: [String], warning: String?) {
        await ScanRootResolver.resolveConcurrently(locationConfig, warningContext: .scan) { directory in
            guard let bookmark = directory.bookmarkData else { return nil }
            var stale = false
            return try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        }
    }

    private func scanRoots() -> (roots: [String], warning: String?) {
        // Capture the configuration before resolving: refreshed bookmarks may
        // mutate the scheduler's configuration while this snapshot is traversed.
        let result = ScanRootResolver.resolve(scanLocationConfiguration, warningContext: .settings) {
            resolvedURL(for: $0)
        }
        diagnostics.scanRoots = result.roots
        diagnostics.scanRootWarnings = result.warning.map { [$0] } ?? []
        return result
    }

    // MARK: - Shared snapshot sync

    private func restoreActivityEvents() {
        guard let activityEventStore else { return }
        switch activityEventStore.load() {
        case .success(let result):
            let migratedEvents = result.events.map { event in
                guard let migratedID = activityRepositoryIDMigrations[event.repositoryID] else {
                    return event
                }
                return event.remappingRepositoryID(to: migratedID)
            }
            let repositoryIDs = Set(lastResult.repositories.map(\.id))
            let scopedEvents = activityEventStore.pruning(
                migratedEvents,
                keepingRepositoryIDs: repositoryIDs
            )
            activityEvents = scopedEvents
            // Only claim the on-disk state when the archive exists and matches
            // what we just decided to keep. A missing archive or a failed
            // migration save leaves this nil, so the next round writes.
            var persistedEvents: [ActivityEvent]? =
                FileManager.default.fileExists(
                    atPath: activityEventStore.fileURL.path
                ) ? scopedEvents : nil
            if scopedEvents != result.events {
                switch activityEventStore.save(scopedEvents) {
                case .success:
                    persistedEvents = scopedEvents
                case .failure(let error):
                    warnings.append(error.localizedDescription)
                    persistedEvents = nil
                }
            }
            lastPersistedActivityEvents = persistedEvents
            switch result.recovery {
            case .none:
                break
            case .migratedLegacy:
                warnings.append("已迁移旧版活动记录")
            case .recoveredCorruption:
                warnings.append("活动记录损坏，已恢复为空记录并继续运行")
            }
        case .failure(let error):
            warnings.append(error.localizedDescription)
        }
    }

    /// Records activity events for a round and returns the snapshot with the
    /// widget summary attached. Internal (not private) so tests can drive one
    /// round deterministically without the scheduler's timers or App Group I/O.
    func recordActivityEvents(
        previous: AppGroupData,
        current: AppGroupData,
        observedAt: String
    ) -> AppGroupData {
        let detected = ActivityEventDiffer.events(
            previous: previous,
            current: current,
            observedAt: observedAt
        )
        let merger =
            activityEventStore
            ?? ActivityEventStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let repositoryIDs = Set(current.repositories.map(\.id))
        let scopedExisting = merger.pruning(
            activityEvents,
            keepingRepositoryIDs: repositoryIDs
        )
        let newEvents = ActivityEventDeduplicator.newEvents(
            from: detected,
            comparedTo: scopedExisting
        )
        let merged = merger.pruning(
            merger.merging(existing: scopedExisting, newEvents: newEvents),
            keepingRepositoryIDs: repositoryIDs
        )

        // `save` re-encodes the whole (pretty printed) archive, so writing a
        // list that is already on disk rewrites an identical file. The skip is
        // therefore keyed on the last *confirmed* on-disk content
        // (`lastPersistedActivityEvents`, only advanced by a successful save),
        // never on the in-memory list alone: if the previous save failed, the
        // next round — changed or not — still writes. Repository-scope pruning
        // counts as a change because `merged` is compared against the persisted
        // list.
        activityEvents = merged

        if let eventStore = activityEventStore, merged != lastPersistedActivityEvents {
            // Optimistic marker: the archive either already holds `merged` or a
            // write of exactly `merged` is now in flight, so an immediately
            // following round with the same list may skip. A failed write clears
            // it again (when it is still the current marker), so the next round
            // retries instead of leaving the archive stale.
            lastPersistedActivityEvents = merged
            let saveQueue = activityEventSaveQueue
            let measurementObserver = self.measurementObserver
            Task.detached(priority: .utility) { @Sendable [weak self, saveQueue] in
                // Save requests are serialized in submission order. Without
                // this, an older empty/partial round can finish after a newer
                // round and overwrite the archive with stale bytes.
                let archiveSaveStartedAt = ProcessInfo.processInfo.systemUptime
                switch await saveQueue.save(merged, using: eventStore) {
                case .success(let saved):
                    await MainActor.run { @MainActor in
                        guard let self else { return }
                        // The in-memory list is already authoritative. Never
                        // replace it from an out-of-order completion; only
                        // reaffirm the marker if this is still the current save.
                        if self.lastPersistedActivityEvents == merged {
                            self.lastPersistedActivityEvents = saved
                        }
                    }
                case .failure(let error):
                    let message = error.localizedDescription
                    await MainActor.run { @MainActor in
                        guard let self else { return }
                        if self.lastPersistedActivityEvents == merged {
                            self.lastPersistedActivityEvents = nil
                        }
                        if !self.warnings.contains(message) {
                            self.warnings.append(message)
                        }
                    }
                }
                measurementObserver?.record(
                    name: "activity_archive_save_queue",
                    duration: ProcessInfo.processInfo.systemUptime - archiveSaveStartedAt, calls: 1)
            }
        }

        let now = DateFormatting.date(from: observedAt) ?? Date()
        return current.withRecentActivityEvents(
            ActivityEventWidgetSummaryBuilder.build(from: activityEvents, now: now)
        )
    }

    /// Record repository state history points into the history store.
    /// Runs asynchronously on a utility queue to avoid blocking the main thread.
    /// Returns the round's task, which yields the grouped archive view the recording
    /// wrote so the same refresh can assess it without decoding the file again.
    private func recordHistoryFromSnapshot(
        _ snapshot: AppGroupData
    ) -> Task<Result<[String: [RepositoryHistoryEntry]], HistoryStoreError>, Never>? {
        guard let historyStore else { return nil }
        let recordedAt = snapshot.generatedAt
        let repositories = snapshot.repositories
        let measurementObserver = self.measurementObserver
        let backgroundCompactionThreshold = Self.backgroundHistoryCompactionThreshold

        return Task.detached(priority: .utility) { @Sendable in
            // Classification and read-merge-write share one locked archive load.
            let archiveSaveStartedAt = ProcessInfo.processInfo.systemUptime
            // The "nearing the entry limit" trim is part of this save, so the view
            // returned below is the archive on disk rather than a pre-trim snapshot
            // of it, and the file is decoded once instead of twice.
            let recorded = historyStore.recordSnapshotStates(
                repositories: repositories,
                recordedAt: recordedAt,
                backgroundCompactionThreshold: backgroundCompactionThreshold
            )
            if case .success(let result) = recorded, result.outcome.addedCount > 0 {
                // Non-blocking background note — diagnostics available via scheduler.historyDiagnostics
                _ = historyStore.diagnosticsSnapshot()
            }
            measurementObserver?.record(
                name: "repository_history_archive_update",
                duration: ProcessInfo.processInfo.systemUptime - archiveSaveStartedAt, calls: 1)
            return recorded.map(\.groupedEntries)
        }
    }

    private func restorePersistedSnapshot() {
        syncStoreInspection()
        _ = AppGroupStore.cleanupTemporaryFiles()
        switch AppGroupStore.readDetailed() {
        case .success(let storedRead):
            let snapshot = storedRead.snapshot
            let migration = RepositoryIdentityMigration.migrate(
                snapshot: snapshot,
                pinnedIDs: pinnedRepoIDs
            )
            activityRepositoryIDMigrations = migration.repositoryIDMigrations
            if migration.pinnedIDs != pinnedRepoIDs {
                pinnedRepoIDs = migration.pinnedIDs
            }

            let migratedPinnedSnapshot = applyPins(migration.snapshot)
            let scopeChanged = migratedPinnedSnapshot != snapshot
            var restoredSnapshot = migratedPinnedSnapshot
            var sharedSnapshot = snapshot
            var startupWriteError: String?
            // 启动阶段可能写两次（回写仓库范围、清除残留刷新标记），失败原因必须
            // 指向真正失败的那一步，不能一律说成“更新共享仓库范围”。
            var startupWriteFailureSteps: [String] = []
            // 写回携带读盘时观察到的 storageRevision，防止与双实例或
            // --self-check 并发时用旧数据覆盖新写入（跨进程 CAS 保护）。
            var observedStorageRevision = storedRead.snapshot.storageRevision
            let storageSourceNeedsRewrite: Bool
            switch storedRead.source {
            case .primary:
                storageSourceNeedsRewrite = false
            case .migratedPrimary, .backup:
                storageSourceNeedsRewrite = true
            }
            if migration.changed || scopeChanged || storageSourceNeedsRewrite {
                requiresStartupScopeRefresh = true
                let written = migratedPinnedSnapshot.withWrittenAt(
                    snapshot.writtenAt ?? DateFormatting.nowISO()
                )
                switch AppGroupStore.write(written, observedStorageRevision: observedStorageRevision) {
                case .success(let verified):
                    restoredSnapshot = verified
                    sharedSnapshot = verified
                    observedStorageRevision = verified.storageRevision
                    lastCommittedStorageRevision = max(
                        lastCommittedStorageRevision,
                        verified.storageRevision
                    )
                    requiresStartupScopeRefresh = false
                    if scopeChanged {
                        AppGroupStore.reloadWidgets()
                    }
                case .failure(let error):
                    startupWriteError = error.localizedDescription
                    startupWriteFailureSteps.append("写回共享仓库范围")
                }
            }

            let pinned = applyPins(restoredSnapshot)
            lastResult = pinned

            // If the persisted snapshot has a stale isRefreshing flag (e.g. from
            // a previous scan that was killed or never completed), clear it now
            // so the Widget doesn't remain stuck in "refreshing" state across
            // app restarts.
            var clearedRefreshingDetail: String?
            if pinned.isRefreshing == true {
                let cleared = pinned.withIsRefreshing(nil)
                // Always clear isRefreshing in memory even if the disk write
                // fails, so the next scan does not propagate a stale flag.
                lastResult = cleared
                switch AppGroupStore.write(cleared, observedStorageRevision: observedStorageRevision) {
                case .success(let verified):
                    // 采纳本次写入后的真实快照：磁盘 revision 已经加一，若内存仍
                    // 停留在旧值，下一次刷新起点的 CAS 写入会因观察到旧版本被拒。
                    lastResult = verified
                    sharedSnapshot = verified
                    observedStorageRevision = verified.storageRevision
                    lastCommittedStorageRevision = max(
                        lastCommittedStorageRevision,
                        verified.storageRevision
                    )
                    clearedRefreshingDetail = "已清除先前残留的 isRefreshing 状态。"
                case .failure(let error):
                    startupWriteError = error.localizedDescription
                    startupWriteFailureSteps.append("清除残留的 isRefreshing 标记")
                    clearedRefreshingDetail =
                        "已清除内存中的 isRefreshing 状态，但磁盘写入失败：\(error.localizedDescription)"
                }
            }

            if pinned.repositories.contains(where: { $0.workspaceKind == nil }) {
                // Snapshots written before workspace classification existed
                // need one prompt refresh. The scanner can then inspect the
                // known repositories and discover registered linked
                // worktrees without waiting for the normal discovery TTL.
                requiresStartupScopeRefresh = true
            }
            diagnostics.lastSnapshotStoreTrigger = "startup"
            diagnostics.lastSnapshotStoreState = startupWriteError == nil ? .restored : .failed
            let restoreDetail = StartupRestoreDetailBuilder.build(
                source: storedRead.source,
                persistenceState: storedRead.snapshot.persistenceState,
                repositoryCount: restoredSnapshot.repositories.count
            )
            // 写入失败时以真实错误为准，并点名失败的步骤；成功时保留启动还原信息
            // 和残留标记明细。
            let failedStepDetail = startupWriteError.map { error in
                "启动时\(startupWriteFailureSteps.joined(separator: "、"))失败：\(error)"
            }
            diagnostics.lastSnapshotStoreDetail =
                failedStepDetail
                ?? clearedRefreshingDetail.map { "\($0) · \(restoreDetail)" }
                ?? restoreDetail
            diagnostics.sharedDataSnapshot = sharedSnapshot
            diagnostics.snapshotDecodable = true
            let now = Date()
            diagnostics.sharedDataReadAt = now
            diagnostics.sharedDataReadError = nil
            diagnostics.sharedDataWriteError = startupWriteError
            diagnostics.lastGeneratedAt = sharedSnapshot.generatedAt
            diagnostics.lastWrittenAt = sharedSnapshot.writtenAt
            if let writtenAt = sharedSnapshot.writtenAt.flatMap(DateFormatting.date(from:)) {
                diagnostics.lastSharedWriteAt = writtenAt
            }
            if let generatedAt = DateFormatting.date(from: restoredSnapshot.generatedAt) {
                lastScanAt = generatedAt
                diagnostics.lastScanAt = generatedAt
            }
            let retainedOnly = ScanSchedulerPolicy.allRepositoryDataUnavailable(pinned.repositories)
            if let startupWriteError {
                // 只描述真正失败的那一步：仅清除残留标记失败时，仓库范围其实已经落盘。
                sharedSnapshotSyncFailureMessage =
                    "启动时未能\(startupWriteFailureSteps.joined(separator: "、"))"
                warnings = [sharedSnapshotSyncFailureMessage ?? "共享快照同步失败", startupWriteError]
            } else {
                sharedSnapshotSyncFailureMessage = nil
                warnings = []
            }

            if retainedOnly {
                let message = "上次扫描未能刷新仓库，当前显示上次成功或未知数据"
                refreshPhase = .failure
                refreshFailureMessage = message
                if !warnings.contains(message) {
                    warnings.insert(message, at: 0)
                }
            } else if pinned.scanSummary.errorRepositories > 0 {
                refreshPhase = .degraded
                refreshFailureMessage = nil
            } else {
                refreshPhase = .idle
                refreshFailureMessage = nil
            }
            setWidgetReadableSnapshot(sharedSnapshot, readAt: now)
            // 以本实例当前持有的快照（已清除残留标记并采纳写入后的版本）为
            // 比对基准：否则残留标记被清除后，启动校验会误报“快照不一致”。
            validateConsistency(
                expected: lastResult, shared: sharedSnapshot, widget: diagnostics.widgetSnapshot, reason: "startup")
        case .failure(.snapshotMissing):
            diagnostics.snapshotDecodable = false
            diagnostics.sharedDataSnapshot = nil
            diagnostics.widgetSnapshot = nil
            diagnostics.sharedDataReadError = nil
            diagnostics.widgetSnapshotReadError = nil
            diagnostics.validationIssues = []
            refreshPhase = .idle
            refreshFailureMessage = nil
            sharedSnapshotSyncFailureMessage = nil
            warnings = []
        case .failure(let error):
            diagnostics.snapshotDecodable = false
            diagnostics.sharedDataReadError = error.localizedDescription
            diagnostics.widgetSnapshotReadError = error.localizedDescription
            diagnostics.validationIssues = [error.localizedDescription]
            refreshPhase = .failure
            refreshFailureMessage = "读取共享快照失败"
            sharedSnapshotSyncFailureMessage = nil
            recordEvent(.sharedDataReadFailed, "Shared snapshot read failed at startup: \(error.localizedDescription)")
        }
    }

    /// Monotonic token for shared-snapshot writes. Writes are also chained by
    /// `snapshotSyncTask`, so a newer snapshot always observes completion of
    /// any older write before reading the current storage revision.
    private var syncTaskGeneration: UInt64 = 0
    private var snapshotSyncTask: Task<Void, Never>?
    /// 本实例已知自己写入成功的最高 `storageRevision`，即调度器自己的写入来源版本。
    /// 它只用于跨进程 CAS 的“本实例已提交到哪里”判断，因此绝不能超过磁盘上的
    /// 真实版本；任何成功写入都必须用 `max` 合入，不能直接覆盖。
    private var lastCommittedStorageRevision: UInt64 = 0
    /// 冲突重基代：本实例把基线换成磁盘现状（重基）时推进。
    /// 排队中的写入若在重基之前就捕获了这一代，说明它的载荷来源版本早于重基后的
    /// 基线，必须直接放弃——否则会用一个重基前就过期的基线把刚采纳的外部内容
    /// 覆盖回去，重基本身也失去意义。
    private var snapshotRebaseEpoch: UInt64 = 0
    /// 已完成（含被丢弃或被取代）的最高同步代。与 `syncTaskGeneration` 一起回答
    /// “还有没有排队中或正在执行的共享快照写入”。它只增不减。
    private var completedSyncGeneration: UInt64 = 0

    /// 是否还有排队中或正在执行的共享快照写入。只有同步任务真正走到退出点才会
    /// 清除，因此它比采样诊断状态更能证明后台写入已经落地。
    var hasPendingSnapshotSync: Bool { completedSyncGeneration < syncTaskGeneration }

    private func invalidatePendingSnapshotSync() {
        syncTaskGeneration &+= 1
        // 作废即视为“没有待完成写入”：被作废的任务不会再写出任何东西，完成代
        // 必须一起推进，否则 `hasPendingSnapshotSync` 会永远为真。
        completedSyncGeneration = syncTaskGeneration
    }

    /// 登记一代同步任务的完成（只增不减）。每个退出路径都必须调用它。
    private func markSnapshotSyncCompleted(_ generation: UInt64) {
        completedSyncGeneration = max(completedSyncGeneration, generation)
    }

    /// 丢弃一个来源快照已被冲突重基取代的轮次结果。
    ///
    /// 重基代必须绑定在“来源快照被捕获的那一刻”，而不是“同步被调用的那一刻”：
    /// 本轮的扫描结果跨过 await 之后，本实例可能已经在另一次写入的冲突里把基线
    /// 换成了磁盘现状。此时再发布本轮结果，等于用一个重基前的旧快照覆盖刚采纳的
    /// 外部内容，而 `lastCommittedStorageRevision` 还会为它背书，让 CAS 通过。
    /// 因此这里直接丢弃整轮结果，下一次刷新会基于重基后的基线重新推导。
    ///
    /// 队列里那层“写入前比对重基代”的守卫与本判断互补：这里挡住“结果本身早于
    /// 重基”，那里挡住“载荷入队之后才发生重基”。
    ///
    /// 调用方负责收尾（`completeCurrentScanAndDrain()`、`defer` 或直接返回）。
    /// - Parameter phase: 丢弃后保留的刷新阶段（成功路径用 `.idle`，失败路径保持
    ///   `.failure` 与已有的失败消息）。
    /// - Returns: 是否真的丢弃了本轮结果。
    @discardableResult
    private func discardSupersededRound(
        capturedSourceEpoch: UInt64,
        phase: RefreshPhase
    ) -> Bool {
        guard snapshotRebaseEpoch != capturedSourceEpoch else { return false }
        isScanning = false
        currentProgress = nil
        refreshPhase = phase
        diagnostics.lastRefreshCompletedAt = Date()
        diagnostics.lastSnapshotStoreState = .idle
        diagnostics.lastSnapshotStoreDetail =
            "本轮结果的来源快照已被一次冲突重基取代（基线已换成磁盘现状），本轮结果已丢弃；下一次刷新会基于磁盘现状重新推导。"
        recordEvent(
            .sharedDataWriteFailed,
            "Round result discarded: its source snapshot was superseded by a conflict rebase"
        )
        return true
    }

    private func syncSharedSnapshot(
        from snapshot: AppGroupData,
        previousSnapshot: AppGroupData? = nil,
        reason: String,
        canonicalizationScope: RepositoryIdentity.CanonicalizationScope? = nil
    ) {
        // Every sync derives the same payload several times: the pre-write
        // pass here, the post-write read-back pass and the widget projection.
        // One reuse map per sequence resolves each repository path once for all
        // of them. A caller that already owns a map for its own sequence (the
        // scan-completion path, whose first pass has run before this call)
        // passes it so that pass joins the same map; every other caller gets a
        // map that lives exactly as long as this sequence.
        let derivationScope = canonicalizationScope ?? RepositoryIdentity.CanonicalizationScope()
        let writtenAt = DateFormatting.nowISO()
        // Always clear isRefreshing before writing so the Widget never
        // sees a stale "refreshing" flag from a killed or crashed scan.
        let applyPinsStartedAt = ProcessInfo.processInfo.systemUptime
        let pinnedSnapshot = applyPins(snapshot, using: derivationScope)
        measurementObserver?.record(
            name: "snapshot_prepare_apply_pins", duration: ProcessInfo.processInfo.systemUptime - applyPinsStartedAt,
            calls: 1)
        let snapshotToWrite =
            pinnedSnapshot
            .withWrittenAt(writtenAt)
            .withPendingItemWidgetSummary(
                pendingItems.isEmpty ? nil : pendingItemWidgetSummary
            )
            .withIsRefreshing(false)
        let prevSnapshot = previousSnapshot ?? lastResult
        let fallbackObservedRevision = prevSnapshot.storageRevision

        syncTaskGeneration &+= 1
        let currentGeneration = syncTaskGeneration
        // 代与重基代一起捕获：排队期间只要发生过一次重基，本载荷就作废。
        let capturedRebaseEpoch = snapshotRebaseEpoch
        let previousWrite = snapshotSyncTask
        let measurementObserver = self.measurementObserver

        diagnostics.lastSnapshotStoreTrigger = reason
        diagnostics.lastSnapshotStoreState = .idle
        diagnostics.lastSnapshotStoreDetail = "正在把 \(snapshotToWrite.repositories.count) 个仓库写入共享快照…"

        let task = Task.detached(priority: .utility) { @Sendable [weak self] in
            // Serialize all scheduler writes. A generation-only check allowed
            // an already-started older write to finish after a newer write.
            if let previousWrite {
                await previousWrite.value
            }
            guard !Task.isCancelled else {
                // 被取消同样结束了一代同步，必须登记完成代，否则
                // `hasPendingSnapshotSync` 会永远为真。
                await MainActor.run { [weak self] in
                    self?.markSnapshotSyncCompleted(currentGeneration)
                }
                return
            }

            let shouldProceed = await MainActor.run { [weak self] in
                guard let self else { return false }
                guard !self.terminating, self.syncTaskGeneration == currentGeneration else {
                    // 本任务不会再写入任何东西，这里就是它的最后一个动作。
                    self.markSnapshotSyncCompleted(currentGeneration)
                    return false
                }
                return true
            }
            guard shouldProceed else { return }

            // 与下面“是否仍是最新代”的判断共用同一次主 actor 跳转：同时取回本实例
            // 自己已提交的最高版本与当前重基代。这里不读磁盘，也不再新增一次
            // 主 actor 跳转。
            let preWriteState = await MainActor.run {
                [weak self] () -> (committedRevision: UInt64, rebaseEpoch: UInt64)? in
                guard let self else { return nil }
                guard !self.terminating, self.syncTaskGeneration == currentGeneration else {
                    return nil
                }
                return (self.lastCommittedStorageRevision, self.snapshotRebaseEpoch)
            }
            guard let preWriteState else {
                // 与 shouldProceed 同一判定：本任务不会再写入任何东西。
                await MainActor.run { [weak self] in
                    self?.markSnapshotSyncCompleted(currentGeneration)
                }
                return
            }
            // 重基已经推进却仍要提交，等于用重基前过期的基线覆盖刚采纳的外部内容，
            // 所以这里连写都不发起。
            guard preWriteState.rebaseEpoch == capturedRebaseEpoch else {
                // 载荷被丢弃也必须留下终态，否则诊断会一直停在“正在写入”。
                // 代际已推进或正在终止时不发布终态：那个状态属于更新的一代。
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let isCurrentGeneration =
                        !self.terminating
                        && self.syncTaskGeneration == currentGeneration
                    self.markSnapshotSyncCompleted(currentGeneration)
                    guard isCurrentGeneration else { return }
                    self.diagnostics.lastSnapshotStoreState = .idle
                    self.diagnostics.lastSnapshotStoreDetail =
                        "本轮载荷的来源快照已被一次冲突重基取代，写入已丢弃；下一次刷新会基于磁盘现状重新推导。"
                    self.recordEvent(
                        .sharedDataWriteFailed,
                        "Shared snapshot write dropped: payload predates a conflict rebase"
                    )
                }
                return
            }

            // CAS 比对的是“本轮载荷的来源版本”，而不是刚刚读到的磁盘版本：只要
            // 磁盘版本不等于本实例的观察值（被外部推进，或被外部删除/还原而回退），
            // 存储层的 `baselineRevision != observedRevision` 守卫就会拒绝旧载荷，
            // 不再把旧快照写成新版本。本实例的链式写入不会因此误触发，因为
            // `await previousWrite.value` 保证 `lastCommittedStorageRevision` 已是最新。
            let observedStorageRevision = max(
                snapshotToWrite.storageRevision,
                fallbackObservedRevision,
                preWriteState.committedRevision
            )

            let snapshotWriteStartedAt = ProcessInfo.processInfo.systemUptime
            let writeResult = AppGroupStore.write(
                snapshotToWrite,
                observedStorageRevision: observedStorageRevision
            )
            measurementObserver?.record(
                name: "snapshot_commit_and_verify",
                duration: ProcessInfo.processInfo.systemUptime - snapshotWriteStartedAt, calls: 1)

            // 冲突重基只走对账失败这一条路径：在这里（仍然不在主线程上）读一次
            // 磁盘，把本实例的基线换成磁盘现状。成功与其他错误都不读，常规写入
            // 的磁盘开销不变，任务内也不重试。
            var rebasedSnapshot: AppGroupData?
            if case .failure(.crossProcessWriteDetected(_, _)) = writeResult,
                case .success(let onDisk) = AppGroupStore.read()
            {
                rebasedSnapshot = onDisk
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                // 写入的最后一个动作就是这里：先登记完成代，再走成功/失败分支，
                // 这样被取代的写入同样能清掉 `hasPendingSnapshotSync`。
                self.markSnapshotSyncCompleted(currentGeneration)
                if case .success(let readBack) = writeResult {
                    // 先于“是否仍是最新代”判断记录提交版本：已被取代的写入同样推进了
                    // 磁盘 revision，漏记会让后续写入用自己的旧值做 CAS 而被拒绝。
                    self.lastCommittedStorageRevision = max(
                        self.lastCommittedStorageRevision,
                        readBack.storageRevision
                    )
                }
                if let rebasedSnapshot {
                    // 重基同样先于代际判断：即使本任务已被取代，也不能把基线留在
                    // 旧版本上，否则它之后的每一次写入都会继续被拒。
                    // 这里用赋值而不是 max：那个高水位正是必须丢弃的东西，继续取
                    // max 会让本实例永远卡在同一个冲突上。
                    self.lastResult = self.applyPins(rebasedSnapshot)
                    self.lastCommittedStorageRevision = rebasedSnapshot.storageRevision
                    self.snapshotRebaseEpoch &+= 1
                    // 诊断必须与磁盘现状一致，不能继续显示被放弃的本轮版本。
                    self.diagnostics.sharedDataSnapshot = rebasedSnapshot
                    self.diagnostics.lastGeneratedAt = rebasedSnapshot.generatedAt
                    self.diagnostics.lastWrittenAt = rebasedSnapshot.writtenAt
                    self.diagnostics.sharedDataReadAt = Date()
                    // 磁盘快照刚刚被成功读取并采纳：可解码性与读错误必须同步纠正，
                    // 否则诊断会继续声称快照不可解码。
                    self.diagnostics.snapshotDecodable = true
                    self.diagnostics.sharedDataReadError = nil
                }
                guard !self.terminating,
                    self.syncTaskGeneration == currentGeneration
                else { return }
                switch writeResult {
                case .success(let readBack):
                    self.handleSyncSnapshotSuccess(
                        readBack: readBack,
                        prevSnapshot: prevSnapshot,
                        reason: reason,
                        canonicalizationScope: derivationScope
                    )
                case .failure(let error):
                    self.handleSyncSnapshotFailure(
                        error: error,
                        reason: reason
                    )
                }
            }
        }
        snapshotSyncTask = task
    }

    private func handleSyncSnapshotSuccess(
        readBack: AppGroupData,
        prevSnapshot: AppGroupData?,
        reason: String,
        canonicalizationScope: RepositoryIdentity.CanonicalizationScope
    ) {
        let now = Date()
        sharedSnapshotSyncFailureMessage = nil
        syncStoreInspection()
        appGroupAvailable = AppGroupStore.isAvailable
        lastCommittedStorageRevision = max(
            lastCommittedStorageRevision,
            readBack.storageRevision
        )
        diagnostics.lastRefreshCompletedAt = now
        diagnostics.lastSharedWriteAt =
            readBack.writtenAt
            .flatMap(DateFormatting.date(from:)) ?? now
        diagnostics.lastGeneratedAt = readBack.generatedAt
        diagnostics.lastWrittenAt = readBack.writtenAt
        diagnostics.sharedDataWriteError = nil
        diagnostics.snapshotDecodable = true
        diagnostics.lastSnapshotStoreState = .verified
        diagnostics.lastSnapshotStoreDetail = "已写入并读回校验成功：\(readBack.repositories.count) 个仓库，reason=\(reason)。"
        diagnostics.sharedDataReadAt = Date()
        diagnostics.sharedDataSnapshot = readBack
        diagnostics.sharedDataReadError = nil
        setWidgetReadableSnapshot(
            readBack,
            readAt: Date(),
            canonicalizationScope: canonicalizationScope
        )
        validateConsistency(
            expected: readBack,
            shared: readBack,
            widget: diagnostics.widgetSnapshot,
            reason: reason
        )
        lastResult = applyPins(readBack, using: canonicalizationScope)
        let prev = prevSnapshot ?? lastResult
        let reloadDecision = ScanSchedulerPolicy.widgetReloadDecision(
            previousSnapshot: prev,
            nextSnapshot: lastResult,
            reason: reason
        )
        diagnostics.lastWidgetReloadState = reloadDecision.shouldRequest ? .requested : .skipped
        diagnostics.lastWidgetReloadDetail = reloadDecision.detail
        if reloadDecision.shouldRequest {
            diagnostics.lastReloadRequestedAt = Date()
            recordEvent(.widgetReloadRequested, "Widget reload requested (\(reason)): \(reloadDecision.detail)")
            let widgetReloadStartedAt = ProcessInfo.processInfo.systemUptime
            AppGroupStore.reloadWidgets()
            measurementObserver?.record(
                name: "widget_reload_request_api",
                duration: ProcessInfo.processInfo.systemUptime - widgetReloadStartedAt, calls: 1)
        } else {
            recordEvent(.widgetReloadSkipped, "Widget reload skipped (\(reason)): \(reloadDecision.detail)")
        }
        recordEvent(
            .sharedDataWritten,
            "Shared snapshot written (\(readBack.repositories.count) repos, \(reason))"
        )
    }

    private func handleSyncSnapshotFailure(
        error: AppGroupStoreError,
        reason: String
    ) {
        syncStoreInspection()
        diagnostics.lastRefreshCompletedAt = Date()
        diagnostics.sharedDataWriteError = error.localizedDescription
        // 跨进程 CAS 拒绝只说明磁盘版本与观察值不一致，并没有证明快照本身
        // 不可解码，因此这里不改写 snapshotDecodable。
        if case .crossProcessWriteDetected(_, _) = error {
            // 冲突不改变可解码性判断
        } else {
            diagnostics.snapshotDecodable = false
        }
        diagnostics.validationIssues = [error.localizedDescription]
        diagnostics.lastSnapshotStoreState = .failed
        diagnostics.lastSnapshotStoreDetail = Self.snapshotStoreFailureDetail(for: error)
        diagnostics.lastWidgetReloadState = .idle
        diagnostics.lastWidgetReloadDetail = "共享快照写入失败，本次没有进入 Widget reload 判断。"
        markSharedSnapshotSyncFailure(error)
        recordEvent(.sharedDataWriteFailed, "Shared snapshot write failed: \(error.localizedDescription)")
    }

    private static func snapshotStoreFailureDetail(for error: AppGroupStoreError) -> String {
        if case .crossProcessWriteDetected(let observed, let actual) = error {
            return "另一个实例改动了共享快照：磁盘版本 \(actual) 与本轮来源版本 \(observed) 不一致，本轮写入已放弃以保护磁盘数据。"
        }
        return error.localizedDescription
    }

    private func markSharedSnapshotSyncFailure(_ error: AppGroupStoreError) {
        let message: String
        switch error {
        case .crossProcessWriteDetected:
            // 跨进程 CAS 拒绝不是 Widget 侧故障：另一个实例改动了共享快照，
            // 磁盘版本与本轮来源版本不一致，本轮写入被放弃以保护磁盘数据。
            message = "另一个实例已改动共享快照，本轮写入已放弃并保留磁盘数据；当前列表数据已保留。"
        default:
            message = "当前列表数据已保留，但 Widget 数据同步失败"
        }
        sharedSnapshotSyncFailureMessage = message
        if !warnings.contains(message) {
            warnings.append(message)
        }
        if !warnings.contains(error.localizedDescription) {
            warnings.append(error.localizedDescription)
        }
    }

    private func syncStoreInspection() {
        let inspection = AppGroupStore.inspect()
        appGroupAvailable = inspection.containerURL != nil
        diagnostics.appBundleIdentifier = inspection.appBundleIdentifier
        diagnostics.widgetBundleIdentifier = inspection.widgetBundleIdentifier
        diagnostics.appGroupIdentifier = inspection.appGroupIdentifier
        diagnostics.appGroupContainerPath = inspection.containerPath
        diagnostics.snapshotFilePath = inspection.snapshotPath
        diagnostics.appGroupAvailable = appGroupAvailable
        diagnostics.snapshotExists = inspection.snapshotExists
        diagnostics.snapshotReadable = inspection.snapshotReadable
        diagnostics.snapshotWritable = inspection.snapshotWritable
    }

    private func refreshWidgetReadableSnapshot() {
        switch AppGroupStore.read() {
        case .success(let snapshot):
            setWidgetReadableSnapshot(snapshot, readAt: Date())
        case .failure(.snapshotMissing):
            diagnostics.widgetSnapshot = nil
            diagnostics.widgetSnapshotReadAt = nil
            diagnostics.widgetSnapshotReadError = "Widget 可读快照不存在。请先执行一次 Rescan。"
        case .failure(let error):
            diagnostics.widgetSnapshot = nil
            diagnostics.widgetSnapshotReadAt = nil
            diagnostics.widgetSnapshotReadError = error.localizedDescription
        }
    }

    private func setWidgetReadableSnapshot(
        _ snapshot: AppGroupData,
        readAt: Date,
        canonicalizationScope: RepositoryIdentity.CanonicalizationScope = RepositoryIdentity.CanonicalizationScope()
    ) {
        diagnostics.widgetSnapshot = RepositoryIdentity.withCanonicalizationScopeSync(
            canonicalizationScope
        ) {
            RepositoryScope.filtering(
                snapshot,
                excluding: ignoredRepositoryPaths
            )
        }
        diagnostics.widgetSnapshotReadAt = readAt
        diagnostics.widgetSnapshotReadError = nil
    }

    private func validateConsistency(
        expected: AppGroupData,
        shared: AppGroupData?,
        widget: AppGroupData?,
        reason: String
    ) {
        var issues: [String] = []

        if !appGroupAvailable {
            issues.append("App Group is unavailable.")
        }
        if let sharedDataWriteError = diagnostics.sharedDataWriteError {
            issues.append(sharedDataWriteError)
        }

        guard let shared else {
            issues.append("Shared snapshot is unavailable.")
            diagnostics.validationIssues = issues
            recordEvent(.validationFailed, "Validation failed (\(reason)): \(issues.joined(separator: " "))")
            return
        }

        if shared != expected {
            issues.append("Main app snapshot differs from shared snapshot.")
        }

        if let widgetSnapshotReadError = diagnostics.widgetSnapshotReadError {
            issues.append(widgetSnapshotReadError)
        } else if let widget, widget != shared, widget != expected {
            issues.append("Widget-facing snapshot differs from shared snapshot.")
        } else if widget == nil {
            issues.append("Widget-facing snapshot is unavailable.")
        }

        if issues.isEmpty {
            diagnostics.validationIssues = []
            recordEvent(.validationPassed, "Validation passed (\(reason))")
        } else {
            diagnostics.validationIssues = issues
            recordEvent(.validationFailed, "Validation failed (\(reason)): \(issues.joined(separator: " "))")
        }

        diagnostics.nextSteps = suggestedNextSteps(from: issues)
    }

    private func recordEvent(_ kind: DiagnosticEvent.Kind, _ message: String) {
        let event = DiagnosticEvent(
            timestamp: DateFormatting.nowISO(),
            kind: kind,
            message: message
        )
        diagnosticEvents.append(event)
        if diagnosticEvents.count > 20 {
            diagnosticEvents = Array(diagnosticEvents.suffix(20))
        }
    }

    private func summarizeWarnings(_ warnings: [String], accessWarning: String?) -> [String] {
        var summarized: [String] = []
        var sawRootUnavailable = false

        for warning in warnings {
            if warning.hasPrefix("Scan root unavailable:") {
                sawRootUnavailable = true
                continue
            }
            if warning == GitRepositoryScanner.incompleteDiscoveryWarning {
                let message = "部分扫描目录暂时不可访问，仓库发现将在后续刷新中重试。"
                if !summarized.contains(message) {
                    summarized.append(message)
                }
                continue
            }
            summarized.append(warning)
        }

        if sawRootUnavailable, let accessWarning, !summarized.contains(accessWarning) {
            summarized.append(accessWarning)
        }

        return summarized
    }

    private func scanFailureMessage(
        for data: AppGroupData,
        scanRoots: (roots: [String], warning: String?),
        warnings: [String]
    ) -> String? {
        if scanRoots.roots.isEmpty {
            let hasConfiguredRoots =
                !scanLocationConfiguration.enabledBuiltInPaths.isEmpty
                || !scanLocationConfiguration.customDirectories.isEmpty
            if !hasConfiguredRoots {
                return nil
            }
            return scanRoots.warning ?? "刷新失败，无法访问扫描目录"
        }

        if data.repositories.isEmpty,
            GitRepositoryScanner.discoveryWasIncomplete(warnings)
        {
            return "部分扫描目录暂时不可访问，未能确认仓库范围"
        }

        if ScanSchedulerPolicy.allRepositoryDataUnavailable(data.repositories) {
            return "本轮未能读取任何仓库的当前 Git 状态"
        }

        return nil
    }

    private func persistRepositoryTrustFailure(
        _ message: String,
        fallbackSnapshot: AppGroupData? = nil
    ) {
        // Preserve the top-level generatedAt as the last successful scan time
        // while writing a new repository-level provenance state for Widget and
        // relaunch recovery. When no prior snapshot exists, keep the unknown
        // repositories from the failed attempt instead of dropping them.
        let previousSnapshot = lastResult
        // The scanner's fallback repository set is authoritative for scope:
        // it has already removed definitively deleted/moved/ignored paths and
        // retained only temporarily unavailable repositories. Fall back to the
        // previous set only for failures that happened before scanning began.
        let failureBasis = fallbackSnapshot ?? previousSnapshot
        let retained =
            failureBasis.repositories.isEmpty
            ? failureBasis
            : failureBasis.retainingLastSuccessfulRepositories(
                attemptedAt: DateFormatting.nowISO(),
                errorMessage: message
            )
        let previousHasRepositoryTrustState =
            !previousSnapshot.repositories.isEmpty
            || !(previousSnapshot.repositoryUnavailableSinceByPath?.isEmpty ?? true)
        let sortedRetained = AppGroupData(
            schemaVersion: retained.schemaVersion,
            generatedAt: previousHasRepositoryTrustState
                ? previousSnapshot.generatedAt
                : retained.generatedAt,
            writtenAt: previousHasRepositoryTrustState
                ? previousSnapshot.writtenAt
                : retained.writtenAt,
            lastSuccessfulRefreshAt: previousHasRepositoryTrustState
                ? previousSnapshot.lastSuccessfulRefreshAt
                : retained.lastSuccessfulRefreshAt,
            historySchemaVersion: retained.historySchemaVersion,
            historyRecordingEnabled: retained.historyRecordingEnabled,
            scanSummary: retained.scanSummary,
            repositories: RepositorySorter.sort(retained.repositories),
            recentActivityEvents: retained.recentActivityEvents,
            repositoryUnavailableSinceByPath: retained.repositoryUnavailableSinceByPath,
            storageRevision: retained.storageRevision,
            persistenceState: retained.persistenceState,
            pendingItemWidgetSummary: retained.pendingItemWidgetSummary,
            isRefreshing: retained.isRefreshing,
            discoveryWasIncomplete: retained.discoveryWasIncomplete,
            appVersion: retained.appVersion,
            storageFormatVersion: retained.storageFormatVersion
        )
        let pinnedRetained = applyPins(sortedRetained)
        lastResult = recordActivityEvents(
            previous: previousSnapshot,
            current: pinnedRetained,
            observedAt: pinnedRetained.repositories.first?.lastScannedAt ?? DateFormatting.nowISO()
        )
        syncSharedSnapshot(
            from: lastResult,
            previousSnapshot: previousSnapshot,
            reason: "scan-failure"
        )
    }

    private func failRefresh(
        _ message: String,
        persistRepositoryTrustFailure shouldPersistRepositoryTrustFailure: Bool = false
    ) {
        isScanning = false
        currentProgress = nil
        refreshPhase = .failure
        refreshFailureMessage = message
        diagnostics.lastRefreshCompletedAt = Date()
        warnings = [message]
        diagnostics.validationIssues = [message]
        diagnostics.nextSteps = suggestedNextSteps(from: [message])
        recordEvent(.scanFailed, message)
        if shouldPersistRepositoryTrustFailure {
            persistRepositoryTrustFailure(message)
        }
    }

    // MARK: - Power monitoring

    private func updatePowerState() {
        let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let isOnBattery = isRunningOnBattery()

        if isLowPower {
            powerState = "low-power"
        } else if isOnBattery {
            powerState = "battery"
        } else {
            powerState = "normal"
        }
    }

    private func startPowerMonitoring() {
        // Observe low-power mode changes
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateScanInterval()
            }
        }
    }

    private func startSleepWakeMonitoring() {
        let center = NSWorkspace.shared.notificationCenter

        workspaceSleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.suspendForSleep()
            }
        }

        workspaceWakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resumeAfterWake()
            }
        }

        workspaceSessionInactiveObserver = center.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.suspendAutomaticWorkForInactiveSession()
            }
        }

        workspaceSessionActiveObserver = center.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resumeAutomaticWorkForActiveSession()
            }
        }

        workspaceVolumeMountedObserver = center.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rootPath = (notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
            MainActor.assumeIsolated {
                self?.handleLifecycleRefresh(
                    .pathAvailabilityChanged(rootPath: rootPath, isAvailable: true)
                )
            }
        }

        workspaceVolumeUnmountedObserver = center.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rootPath = (notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
            MainActor.assumeIsolated {
                self?.handleLifecycleRefresh(
                    .pathAvailabilityChanged(rootPath: rootPath, isAvailable: false)
                )
            }
        }
    }

    private func startApplicationLifecycleMonitoring() {
        applicationDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleLifecycleRefresh(.applicationBecameActive)
            }
        }

        applicationTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdown()
            }
        }

        systemClockDidChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleLifecycleRefresh(.systemTimeChanged)
            }
        }

        systemTimeZoneDidChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleLifecycleRefresh(.systemTimeChanged)
            }
        }

        calendarDayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleLifecycleRefresh(.systemTimeChanged)
            }
        }
    }

    /// Handle memory pressure by evicting non-essential caches.
    /// This is called automatically on a memory warning and can also
    /// be triggered manually for testing.
    func handleMemoryPressure() {
        pendingItemStore.invalidateCache()
        pendingItemNotificationStore.invalidateCache()
        // Remove stale retry task entries (completed but not cleaned up)
        repositoryRetryTasks = repositoryRetryTasks.filter { _, task in !task.isCancelled }
        // Reset lazy-load flags so next access re-reads from disk instead
        // of keeping memory populated after eviction
        pendingItemsLoadingAttempted = false
        pendingItems = []
        pendingItemWidgetSummary = .empty()
        workspaceLoadingAttempted = false
        workspaces = []
    }

    private func startMemoryPressureMonitoring() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.critical, .warning, .normal],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleMemoryPressure()
            }
        }
        source.activate()
        memoryPressureSource = source
    }

    func suspendForSleep(now: Date = Date()) {
        guard !terminating, !workSuspended else { return }
        workSuspended = true
        lastSystemSleepAt = now
        backgroundTimer?.invalidate()
        backgroundTimer = nil

        let interruptedFullScan = refreshCoordinator.hasWork || isScanning || selfCheckTask != nil
        let interruptedRetry = !repositoryRetryTasks.isEmpty
        let interruptedDeferredRefresh = refreshDebounceTask != nil
        let interruptedForcedDiscovery =
            deferredScanRefresh?.forceRepositoryDiscovery == true
            || selfCheckTask != nil
            || refreshCoordinator.runningRequest?.forceRepositoryDiscovery == true
            || refreshCoordinator.nextRequest?.forceRepositoryDiscovery == true
        refreshDebounceTask?.cancel()
        refreshDebounceTask = nil
        deferredScanRefresh = nil
        cancelRepositoryRetries()

        if interruptedFullScan || interruptedRetry || interruptedDeferredRefresh {
            let signature = ScanSchedulerPolicy.scanRootsSignature(scanRoots().roots)
            refreshCoordinator.retainOnlyRecovery(
                signature: signature,
                forceRepositoryDiscovery: interruptedForcedDiscovery
            )
        } else {
            refreshCoordinator.discardScheduledAutomaticRequests()
        }

        if scanTask != nil {
            refreshCoordinator.markRunningCancelled()
            scanTask?.cancel()
        }
        selfCheckTask?.cancel()
    }

    func resumeAfterWake(now: Date = Date()) {
        guard !terminating, workSuspended else { return }
        workSuspended = false

        updatePowerState()
        handleLifecycleRefresh(.wake, now: now)
        lastSystemSleepAt = nil

        startNextCoalescedScanIfNeeded()
        drainPendingRepositoryRefreshes()
        scheduleNextTimer()
    }

    func suspendAutomaticWorkForInactiveSession() {
        guard !terminating, !sessionInactive else { return }
        sessionInactive = true
        backgroundTimer?.invalidate()
        backgroundTimer = nil

        refreshCoordinator.discardScheduledAutomaticRequests()
        guard refreshCoordinator.runningRequest?.isAutomatic == true else { return }

        if refreshCoordinator.nextRequest?.isAutomatic == false {
            // Preserve an explicit manual/configuration successor; it is safe
            // to drain while the login session is inactive.
            refreshCoordinator.markRunningCancelled()
        } else {
            let signature =
                refreshCoordinator.runningRequest?.signature
                ?? ScanSchedulerPolicy.scanRootsSignature(scanRoots().roots)
            refreshCoordinator.retainOnlyRecovery(
                signature: signature,
                forceRepositoryDiscovery: refreshCoordinator.runningRequest?.forceRepositoryDiscovery == true
            )
        }
        scanTask?.cancel()
    }

    func resumeAutomaticWorkForActiveSession() {
        guard !terminating, sessionInactive else { return }
        sessionInactive = false
        handleLifecycleRefresh(.applicationBecameActive)
        startNextCoalescedScanIfNeeded()
        drainPendingRepositoryRefreshes()
        scheduleNextTimer()
    }

    func shutdown() {
        guard !terminating else { return }
        terminating = true
        backgroundScanningEnabled = false
        workSuspended = true
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        refreshDebounceTask?.cancel()
        refreshDebounceTask = nil
        deferredScanRefresh = nil
        pendingRepositoryRefreshRequirements.removeAll()
        cancelRepositoryRetries()
        refreshCoordinator.markRunningCancelled()
        refreshCoordinator.cancelAll()
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        selfCheckGeneration &+= 1
        selfCheckTask?.cancel()
        selfCheckTask = nil
        workspaceAggregationGeneration &+= 1
        pendingItemEvaluationGeneration &+= 1
        workspaceSuggestionGeneration &+= 1
        invalidatePendingSnapshotSync()
        snapshotSyncTask?.cancel()
        snapshotSyncTask = nil
        repositoryRetryDrainGeneration &+= 1
        repositoryRetryDrainTask?.cancel()
        repositoryRetryDrainTask = nil
        resumeRepositoryRetryDrainWaiters()
        isScanning = false
        if refreshPhase == .refreshing {
            refreshPhase = .idle
            refreshFailureMessage = nil
        }
        removeLifecycleObservers()
    }

    private func removeLifecycleObservers() {
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
            self.powerStateObserver = nil
        }
        if let applicationTerminateObserver {
            NotificationCenter.default.removeObserver(applicationTerminateObserver)
            self.applicationTerminateObserver = nil
        }
        if let applicationDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(applicationDidBecomeActiveObserver)
            self.applicationDidBecomeActiveObserver = nil
        }
        if let systemClockDidChangeObserver {
            NotificationCenter.default.removeObserver(systemClockDidChangeObserver)
            self.systemClockDidChangeObserver = nil
        }
        if let systemTimeZoneDidChangeObserver {
            NotificationCenter.default.removeObserver(systemTimeZoneDidChangeObserver)
            self.systemTimeZoneDidChangeObserver = nil
        }
        if let calendarDayChangedObserver {
            NotificationCenter.default.removeObserver(calendarDayChangedObserver)
            self.calendarDayChangedObserver = nil
        }

        let center = NSWorkspace.shared.notificationCenter
        if let workspaceSleepObserver {
            center.removeObserver(workspaceSleepObserver)
            self.workspaceSleepObserver = nil
        }
        if let workspaceWakeObserver {
            center.removeObserver(workspaceWakeObserver)
            self.workspaceWakeObserver = nil
        }
        if let workspaceSessionInactiveObserver {
            center.removeObserver(workspaceSessionInactiveObserver)
            self.workspaceSessionInactiveObserver = nil
        }
        if let workspaceSessionActiveObserver {
            center.removeObserver(workspaceSessionActiveObserver)
            self.workspaceSessionActiveObserver = nil
        }
        if let workspaceVolumeMountedObserver {
            center.removeObserver(workspaceVolumeMountedObserver)
            self.workspaceVolumeMountedObserver = nil
        }
        if let workspaceVolumeUnmountedObserver {
            center.removeObserver(workspaceVolumeUnmountedObserver)
            self.workspaceVolumeUnmountedObserver = nil
        }
    }

    private func completeCurrentScanAndDrain() {
        _ = refreshCoordinator.completeCurrent()
        startNextCoalescedScanIfNeeded()
        drainPendingRepositoryRefreshes()
    }

    /// Check if the machine is running on battery via IOKit.
    private func isRunningOnBattery() -> Bool {
        // Use IOKit to read power source
        let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        guard let snapshot else { return false }
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [Any] ?? []
        for source in sources {
            if let info = IOPSGetPowerSourceDescription(snapshot, source as CFTypeRef)?
                .takeUnretainedValue() as? [String: Any]
            {
                if let type = info[kIOPSTypeKey] as? String,
                    type == kIOPSInternalBatteryType,
                    let powerSource = info[kIOPSPowerSourceStateKey] as? String,
                    powerSource == kIOPSBatteryPowerValue
                {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Pins

    private func applyPins(_ data: AppGroupData) -> AppGroupData {
        applyPins(data, using: RepositoryIdentity.CanonicalizationScope())
    }

    /// Apply ignore filtering, identity migration, pin state and ordering.
    ///
    /// `scope` is the canonical-path reuse map for this derivation. Callers
    /// that perform several derivations over one payload — the scan-completion
    /// sequence and every shared-snapshot sync sequence — pass one map to all
    /// of them, because those derivations ask about the same repository paths
    /// and a map per derivation only repeated the same filesystem resolution.
    /// Each map's lifetime is exactly the sequence that owns it.
    private func applyPins(
        _ data: AppGroupData,
        using scope: RepositoryIdentity.CanonicalizationScope
    ) -> AppGroupData {
        RepositoryIdentity.withCanonicalizationScopeSync(scope) {
            let scopedData = RepositoryScope.filtering(
                data,
                excluding: ignoredRepositoryPaths
            )
            let migration = RepositoryIdentityMigration.migrate(
                snapshot: scopedData,
                pinnedIDs: pinnedRepoIDs
            )
            if migration.pinnedIDs != pinnedRepoIDs {
                pinnedRepoIDs = migration.pinnedIDs
            }
            let pinnedIDs = migration.pinnedIDs
            var repos = migration.snapshot.repositories.map { repo -> RepositorySnapshot in
                var copy = repo
                copy.isPinned = pinnedIDs.contains(repo.id)
                return copy
            }
            repos = RepositorySorter.sort(repos)

            return AppGroupData(
                schemaVersion: migration.snapshot.schemaVersion,
                generatedAt: migration.snapshot.generatedAt,
                writtenAt: migration.snapshot.writtenAt,
                lastSuccessfulRefreshAt: migration.snapshot.lastSuccessfulRefreshAt,
                historySchemaVersion: migration.snapshot.historySchemaVersion,
                historyRecordingEnabled: migration.snapshot.historyRecordingEnabled,
                scanSummary: migration.snapshot.scanSummary,
                repositories: repos,
                recentActivityEvents: migration.snapshot.recentActivityEvents,
                repositoryUnavailableSinceByPath: migration.snapshot.repositoryUnavailableSinceByPath,
                storageRevision: migration.snapshot.storageRevision,
                persistenceState: migration.snapshot.persistenceState,
                pendingItemWidgetSummary: migration.snapshot.pendingItemWidgetSummary,
                isRefreshing: migration.snapshot.isRefreshing,
                discoveryWasIncomplete: migration.snapshot.discoveryWasIncomplete,
                appVersion: migration.snapshot.appVersion,
                storageFormatVersion: migration.snapshot.storageFormatVersion
            )
        }
    }

    func togglePin(repoID: String) {
        var current = pinnedRepoIDs
        if current.contains(repoID) {
            current.remove(repoID)
        } else {
            current.insert(repoID)
        }
        pinnedRepoIDs = current
        let updated = applyPins(lastResult)
        lastResult = updated
        syncSharedSnapshot(from: updated, reason: "pin toggle")
    }

    private func cleanupRemovedRepositoryPins(previous: AppGroupData, current: AppGroupData) {
        let removedIDs = Set(previous.repositories.map(\.id))
            .subtracting(current.repositories.map(\.id))
        guard !removedIDs.isEmpty else { return }
        var pins = pinnedRepoIDs
        pins.subtract(removedIDs)
        pinnedRepoIDs = pins
    }

    // MARK: - Ignored repositories

    func ignoreRepository(path: String) {
        let canonicalPath = RepositoryIdentity.canonicalPath(path)
        guard !canonicalPath.isEmpty,
            !ignoredRepositoryPaths.contains(canonicalPath)
        else { return }

        let previousSnapshot = lastResult
        ignoredRepositories = (ignoredRepositories + [IgnoredRepository(path: canonicalPath)])
            .sorted { $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending }
        persistIgnoredRepositories()

        var pins = pinnedRepoIDs
        pins.remove(RepositoryIdentity.id(for: canonicalPath))
        pinnedRepoIDs = pins
        lastDiscoveredRepositoryPaths = lastDiscoveredRepositoryPaths.filter {
            RepositoryIdentity.canonicalPath($0) != canonicalPath
        }

        let scoped = applyPins(lastResult)
        lastResult = recordActivityEvents(
            previous: previousSnapshot,
            current: scoped,
            observedAt: DateFormatting.nowISO()
        )
        syncSharedSnapshot(
            from: lastResult,
            previousSnapshot: previousSnapshot,
            reason: "repository ignored"
        )
        scanNow(forceRepositoryDiscovery: true, source: .configuration)
    }

    func restoreIgnoredRepository(path: String) {
        let canonicalPath = RepositoryIdentity.canonicalPath(path)
        let restored = ignoredRepositories.filter {
            RepositoryIdentity.canonicalPath($0.path) != canonicalPath
        }
        guard restored.count != ignoredRepositories.count else { return }

        ignoredRepositories = restored
        persistIgnoredRepositories()
        // A forced discovery walks the existing roots, so users never need to
        // re-add a scan directory when restoring a repository.
        scanNow(forceRepositoryDiscovery: true, source: .configuration)
    }

    private func loadIgnoredRepositories() {
        let defaults = AppGroupStore.defaults
        let archive: IgnoredRepositoryArchive
        if let data = defaults?.data(forKey: ignoredRepositoriesKey),
            let decoded = try? JSONDecoder().decode(IgnoredRepositoryArchive.self, from: data)
        {
            archive = decoded
        } else {
            archive = IgnoredRepositoryArchive(
                paths: defaults?.stringArray(forKey: legacyIgnoredRepositoryPathsKey) ?? []
            )
        }

        ignoredRepositories = archive.paths.map(IgnoredRepository.init(path:))
            .sorted { $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending }
        persistIgnoredRepositories()
        defaults?.removeObject(forKey: legacyIgnoredRepositoryPathsKey)
    }

    private func persistIgnoredRepositories() {
        let archive = IgnoredRepositoryArchive(paths: ignoredRepositories.map(\.path))
        guard let data = try? JSONEncoder().encode(archive) else { return }
        AppGroupStore.defaults?
            .set(data, forKey: ignoredRepositoriesKey)
    }

    // MARK: - Config persistence

    private func persistScanLocations() {
        guard let data = try? JSONEncoder().encode(scanLocationConfiguration) else { return }
        AppGroupStore.defaults?
            .set(data, forKey: scanLocationsKey)
    }

    private func loadConfig() {
        guard
            let data = AppGroupStore.defaults?
                .data(forKey: configKey),
            let decoded = try? JSONDecoder().decode(ScanConfig.self, from: data)
        else {
            configLoadedFromPersistence = false
            config = defaultScanConfig()
            return
        }
        configLoadedFromPersistence = true
        config = normalizeConfig(decoded)

        // Load last interval
        if let saved = AppGroupStore.defaults?
            .double(forKey: lastScanIntervalKey), saved >= 300
        {
            scanIntervalSeconds = saved
        }
    }

    private func loadScanDirectories() {
        if let data = AppGroupStore.defaults?.data(forKey: scanLocationsKey),
            let decoded = try? JSONDecoder().decode(ScanLocationConfiguration.self, from: data)
        {
            scanLocationConfiguration = ScanLocationConfiguration(
                enabledBuiltInPaths: Set(
                    decoded.enabledBuiltInPaths.map(ScanLocationProvider.normalizePersistedPath).filter(
                        ScanLocationProvider.isBuiltInPath)),
                customDirectories: sanitizeScanDirectories(decoded.customDirectories)
            )
            scanRootAccessWarning = scanRoots().warning
            return
        }
        let configuredBuiltIns = config.enabledBuiltInPaths
            .map(ScanLocationProvider.normalizePersistedPath)
        let customDirectories: [CustomScanDirectory]
        if let data = AppGroupStore.defaults?
            .data(forKey: scanDirectoriesKey),
            let decoded = try? JSONDecoder().decode([CustomScanDirectory].self, from: data)
        {
            let sanitized = sanitizeScanDirectories(decoded)
            let builtInPaths = Set(sanitized.map(\.path).filter(ScanLocationProvider.isBuiltInPath))
            customDirectories = sanitized.filter { !ScanLocationProvider.isBuiltInPath($0.path) }
            config.enabledBuiltInPaths = ScanSchedulerPolicy.migratedBuiltInPaths(
                configWasLoaded: configLoadedFromPersistence,
                configuredBuiltIns: Set(configuredBuiltIns),
                directoryBuiltIns: builtInPaths,
                defaultBuiltIns: ScanLocationProvider.builtInAbsoluteSet
            )
        } else {
            customDirectories = sanitizeScanDirectories(
                config.customPaths.map { CustomScanDirectory(path: $0, bookmarkData: nil) }
            )
            if !configLoadedFromPersistence && configuredBuiltIns.isEmpty && config.customPaths.isEmpty {
                config.enabledBuiltInPaths = ScanLocationProvider.builtInAbsoluteSet
            } else {
                config.enabledBuiltInPaths = Set(configuredBuiltIns)
            }
        }

        scanLocationConfiguration = ScanLocationConfiguration(
            enabledBuiltInPaths: config.enabledBuiltInPaths,
            customDirectories: customDirectories
        )
        scanRootAccessWarning = scanRoots().warning
        persistScanLocations()
    }

    // MARK: - Enabled toggles

    func isBuiltInEnabled(path: String) -> Bool {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        return scanLocationConfiguration.enabledBuiltInPaths.contains(normalized)
    }

    func toggleBuiltIn(path: String, enabled: Bool) {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        var updated = scanLocationConfiguration
        if enabled {
            updated.enabledBuiltInPaths.insert(normalized)
        } else {
            updated.enabledBuiltInPaths.remove(normalized)
        }
        guard updated != scanLocationConfiguration else { return }
        scanLocationConfiguration = updated
        persistScanLocations()
        scanRootAccessWarning = scanRoots().warning
        requestLocationRefresh()
    }

    @discardableResult
    func addCustomPath(_ path: String) -> Bool {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            scanRootAccessWarning = "请输入有效的扫描目录路径。"
            return false
        }

        let expanded = ScanLocationProvider.canonicalExistingFilePath(path)
        guard !ScanLocationProvider.isBuiltInPath(expanded) else {
            toggleBuiltIn(path: expanded, enabled: true)
            return true
        }
        guard !isAppContainerPath(expanded) else {
            scanRootAccessWarning = "不能把 DevPulse 自己的沙盒容器当作扫描目录，请选择真实的用户目录。"
            return false
        }
        guard isAccessibleScanRoot(expanded) else {
            scanRootAccessWarning = "所选路径不存在、不是文件夹或当前无法访问，请选择可访问的目录。"
            return false
        }
        if let existingIndex = scanLocationConfiguration.customDirectories.firstIndex(where: { $0.path == expanded }) {
            if scanLocationConfiguration.customDirectories[existingIndex].bookmarkData == nil,
                let refreshed = bookmarkData(for: URL(fileURLWithPath: expanded))
            {
                scanLocationConfiguration.customDirectories[existingIndex] = CustomScanDirectory(
                    id: scanLocationConfiguration.customDirectories[existingIndex].id,
                    path: expanded,
                    bookmarkData: refreshed
                )
                persistScanLocations()
                requestLocationRefresh()
            }
            scanRootAccessWarning = nil
            return true
        }

        let bookmarkData = bookmarkData(for: URL(fileURLWithPath: expanded))
        let provisionalEntry = CustomScanDirectory(path: expanded, bookmarkData: bookmarkData)
        let entry = CustomScanDirectory(
            path: ScanLocationProvider.canonicalExistingFilePath(resolvedURL(for: provisionalEntry)?.path ?? expanded),
            bookmarkData: bookmarkData
        )
        scanLocationConfiguration.customDirectories.append(entry)
        scanRootAccessWarning = nil
        persistScanLocations()
        requestLocationRefresh()
        return true
    }

    func removeCustomPath(_ path: String) {
        let normalized = ScanLocationProvider.canonicalExistingFilePath(path)
        scanLocationConfiguration.customDirectories.removeAll { $0.path == normalized }
        persistScanLocations()
        requestLocationRefresh()
    }

    private func requestLocationRefresh() {
        submitScanRequest(
            forceRepositoryDiscovery: true,
            source: .configuration,
            coalescingNanoseconds: Self.refreshCoalescingNanoseconds
        )
    }

    private func normalizeConfig(_ config: ScanConfig) -> ScanConfig {
        var normalized = config
        // Keep a configured custom path even while it is temporarily
        // inaccessible. Dropping it here makes a revoked permission or
        // unmounted volume impossible to recover from without re-adding it;
        // the scan-root resolver will surface the access warning and retry it
        // after the path becomes available again.
        var existingRoots: [String] = []
        var seenRoots = Set<String>()
        for rawPath in config.customPaths {
            let normalizedPath = ScanLocationProvider.normalizePersistedPath(rawPath)
            guard !normalizedPath.isEmpty,
                !isAppContainerPath(normalizedPath),
                !ScanLocationProvider.isBuiltInPath(normalizedPath),
                seenRoots.insert(normalizedPath).inserted
            else {
                continue
            }
            existingRoots.append(normalizedPath)
        }
        let enabledBuiltIns = config.enabledBuiltInPaths
            .map(ScanLocationProvider.normalizePersistedPath)
            .filter(ScanLocationProvider.isBuiltInPath)
        normalized.enabledBuiltInPaths = Set(enabledBuiltIns)
        normalized.customPaths = existingRoots
        return normalized
    }

    private func defaultScanConfig() -> ScanConfig {
        var defaultConfig = ScanConfig.default
        defaultConfig.enabledBuiltInPaths = ScanLocationProvider.builtInAbsoluteSet
        return defaultConfig
    }

    private func scanConfigForExecution() -> ScanConfig {
        var executionConfig = config
        executionConfig.enabledBuiltInPaths = scanLocationConfiguration.enabledBuiltInPaths
        executionConfig.customPaths = scanLocationConfiguration.customDirectories.map(\.path)
        return executionConfig
    }

    private func sanitizeScanDirectories(_ directories: [CustomScanDirectory]) -> [CustomScanDirectory] {
        var sanitized: [CustomScanDirectory] = []
        var inaccessibleCount = 0
        var containerCount = 0

        for directory in directories {
            let normalizedPath = ScanLocationProvider.canonicalExistingFilePath(
                resolvedURL(for: directory)?.path ?? directory.path)
            if isAppContainerPath(normalizedPath) {
                containerCount += 1
            } else {
                let accessible = isAccessibleScanRoot(normalizedPath)
                if !accessible { inaccessibleCount += 1 }
                let bookmarkData =
                    directory.bookmarkData
                    ?? (accessible ? bookmarkData(for: URL(fileURLWithPath: normalizedPath)) : nil)
                sanitized.append(
                    CustomScanDirectory(id: directory.id, path: normalizedPath, bookmarkData: bookmarkData))
            }
        }

        if containerCount > 0 {
            scanRootAccessWarning = "检测到旧的沙盒容器路径，已自动忽略。请确认扫描目录仍指向你的真实仓库根目录。"
        } else if inaccessibleCount > 0 {
            scanRootAccessWarning = "部分目录权限失效，请在 Settings 重新授权。"
        }

        return Array(Dictionary(grouping: sanitized, by: \.path).values.compactMap { $0.first })
            .sorted { $0.path < $1.path }
    }

    private func resolvedURL(for directory: CustomScanDirectory) -> URL? {
        if let bookmarkData = directory.bookmarkData {
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
            else {
                return nil
            }
            let resolvedPath = ScanLocationProvider.canonicalExistingFilePath(url.path)
            if stale || resolvedPath != RepositoryIdentity.canonicalPath(directory.path) {
                let refreshed = self.bookmarkData(for: url) ?? bookmarkData
                updateBookmark(
                    for: directory.path,
                    resolvedPath: resolvedPath,
                    with: refreshed
                )
            }
            return url
        }

        return FileManager.default.fileExists(atPath: directory.path) ? URL(fileURLWithPath: directory.path) : nil
    }

    private func isAccessibleScanRoot(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
            isDir.boolValue
        else {
            return false
        }
        return true
    }

    private func bookmarkData(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func updateBookmark(for path: String, resolvedPath: String, with data: Data) {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        guard let index = scanLocationConfiguration.customDirectories.firstIndex(where: { $0.path == normalized })
        else { return }
        scanLocationConfiguration.customDirectories[index] = CustomScanDirectory(
            id: scanLocationConfiguration.customDirectories[index].id,
            path: RepositoryIdentity.canonicalPath(resolvedPath),
            bookmarkData: data
        )
        scanLocationConfiguration.customDirectories = sanitizeScanDirectories(
            scanLocationConfiguration.customDirectories
        )
        persistScanLocations()
    }

    private func isAppContainerPath(_ path: String) -> Bool {
        ScanLocationProvider.isLikelySandboxContainerPath(path)
    }

    private var shouldRunImmediateStartupScan: Bool {
        if requiresStartupScopeRefresh { return true }
        guard refreshPhase != .failure, refreshPhase != .degraded else { return true }
        guard !lastResult.repositories.isEmpty else { return true }

        switch RefreshStatusFormatter.freshness(for: lastSuccessfulRefreshAt) {
        case .fresh:
            return false
        case .stale, .expired, .unknown:
            return true
        }
    }

    private var lastRepositoryDiscoveryAt: Date? {
        get {
            AppGroupStore.defaults?
                .object(forKey: lastRepositoryDiscoveryAtKey) as? Date
        }
        set {
            AppGroupStore.defaults?
                .set(newValue, forKey: lastRepositoryDiscoveryAtKey)
        }
    }

    private var lastDiscoveredRepositoryPaths: [String] {
        get {
            let defaults = AppGroupStore.defaults
            let raw = defaults?.stringArray(forKey: lastDiscoveredRepositoryPathsKey) ?? []
            // `ignoredRepositoryPaths` canonicalizes every ignored path against
            // the filesystem, so it is read once per access rather than once per
            // discovered path. Reading it inside the filter below made this
            // accessor cost O(discovered x ignored) path resolutions instead of
            // O(discovered + ignored).
            let ignored = ignoredRepositoryPaths
            let normalized = Array(Set(raw.map(RepositoryIdentity.canonicalPath)))
                .filter { !ignored.contains($0) }
                .sorted()
            if normalized != raw {
                defaults?.set(normalized, forKey: lastDiscoveredRepositoryPathsKey)
            }
            return normalized
        }
        set {
            let ignored = ignoredRepositoryPaths
            let normalized = Array(Set(newValue.map(RepositoryIdentity.canonicalPath)))
                .filter { !ignored.contains($0) }
                .sorted()
            AppGroupStore.defaults?
                .set(normalized, forKey: lastDiscoveredRepositoryPathsKey)
        }
    }

    private var lastRepositoryDiscoveryScanRootsSignature: String? {
        get {
            AppGroupStore.defaults?
                .string(forKey: lastRepositoryDiscoveryScanRootsKey)
        }
        set {
            AppGroupStore.defaults?
                .set(newValue, forKey: lastRepositoryDiscoveryScanRootsKey)
        }
    }

    private func suggestedNextSteps(from issues: [String]) -> [String] {
        if issues.isEmpty {
            if diagnostics.scanRoots.isEmpty {
                return ["在 Settings 添加至少一个真实的仓库根目录，然后执行 Rescan。"]
            }
            return ["当前链路看起来正常；如果 Widget 未立即变化，等待 macOS 刷新时间线或手动重新添加 Widget。"]
        }

        var steps: [String] = []

        if issues.contains(where: { $0.contains("沙盒容器路径") }) {
            steps.append("把扫描目录从 DevPulse 容器路径改回 `/Users/...` 下的真实目录。")
        }
        if issues.contains(where: { $0.contains("权限") || $0.contains("unavailable") }) {
            steps.append("在 Settings 重新选择扫描目录，确认目录可读且 App Group entitlement 生效。")
        }
        if issues.contains(where: { $0.contains("快照") || $0.contains("snapshot") }) {
            steps.append("先执行一次 Rescan，再检查 Diagnostics 里的 shared write、widget snapshot 和 reload requested。")
        }
        if issues.contains(where: { $0.contains("decode") || $0.contains("schema") }) {
            steps.append("删除损坏的共享快照后重新扫描，确认 App 与 Widget 使用同一份 schema。")
        }

        if steps.isEmpty {
            steps.append("根据 Diagnostics 的失败项重新执行一次 Rescan，并核对扫描目录、App Group 和共享快照文件路径。")
        }

        return steps
    }

    private func makeSelfCheckReport() -> ScanSelfCheckReport {
        ScanSelfCheckReport(
            success: refreshPhase == .success
                && diagnostics.validationIssues.isEmpty
                && diagnostics.sharedDataWriteError == nil
                && diagnostics.sharedDataReadError == nil
                && diagnostics.widgetSnapshotReadError == nil,
            refreshPhase: refreshPhase,
            snapshotStoreState: diagnostics.lastSnapshotStoreState,
            widgetReloadState: diagnostics.lastWidgetReloadState,
            generatedAt: diagnostics.lastGeneratedAt,
            writtenAt: diagnostics.lastWrittenAt,
            reloadRequestedAt: diagnostics.lastReloadRequestedAt,
            sharedReadError: diagnostics.sharedDataReadError,
            sharedWriteError: diagnostics.sharedDataWriteError,
            widgetSnapshotReadError: diagnostics.widgetSnapshotReadError,
            validationIssues: diagnostics.validationIssues,
            repositoryCount: lastResult.repositories.count,
            scanMetrics: lastScanMetrics
        )
    }
}
