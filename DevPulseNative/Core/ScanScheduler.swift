import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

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
    @Published var sharedSnapshotSyncFailureMessage: String?
    @Published var gitAvailable: Bool = true
    @Published var appGroupAvailable: Bool = true
    @Published var warnings: [String] = []
    @Published var scanRootAccessWarning: String?
    @Published var scanLocationConfiguration = ScanLocationConfiguration(
        enabledBuiltInPaths: [],
        customDirectories: []
    )
    var scanDirectories: [CustomScanDirectory] { scanLocationConfiguration.customDirectories }
    @Published var diagnostics = DiagnosticsSnapshot()
    @Published var diagnosticEvents: [DiagnosticEvent] = []
    @Published var activityEvents: [ActivityEvent] = []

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
    var lastPersistedActivityEvents: [ActivityEvent]?
    let activityEventSaveQueue = ActivityEventSaveQueue()
    @Published var ignoredRepositories: [IgnoredRepository] = []
    @Published var retryingRepositoryIDs: Set<String> = []
    @Published var lastScanMetrics: ScanMetrics?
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
    @Published var currentProgress: RefreshProgress?
    @Published var workspaces: [Workspace] = []
    @Published var workspaceAggregations: [String: WorkspaceAggregation] = [:]
    @Published private(set) var workspaceSuggestionCandidates: [WorkspaceAutoSuggestCandidate] = []
    @Published var pendingItems: [PendingItem] = []
    @Published var pendingItemWidgetSummary: PendingItemWidgetSummary = .empty()
    @Published var pendingItemEvaluationDurationMs: Double = 0
    private let workspaceStore: WorkspaceStore
    let pendingItemStore: PendingItemStore
    let pendingItemNotificationStore: PendingItemNotificationStore

    var backgroundTimer: Timer?
    var consecutiveNoChanges = 0
    var backgroundScanningEnabled = false
    // Notification tokens are created, replaced, and normally removed on the
    // main actor. `deinit` is nonisolated in Swift 6, so these opaque,
    // non-Sendable handles need unsafe storage solely for final unregistering.
    nonisolated(unsafe) var powerStateObserver: NSObjectProtocol?
    nonisolated(unsafe) var workspaceSleepObserver: NSObjectProtocol?
    nonisolated(unsafe) var workspaceWakeObserver: NSObjectProtocol?
    nonisolated(unsafe) var workspaceSessionInactiveObserver: NSObjectProtocol?
    nonisolated(unsafe) var workspaceSessionActiveObserver: NSObjectProtocol?
    nonisolated(unsafe) var workspaceVolumeMountedObserver: NSObjectProtocol?
    nonisolated(unsafe) var workspaceVolumeUnmountedObserver: NSObjectProtocol?
    nonisolated(unsafe) var applicationDidBecomeActiveObserver: NSObjectProtocol?
    nonisolated(unsafe) var applicationTerminateObserver: NSObjectProtocol?
    nonisolated(unsafe) var systemClockDidChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) var systemTimeZoneDidChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) var calendarDayChangedObserver: NSObjectProtocol?
    nonisolated(unsafe) var memoryPressureSource: DispatchSourceMemoryPressure?
    var lastSystemSleepAt: Date?
    private var lastWakeScanSubmittedAt: Date?
    var lastWidgetReloadedAt: Date?
    private(set) var lastFreshnessRecalculationAt: Date?
    var refreshCoordinator = ScanRefreshCoordinator()
    var scanTask: Task<Void, Never>?
    var scanGeneration = 0
    var selfCheckTask: Task<ScanSelfCheckReport, Never>?
    var selfCheckGeneration = 0
    var refreshDebounceTask: Task<Void, Never>?
    var workspaceAggregationGeneration: UInt64 = 0
    var pendingItemEvaluationGeneration: UInt64 = 0
    var workspaceSuggestionGeneration: UInt64 = 0
    var deferredScanRefresh: DeferredScanRefresh?
    var workSuspended = false
    var sessionInactive = false
    var terminating = false
    let scanExecution: ScanExecution
    var repositoryRetryExecution: RepositoryRetryExecution
    var repositoryRetryTasks: [String: Task<Void, Never>] = [:]
    var pendingRepositoryRefreshRequirements: [String: Bool] = [:]
    var repositoryRetryGeneration = 0
    var repositoryRetryDrainTask: Task<Void, Never>?
    var repositoryRetryDrainGeneration = 0
    var repositoryRetryDrainWaiters: [CheckedContinuation<Void, Never>] = []
    /// Timeout in seconds for waiting on repository retry drain before
    /// proceeding with a new scan regardless.
    private static let repositoryRetryDrainTimeout: TimeInterval = 2.0
    /// Entry count above which recording history also trims the archive. The trim is
    /// part of the same save, so the round's returned archive view still matches disk.
    static let backgroundHistoryCompactionThreshold = 8000
    let activityEventStore: ActivityEventStore?
    let measurementObserver: RefreshMeasurementSink?
    let historyStore: RepositoryHistoryStore?
    var workspaceLoadingAttempted = false
    var pendingItemsLoadingAttempted = false
    var configLoadedFromPersistence = false
    var activityRepositoryIDMigrations: [String: String] = [:]
    var requiresStartupScopeRefresh = false

    /// Monotonic token for shared-snapshot writes. Writes are also chained by
    /// `snapshotSyncTask`, so a newer snapshot always observes completion of
    /// any older write before reading the current storage revision.
    var syncTaskGeneration: UInt64 = 0
    var snapshotSyncTask: Task<Void, Never>?
    /// 本实例已知自己写入成功的最高 `storageRevision`，即调度器自己的写入来源版本。
    /// 它只用于跨进程 CAS 的“本实例已提交到哪里”判断，因此绝不能超过磁盘上的
    /// 真实版本；任何成功写入都必须用 `max` 合入，不能直接覆盖。
    var lastCommittedStorageRevision: UInt64 = 0
    /// 冲突重基代：本实例把基线换成磁盘现状（重基）时推进。
    /// 排队中的写入若在重基之前就捕获了这一代，说明它的载荷来源版本早于重基后的
    /// 基线，必须直接放弃——否则会用一个重基前就过期的基线把刚采纳的外部内容
    /// 覆盖回去，重基本身也失去意义。
    var snapshotRebaseEpoch: UInt64 = 0
    /// 已完成（含被丢弃或被取代）的最高同步代。与 `syncTaskGeneration` 一起回答
    /// “还有没有排队中或正在执行的共享快照写入”。它只增不减。
    var completedSyncGeneration: UInt64 = 0

    // Config persistence
    let configKey = "scan_config_json"
    let scanDirectoriesKey = "scan_directories_json"
    let scanLocationsKey = "scan_locations_v1_json"
    private let pinnedKey = "pinned_repo_ids"
    let lastScanIntervalKey = "last_scan_interval"
    let lastRepositoryDiscoveryAtKey = "last_repository_discovery_at"
    let lastDiscoveredRepositoryPathsKey = "last_discovered_repository_paths"
    let lastRepositoryDiscoveryScanRootsKey = "last_repository_discovery_scan_roots"
    let ignoredRepositoriesKey = "ignored_repositories_v1_json"
    let legacyIgnoredRepositoryPathsKey = "ignored_repository_paths"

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
    func refreshWorkspaceAggregations() -> Task<WorkspaceAggregationRound, Never> {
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

    static let baseInterval: TimeInterval = 300  // 5 min
    static let extendedInterval1: TimeInterval = 600  // 10 min
    static let extendedInterval2: TimeInterval = 1200  // 20 min
    static let maxInterval: TimeInterval = 1800  // 30 min (AC power)
    static let batteryMaxInterval: TimeInterval = 3600  // 60 min (battery)
    static let lowPowerBaseInterval: TimeInterval = 900  // 15 min
    static let lowPowerMaxInterval: TimeInterval = 7200  // 120 min (low-power mode)
    static let noChangeThreshold1 = 3  // scans w/o change → 10 min
    static let noChangeThreshold2 = 8  // scans w/o change → 20 min
    static let noChangeThreshold3 = 15  // scans w/o change → maxInterval
    static let refreshCoalescingNanoseconds: UInt64 = 200_000_000
    /// Minimum interval between wake-triggered scan submissions.
    /// Prevents excessive full scans during rapid sleep/wake cycles.
    private static let minimumWakeScanInterval: TimeInterval = 15

    @Published var config: ScanConfig = .default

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

    var ignoredRepositoryPaths: Set<String> {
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
}
