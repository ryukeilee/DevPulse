import Foundation
import OSLog
import os.lock
#if canImport(WidgetKit)
    import WidgetKit
#endif

// MARK: - Refresh engine

/// Unified refresh engine that wraps the existing scanner with:
/// - Explicit pipeline stage progress (published for UI)
/// - Priority scheduling (fast/important repos first)
/// - Enhanced cancellation with generation isolation
/// - Per-stage diagnostics
///
/// Stages:
///   discovery → coreStatus → extendedInfo → merge → persistence → widgetSync
actor RefreshEngine {
    typealias GitCommandRunner =
        @Sendable (
            _ arguments: [String],
            _ workingDirectory: String,
            _ timeout: TimeInterval,
            _ outputLimit: Int,
            _ isCancelled: @escaping @Sendable () -> Bool
        ) -> ProcessRunResult

    // MARK: - Progress publisher

    private let progressContinuation: AsyncStream<RefreshProgress>.Continuation
    let progress: AsyncStream<RefreshProgress>

    // MARK: - Private state

    /// Current generation counter. Advanced atomically by `advanceGeneration()`.
    /// Captured as `GenerationIsolation.Token` at task-spawn time so stale
    /// tasks can be detected via `GenerationIsolation.isCurrent(token:...)`.
    private var generation: UInt64 = 0
    private var generationEpoch: UInt64 = 0
    private let cancelledLock = OSAllocatedUnfairLock(initialState: false)
    private var observationCollector = RefreshObservationCollector()
    private var _isCancelled: Bool {
        get { cancelledLock.withLock { $0 } }
        set { cancelledLock.withLock { $0 = newValue } }
    }
    private let logger = Logger(subsystem: "local.devpulse.app", category: "RefreshEngine")

    /// Optional observation-store override used by tests to count writes
    /// deterministically against a temporary file. `nil` (the default) keeps
    /// the production store resolution unchanged.
    private let observationStoreOverride: RefreshObservationStore?
    private let measurementObserver: RefreshMeasurementSink?

    init(
        observationStoreOverride: RefreshObservationStore? = nil,
        measurementObserver: RefreshMeasurementSink? = nil
    ) {
        self.observationStoreOverride = observationStoreOverride
        self.measurementObserver = measurementObserver
        var continuation: AsyncStream<RefreshProgress>.Continuation!
        progress = AsyncStream { continuation = $0 }
        progressContinuation = continuation
    }

    deinit {
        progressContinuation.finish()
    }

    /// Stage time budget fractions as a proportion of the overall scan timeout.
    static let stageBudgetFractions: [RefreshPipelineStage: Double] = [
        .discovery: 0.25,
        .coreStatus: 0.40,
        .extendedInfo: 0.20,
        .merge: 0.05,
        .persistence: 0.05,
        .widgetSync: 0.05,
    ]

    /// Return the budget fraction for a stage with a safe fallback.
    /// Logs a warning if the stage is missing (new stage without a budget entry).
    static func budgetFraction(for stage: RefreshPipelineStage) -> Double {
        guard let fraction = stageBudgetFractions[stage], fraction > 0 else {
            Logger(subsystem: "local.devpulse.app", category: "RefreshEngine")
                .warning("Stage \(String(describing: stage)) has no budget fraction; using fallback 0.05")
            return 0.05
        }
        return fraction
    }

    /// Cancel the current refresh. In-flight work completes cooperatively
    /// but the returned result will be marked as cancelled.
    func cancel() {
        cancelledLock.withLock { $0 = true }
        Task { await observationCollector.reset() }
    }

    nonisolated var isCancelled: Bool {
        cancelledLock.withLock { $0 }
    }

    /// Atomically advance the generation and reset the cancellation flag.
    /// Returns the new generation token using the unified `GenerationIsolation.Token`.
    private func advanceGeneration() -> GenerationIsolation.Token {
        let old = generation
        generation &+= 1
        if old == UInt64.max {
            // generation wrapped to 0 — advance epoch so no composite key
            // from a previous wrap-around can match the current identity.
            generationEpoch &+= 1
        }
        _isCancelled = false
        return GenerationIsolation.Token(generation: generation, epoch: generationEpoch)
    }

    // MARK: - Execute

    /// Run a full refresh with stage progress.
    /// Returns best-effort results even if cancelled or timed out.
    ///
    /// The refresh runs inside one `RepositoryIdentity` canonicalization scope:
    /// every `canonicalPath` result needed to identify a repository is computed
    /// once per distinct input for this refresh instead of once per call site.
    /// The scope lives exactly as long as this call — a later refresh (including
    /// one that observes a moved, replaced, pinned or ignored repository)
    /// resolves paths from scratch.
    func execute(
        config: ScanConfig,
        scanRoots: [String],
        knownRepositoryPaths: [String]? = nil,
        ignoredRepositoryPaths: Set<String> = [],
        forceRepositoryDiscovery: Bool,
        previousSnapshot: AppGroupData? = nil,
        source: ScanRefreshSource = .manual,
        gitCommandRunner: @escaping GitCommandRunner = GitRepositoryScanner.defaultGitCommandRunner
    ) async -> RefreshResult {
        await RepositoryIdentity.withRefreshCanonicalizationScope {
            await self.executeScoped(
                config: config,
                scanRoots: scanRoots,
                knownRepositoryPaths: knownRepositoryPaths,
                ignoredRepositoryPaths: ignoredRepositoryPaths,
                forceRepositoryDiscovery: forceRepositoryDiscovery,
                previousSnapshot: previousSnapshot,
                source: source,
                gitCommandRunner: gitCommandRunner
            )
        }
    }

    private func executeScoped(
        config: ScanConfig,
        scanRoots: [String],
        knownRepositoryPaths: [String]?,
        ignoredRepositoryPaths: Set<String>,
        forceRepositoryDiscovery: Bool,
        previousSnapshot: AppGroupData?,
        source: ScanRefreshSource,
        gitCommandRunner: @escaping GitCommandRunner
    ) async -> RefreshResult {
        await observationCollector.reset()
        await observationCollector.setSource(String(describing: source))
        let currentGeneration = advanceGeneration()
        let overallStart = ProcessInfo.processInfo.systemUptime
        let overallDeadline = overallStart + config.scanTimeout
        let isFastFirst = source == .manual || source == .configuration

        var warnings: [String] = []
        let discoveryMetrics = ScanMetricsCollector()

        // Wrap git command runner with FaultInjector if enabled
        let wrappedRunner: GitCommandRunner =
            FaultInjector.isEnabled
            ? FaultInjector.shared.wrappingRunner(gitCommandRunner, stage: "execute")
            : gitCommandRunner

        // ── Stage 1: Discovery ───────────────────────────────────────────
        let stage1Start = ProcessInfo.processInfo.systemUptime
        logger.debug("Stage .discovery starting")
        let stage1Budget = overallDeadline - stage1Start
        let stage1Slice = stage1Budget * Self.budgetFraction(for: .discovery)
        let stage1Deadline = stage1Start + stage1Slice
        let discoveryResult = await performDiscovery(
            config: config,
            scanRoots: scanRoots,
            knownRepositoryPaths: knownRepositoryPaths,
            ignoredRepositoryPaths: ignoredRepositoryPaths,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            previousSnapshot: previousSnapshot,
            overallDeadline: stage1Deadline,
            metrics: discoveryMetrics,
            gitCommandRunner: wrappedRunner,
            warnings: &warnings
        )
        let discoveryElapsed = ProcessInfo.processInfo.systemUptime - stage1Start
        let discoveryBudgetExhausted = discoveryElapsed > stage1Slice
        logger.debug(
            "Stage .discovery finished elapsed_ms=\(Int(discoveryElapsed * 1000)) exhausted=\(discoveryBudgetExhausted)"
        )

        publishProgress(
            stage: .discovery, total: discoveryResult.allPaths.count,
            completed: discoveryResult.readablePaths.count,
            elapsed: discoveryElapsed, finished: true, startedAt: overallStart)

        await recordStageSpan(stage: "discovery", duration: discoveryElapsed, callCount: 0) {
            ObservationSpan(
                label: "discovery", startedAt: stage1Start, duration: discoveryElapsed, callCount: 0, concurrentPeak: 0,
                timeoutCount: 0, cancellationCount: 0, cacheHitCount: 0, snapshotReuseCount: 0, mainThreadStallUs: 0,
                resourceDeltaCPU: 0, resourceDeltaMemoryMB: 0, resourceDeltaDiskWritesKB: 0)
        }

        guard !isInvalidated(token: currentGeneration) else {
            return buildCancelled(previous: previousSnapshot, discoveredPaths: discoveryResult.allPaths)
        }

        // ── Stage 2: Core status (git status, priority-ordered) ──────────
        let stage2Start = ProcessInfo.processInfo.systemUptime
        logger.debug("Stage .coreStatus starting")
        let stage2Budget = overallDeadline - stage2Start
        let stage2Slice = stage2Budget * Self.budgetFraction(for: .coreStatus)
        let stage2Deadline = stage2Start + stage2Slice
        // Index previous snapshots once per refresh. Every downstream stage
        // (priority ordering, status skip check, extended metadata reuse)
        // looks up this map, and building it runs canonicalPath — a
        // filesystem check — per previous repository, so the single
        // construction avoids repeated disk access for the same data.
        // The refresh-scoped reuse map collapses the remaining canonicalPath
        // calls in this refresh to one computation per distinct input.
        let previousByPath = indexPreviousSnapshots(previousSnapshot)
        let coreResult = await readCoreStatusPriorityBatched(
            paths: isFastFirst
                ? prioritizePaths(discoveryResult.readablePaths, previousByPath: previousByPath)
                : discoveryResult.readablePaths.map { PrioritizedRepository(path: $0) },
            config: config,
            previousSnapshot: previousSnapshot,
            previousByPath: previousByPath,
            workspaceKindsByPath: discoveryResult.workspaceKindsByPath,
            overallDeadline: stage2Deadline,
            generation: currentGeneration,
            gitCommandRunner: wrappedRunner,
            measurementObserver: measurementObserver,
            warnings: &warnings
        )
        let coreElapsed = ProcessInfo.processInfo.systemUptime - stage2Start
        let coreBudgetExhausted = coreElapsed > stage2Slice
        logger.debug(
            "Stage .coreStatus finished elapsed_ms=\(Int(coreElapsed * 1000)) exhausted=\(coreBudgetExhausted)")
        await recordStageSpan(stage: "coreStatus", duration: coreElapsed, callCount: coreResult.gitStatusCount) {
            ObservationSpan(
                label: "coreStatus", startedAt: stage2Start, duration: coreElapsed,
                callCount: coreResult.gitStatusCount, concurrentPeak: coreResult.peakConcurrency,
                timeoutCount: coreResult.gitTimeoutCount, cancellationCount: coreResult.gitCancelledCount,
                cacheHitCount: 0, snapshotReuseCount: 0, mainThreadStallUs: 0, resourceDeltaCPU: 0,
                resourceDeltaMemoryMB: 0, resourceDeltaDiskWritesKB: 0)
        }

        publishProgress(
            stage: .coreStatus, total: coreResult.total,
            completed: coreResult.completed, elapsed: coreElapsed,
            finished: true, startedAt: overallStart)

        guard !isInvalidated(token: currentGeneration) else {
            return buildPartialCancelled(
                discovery: discoveryResult,
                coreSnapshots: coreResult.snapshots,
                previous: previousSnapshot,
                warnings: &warnings
            )
        }

        // ── Stage 3: Extended info (git log for changed HEADs) ───────────
        let stage3Start = ProcessInfo.processInfo.systemUptime
        logger.debug("Stage .extendedInfo starting")
        let stage3Budget = overallDeadline - stage3Start
        let stage3Slice = stage3Budget * Self.budgetFraction(for: .extendedInfo)
        let stage3Deadline = stage3Start + stage3Slice
        let extendedResult = await readExtendedInfo(
            coreResult: coreResult,
            config: config,
            previousByPath: previousByPath,
            overallDeadline: stage3Deadline,
            generation: currentGeneration,
            gitCommandRunner: wrappedRunner,
            warnings: &warnings
        )
        let extendedElapsed = ProcessInfo.processInfo.systemUptime - stage3Start
        await recordStageSpan(stage: "extendedInfo", duration: extendedElapsed, callCount: extendedResult.completed) {
            ObservationSpan(
                label: "extendedInfo", startedAt: stage3Start, duration: extendedElapsed,
                callCount: extendedResult.completed, concurrentPeak: 0, timeoutCount: 0, cancellationCount: 0,
                cacheHitCount: 0, snapshotReuseCount: extendedResult.reusedMetadataCount, mainThreadStallUs: 0,
                resourceDeltaCPU: 0, resourceDeltaMemoryMB: 0, resourceDeltaDiskWritesKB: 0)
        }
        let extendedBudgetExhausted = extendedElapsed > stage3Slice
        logger.debug(
            "Stage .extendedInfo finished elapsed_ms=\(Int(extendedElapsed * 1000)) exhausted=\(extendedBudgetExhausted)"
        )

        publishProgress(
            stage: .extendedInfo, total: extendedResult.total,
            completed: extendedResult.completed, elapsed: extendedElapsed,
            finished: true, startedAt: overallStart)

        guard !isInvalidated(token: currentGeneration) else {
            return buildPartialCancelled(
                discovery: discoveryResult,
                coreSnapshots: extendedResult.snapshots.isEmpty
                    ? coreResult.snapshots
                    : extendedResult.snapshots,
                previous: previousSnapshot,
                warnings: &warnings
            )
        }

        // ── Stage 4: Merge ───────────────────────────────────────────────
        let stage4Start = ProcessInfo.processInfo.systemUptime
        logger.debug("Stage .merge starting")
        let stage4Budget = overallDeadline - stage4Start
        let stage4Slice = stage4Budget * Self.budgetFraction(for: .merge)
        let mergeResult = mergeResults(
            discovery: discoveryResult,
            coreSnapshots: extendedResult.snapshots.count > 0 ? extendedResult.snapshots : coreResult.snapshots,
            previousSnapshot: previousSnapshot
        )
        let mergeElapsed = ProcessInfo.processInfo.systemUptime - stage4Start
        let mergeBudgetExhausted = mergeElapsed > stage4Slice
        logger.debug("Stage .merge finished elapsed_ms=\(Int(mergeElapsed * 1000)) exhausted=\(mergeBudgetExhausted)")

        // NOTE: Sorting is deferred to ScanScheduler.applyPins() which
        // always re-sorts after pin resolution and ignored-repo filtering.
        // Performing the sort here would be wasted work since it is
        // immediately recomputed by the caller.
        let mergeSnapshots = mergeResult.snapshots
        let summary = ScanSummary.build(from: mergeSnapshots, totalRepositories: mergeSnapshots.count)
        let mergedData = AppGroupData(
            schemaVersion: RepositorySnapshotSchema.version,
            generatedAt: DateFormatting.nowISO(),
            writtenAt: nil,
            lastSuccessfulRefreshAt: previousSnapshot?.lastSuccessfulRefreshAt,
            historySchemaVersion: previousSnapshot?.historySchemaVersion,
            historyRecordingEnabled: previousSnapshot?.historyRecordingEnabled,
            scanSummary: summary,
            repositories: mergeSnapshots,
            repositoryUnavailableSinceByPath: mergeResult.unavailableSinceByPath.isEmpty
                ? nil : mergeResult.unavailableSinceByPath,
            storageRevision: previousSnapshot?.storageRevision ?? 0,
            persistenceState: .committed,
            pendingItemWidgetSummary: previousSnapshot?.pendingItemWidgetSummary,
            isRefreshing: false,
            discoveryWasIncomplete: previousSnapshot?.discoveryWasIncomplete,
            appVersion: previousSnapshot?.appVersion ?? RepositorySnapshotSchema.currentAppVersion,
            storageFormatVersion: previousSnapshot?.storageFormatVersion
                ?? RepositorySnapshotSchema.storageFormatVersion
        )
        let retainedPaths = Array(
            Set(
                mergeSnapshots.map { $0.path } + Array(mergeResult.unavailableSinceByPath.keys)
            )
        ).sorted()

        guard !isInvalidated(token: currentGeneration) else {
            return buildPartialCancelled(
                discovery: discoveryResult,
                coreSnapshots: mergeSnapshots,
                previous: previousSnapshot,
                warnings: &warnings
            )
        }

        publishProgress(
            stage: .merge, total: mergeSnapshots.count, completed: mergeSnapshots.count,
            elapsed: mergeElapsed, finished: true, startedAt: overallStart)

        // ── Stage 5: Persistence (preparation only) ───────────────────────
        // The snapshot is prepared here but NOT written to disk. Persistence
        // is exclusively handled by the caller (ScanScheduler.syncSharedSnapshot)
        // so that the storage revision observed by that call is never stale.
        // Writing in this stage creates a race: the isRefreshing write at scan
        // start increments the revision, then this stage's write increments it
        // again, making the caller's observedRevision stale and triggering a
        // false crossProcessWriteDetected failure.
        let stage5Start = ProcessInfo.processInfo.systemUptime
        logger.debug("Stage .persistence starting")
        let persistedData = mergedData.withWrittenAt(DateFormatting.nowISO())
        let persistElapsed = ProcessInfo.processInfo.systemUptime - stage5Start
        logger.debug("Stage .persistence finished elapsed_ms=\(Int(persistElapsed * 1000))")

        publishProgress(
            stage: .persistence, total: 1, completed: 1,
            elapsed: persistElapsed, finished: true, startedAt: overallStart)

        // ── Stage 6: Widget sync (deferred) ──────────────────────────────
        // Widget timeline reload is intentionally NOT performed here because
        // the snapshot has NOT been written to disk yet — this stage only
        // prepares the data. Calling reloadTimelines before persistence would
        // cause the Widget to read stale data from disk, and WidgetKit may
        // coalesce a subsequent reload, making the Widget miss the final
        // snapshot entirely.
        //
        // The caller (ScanScheduler.syncSharedSnapshot) handles the actual
        // write + reload in handleSyncSnapshotSuccess, which also calls
        // AppGroupStore.reloadWidgets(). Other non-scan triggers (pin toggle,
        // lifecycle events, manual refresh) go through the same path.
        let stage6Start = ProcessInfo.processInfo.systemUptime
        logger.debug("Stage .widgetSync (deferred): snapshot not yet persisted, reload handled by caller")
        let widgetElapsed = ProcessInfo.processInfo.systemUptime - stage6Start
        logger.debug("Stage .widgetSync finished elapsed_ms=\(Int(widgetElapsed * 1000))")
        // No widget reload was attempted (deferred to caller), so error is nil.
        let widgetReloadError: String? = nil

        publishProgress(
            stage: .widgetSync, total: 1, completed: 1,
            elapsed: widgetElapsed, finished: true, startedAt: overallStart)

        guard !isInvalidated(token: currentGeneration) else {
            return buildPartialCancelled(
                discovery: discoveryResult,
                coreSnapshots: mergeSnapshots,
                previous: previousSnapshot,
                warnings: &warnings
            )
        }

        let timedOut = ProcessInfo.processInfo.systemUptime >= overallDeadline
        if timedOut {
            warnings.append("刷新总时间预算已用尽，未完成仓库保留上次结果。")
        }

        // Finish the stream for direct consumers as well as the scheduler's
        // forwarding task. A refresh engine owns one stream for one execution;
        // leaving it open would make consumers wait forever after a successful
        // scan.
        progressContinuation.finish()

        let totalElapsed = ProcessInfo.processInfo.systemUptime - overallStart
        logSummary(
            totalElapsed: totalElapsed, discovery: discoveryResult,
            coreCount: coreResult.completed, warnings: warnings)

        let stageDurations: [RefreshPipelineStage: TimeInterval] = [
            .discovery: discoveryElapsed,
            .coreStatus: coreElapsed,
            .extendedInfo: extendedElapsed,
            .merge: mergeElapsed,
            .persistence: persistElapsed,
            .widgetSync: widgetElapsed,
        ]

        let timeBudgetExhaustedByStage: [RefreshPipelineStage: Bool] = [
            .discovery: discoveryBudgetExhausted,
            .coreStatus: coreBudgetExhausted,
            .extendedInfo: extendedBudgetExhausted,
            .merge: mergeBudgetExhausted,
        ]
        let diagnostics = Self.buildDiagnostics(
            from: RefreshResult(
                data: persistedData,
                warnings: warnings,
                discoveredRepositoryPaths: retainedPaths,
                stageDurations: stageDurations,
                isCancelled: false,
                timedOut: timedOut,
                diagnostics: RefreshDiagnostics(
                    overallElapsed: totalElapsed,
                    discoveryElapsed: discoveryElapsed,
                    coreStatusElapsed: coreElapsed,
                    extendedInfoElapsed: extendedElapsed,
                    mergeElapsed: mergeElapsed,
                    persistenceElapsed: persistElapsed,
                    widgetSyncElapsed: widgetElapsed,
                    totalGitCalls: coreResult.gitStatusCount + extendedResult.gitCommandCount
                        + discoveryMetrics.snapshot().gitCommandCount,
                    totalGitTimeouts: coreResult.gitTimeoutCount,
                    totalGitCancellations: coreResult.gitCancelledCount,
                    totalGitFailures: coreResult.gitFailureCount,
                    totalRepositoryCount: mergeSnapshots.count,
                    currentRepositoryCount: mergeSnapshots.filter { $0.resolvedDataSource == .current }.count,
                    reusedSnapshotCount: extendedResult.reusedMetadataCount,
                    snapshotReuseRatio: mergeSnapshots.count > 0
                        ? Double(extendedResult.reusedMetadataCount) / Double(mergeSnapshots.count) : 0,
                    peakGitConcurrency: coreResult.peakConcurrency,
                    cancelled: false,
                    timedOut: timedOut,
                    stageDiagnostics: []
                )
            ),
            overallElapsed: totalElapsed,
            overallTimedOut: timedOut,
            totalRepositoryCount: mergeSnapshots.count,
            currentRepositoryCount: mergeSnapshots.filter { $0.resolvedDataSource == .current }.count,
            reusedSnapshotCount: extendedResult.reusedMetadataCount,
            repositoryRetryCount: 0,
            coreMetrics: coreResult,
            extendedMetrics: extendedResult,
            discoveryGitCallCount: discoveryMetrics.snapshot().gitCommandCount,
            timeBudgetExhaustedByStage: timeBudgetExhaustedByStage,
            persistError: nil,
            widgetSyncError: widgetReloadError
        )

        // Collect and store observations
        // Merge, persistence, and widgetSync stages have no meaningful
        // per-span metrics (all-zero counters), so we skip recording
        // their individual ObservationSpan entries to reduce allocations.
        // Their durations are already tracked in RefreshDiagnostics.

        let obs = await observationCollector.snapshot()
        // Only persist the observation when meaningful git work was performed
        // or resource data was collected — skip for cancelled/no-op scans to
        // reduce unnecessary disk I/O.
        //
        // Deliberately unconditional otherwise: every append carries a new
        // runID/startedAt/overallElapsed, so the written bytes can never be
        // identical to the existing archive. Skipping such a round would drop
        // new diagnostic data (including idle-round steady-state cost), so no
        // content-equality skip is applied here.
        if obs.totalGitCalls > 0 || obs.totalCPU > 0 || obs.totalDiskWritesKB > 0 {
            let store = observationStoreOverride ?? RefreshObservationStore()
            store.append(obs)
        }

        return RefreshResult(
            data: persistedData,
            warnings: warnings,
            discoveredRepositoryPaths: retainedPaths,
            stageDurations: stageDurations,
            isCancelled: false,
            timedOut: timedOut,
            diagnostics: diagnostics
        )
    }

    // MARK: - Stage recording helper

    private func recordStageSpan(
        stage: String, duration: TimeInterval, callCount: Int, spanProvider: @Sendable () -> ObservationSpan
    ) async {
        let span = spanProvider()
        await observationCollector.recordStageSpan(stage: stage, span: span)
        await observationCollector.recordGitCall(count: callCount)
    }
}

// MARK: - Results

struct RefreshResult: Sendable {
    let data: AppGroupData
    let warnings: [String]
    let discoveredRepositoryPaths: [String]
    let stageDurations: [RefreshPipelineStage: TimeInterval]
    let isCancelled: Bool
    let timedOut: Bool
    let diagnostics: RefreshDiagnostics
}

struct DiscoveredRepositories: Sendable {
    let readablePaths: [String]
    let unavailablePaths: [String]
    let allPaths: [String]
    let workspaceKindsByPath: [String: RepositoryWorkspaceKind]
    let isComplete: Bool
}

struct CoreReadResult: Sendable {
    let snapshots: [RepositorySnapshot]  // in original path order
    /// Only paths whose current status explicitly reports an unborn branch.
    let unbornRepositoryPaths: Set<String>
    let completed: Int
    let total: Int
    let gitStatusCount: Int
    let gitTimeoutCount: Int
    let gitCancelledCount: Int
    let gitFailureCount: Int
    let peakConcurrency: Int
}

struct ExtendedReadResult: Sendable {
    let snapshots: [RepositorySnapshot]
    let completed: Int
    let total: Int
    let reusedMetadataCount: Int
    let gitCommandCount: Int
}

private final class GitInvocationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

// MARK: - Stage 1: Discovery

extension RefreshEngine {
    private func performDiscovery(
        config: ScanConfig,
        scanRoots: [String],
        knownRepositoryPaths: [String]?,
        ignoredRepositoryPaths: Set<String>,
        forceRepositoryDiscovery: Bool,
        previousSnapshot: AppGroupData?,
        overallDeadline: TimeInterval,
        metrics: ScanMetricsCollector,
        gitCommandRunner: @escaping GitCommandRunner,
        warnings: inout [String]
    ) async -> DiscoveredRepositories {
        let result = await GitRepositoryScanner.discoverOnly(
            config: config,
            scanRoots: scanRoots,
            knownRepositoryPaths: knownRepositoryPaths,
            ignoredRepositoryPaths: ignoredRepositoryPaths,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            previousSnapshot: previousSnapshot,
            overallDeadline: Date().addingTimeInterval(
                max(0, overallDeadline - ProcessInfo.processInfo.systemUptime)
            ),
            metrics: metrics,
            gitCommandRunner: gitCommandRunner
        )

        // Build workspace kinds map from the discovery result
        var workspaceKindsByPath = result.workspaceKindsByPath

        // Check for incomplete discovery
        let isComplete =
            !result.warnings.contains(GitRepositoryScanner.incompleteDiscoveryWarning)
            && !result.warnings.contains(GitRepositoryScanner.incompleteWorktreeDiscoveryWarning)

        warnings.append(contentsOf: result.warnings)

        return DiscoveredRepositories(
            readablePaths: result.readablePaths,
            unavailablePaths: result.unavailablePaths,
            allPaths: result.allPaths,
            workspaceKindsByPath: workspaceKindsByPath,
            isComplete: isComplete
        )
    }
}

// MARK: - Blocking Git execution

/// A blocking Git command must not occupy a Swift cooperative-executor thread
/// for the lifetime of the child process. `ProcessRunner` waits for the child
/// with a bounded poll loop, so running it inline in a task group worker kept
/// one cooperative thread busy per in-flight command; with the scan's
/// concurrency default above the core count, the executor then had no free
/// thread left to resume the engine's own actor work between commands.
///
/// Commands therefore run on a dedicated concurrent queue, and the task waits
/// for the result through a continuation. Task cancellation is forwarded into
/// the runner's cancellation closure, so a superseded refresh still stops its
/// Git processes with the same bounded latency as before.
private enum BlockingGitExecution {
    static let queue = DispatchQueue(
        label: "local.devpulse.app.RefreshEngine.git-execution",
        qos: .userInitiated,
        attributes: .concurrent
    )
}

/// Cancellation state shared between a task and the blocking call it offloaded.
private final class OffloadedCallCancellation: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        lock.withLock { $0 }
    }

    func cancel() {
        lock.withLock { $0 = true }
    }
}

// MARK: - Stage 2: Core status with priority batching

extension RefreshEngine {
    /// Run one blocking Git command off the cooperative executor. Shared by
    /// the core-status and extended-info stages.
    private func runGitCommandOffExecutor(
        _ arguments: [String],
        workingDirectory: String,
        timeout: TimeInterval,
        outputLimit: Int,
        isCancelled: @escaping @Sendable () -> Bool,
        gitCommandRunner: @escaping GitCommandRunner
    ) async -> ProcessRunResult {
        let cancellation = OffloadedCallCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ProcessRunResult, Never>) in
                BlockingGitExecution.queue.async {
                    let result = gitCommandRunner(arguments, workingDirectory, timeout, outputLimit) {
                        cancellation.isCancelled || isCancelled()
                    }
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func readCoreStatusPriorityBatched(
        paths: [PrioritizedRepository],
        config: ScanConfig,
        previousSnapshot: AppGroupData?,
        previousByPath: [String: RepositorySnapshot],
        workspaceKindsByPath: [String: RepositoryWorkspaceKind],
        overallDeadline: TimeInterval,
        generation: GenerationIsolation.Token,
        gitCommandRunner: @escaping GitCommandRunner,
        measurementObserver: RefreshMeasurementSink?,
        warnings: inout [String]
    ) async -> CoreReadResult {
        guard !paths.isEmpty else {
            return CoreReadResult(
                snapshots: [], unbornRepositoryPaths: [], completed: 0, total: 0,
                gitStatusCount: 0, gitTimeoutCount: 0,
                gitCancelledCount: 0, gitFailureCount: 0,
                peakConcurrency: 0)
        }

        let previousUnavailableSinceByPath = previousSnapshot?.repositoryUnavailableSinceByPath ?? [:]
        let concurrency = min(config.maxConcurrentGitOps, paths.count)
        // Index 0..<paths.count is a dense, known domain, so results are
        // addressed by slot instead of by dictionary key. One slot is filled
        // per completed repository; slots that never report stay empty and
        // are skipped during the ordered compaction below.
        var slots = [RepositorySnapshot?](repeating: nil, count: paths.count)
        var completedCount = 0
        var unbornRepositoryPaths: Set<String> = []
        var counters = (status: 0, timeout: 0, cancelled: 0, failed: 0, peak: 0)

        // Process in priority order but with bounded concurrency. Every
        // readable repository executes `git status`: working-tree edits do not
        // reliably update `.git/HEAD` or `.git/index`, so timestamp-based
        // shortcuts can silently reuse stale clean data.
        await withTaskGroup(of: (Int, ProcessReadResult?).self) { group in
            var nextIdx = 0
            var pendingCount = 0

            func submit() {
                guard nextIdx < paths.count else { return }
                let idx = nextIdx
                let entry = paths[idx]
                nextIdx += 1

                pendingCount += 1

                let statusGenNum = generation.generation
                let statusEpochNum = generation.epoch
                group.addTask { [tGen = statusGenNum, tEpoch = statusEpochNum] in
                    let tToken = GenerationIsolation.Token(generation: tGen, epoch: tEpoch)
                    let stale = await self.isInvalidated(token: tToken)
                    // Generation check: if the current scan has been
                    // superseded, don't start new work.
                    guard !Task.isCancelled, !stale else { return (idx, nil) }
                    let remaining = overallDeadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { return (idx, nil) }

                    let canonical = entry.path
                    let previous = previousByPath[canonical]
                    let unavailableSince = previousUnavailableSinceByPath[canonical]
                    let workspaceKind = workspaceKindsByPath[canonical] ?? previous?.workspaceKind
                    let timeout = min(config.gitCommandTimeout, max(0.5, remaining))

                    let gitStartedAt = ProcessInfo.processInfo.systemUptime
                    let result = await self.runGitCommandOffExecutor(
                        ["status", "--porcelain=v2", "--branch"],
                        workingDirectory: canonical,
                        timeout: timeout,
                        outputLimit: ProcessRunner.defaultOutputLimit,
                        isCancelled: { self.isCancelled || stale },
                        gitCommandRunner: gitCommandRunner
                    )
                    measurementObserver?.record(
                        name: "core_status_git_runner",
                        duration: ProcessInfo.processInfo.systemUptime - gitStartedAt,
                        calls: 1
                    )

                    return (
                        idx,
                        ProcessReadResult(
                            result: result,
                            path: canonical,
                            previous: previous,
                            unavailableSince: unavailableSince,
                            workspaceKind: workspaceKind
                        )
                    )
                }
            }

            for _ in 0..<min(concurrency, paths.count) { submit() }

            var yieldCounter = 0
            while let (idx, read) = await group.next() {
                pendingCount -= 1
                counters.peak = max(counters.peak, pendingCount + 1)
                defer { submit() }

                // Periodically yield to keep the UI responsive.
                yieldCounter += 1
                if yieldCounter % 8 == 0 {
                    await Task.yield()
                }

                // Cross-generation check: if the generation advanced while
                // we were awaiting, discard the result and stop.
                let invalidated = await self.isInvalidated(token: generation)
                guard !invalidated else {
                    group.cancelAll()
                    break
                }

                if let read {
                    switch read.result {
                    case .success(let output):
                        let snapshotBuildStartedAt = ProcessInfo.processInfo.systemUptime
                        let built = buildSnapshot(
                            output: output, read: read,
                            scannedAt: DateFormatting.nowISO())
                        measurementObserver?.record(
                            name: "core_status_snapshot_build",
                            duration: ProcessInfo.processInfo.systemUptime - snapshotBuildStartedAt,
                            calls: 1
                        )
                        slots[idx] = built.snapshot
                        completedCount += 1
                        if built.hasNoCommits { unbornRepositoryPaths.insert(read.path) }
                        counters.status += 1

                    case .timeout:
                        counters.timeout += 1
                        slots[idx] = buildFailedSnapshot(read: read, error: "读取超时")
                        completedCount += 1

                    case .cancelled:
                        counters.cancelled += 1
                        slots[idx] = buildFailedSnapshot(read: read, error: "扫描已取消")
                        completedCount += 1

                    case .nonZero, .launch, .unavailable, .outputLimit:
                        counters.failed += 1
                        slots[idx] = buildFailedSnapshot(read: read, error: "读取失败")
                        completedCount += 1
                    }
                }

                if isCancelled || Task.isCancelled || ProcessInfo.processInfo.systemUptime >= overallDeadline {
                    group.cancelAll()
                    break
                }
            }
        }

        // Produce the snapshots that reported back in original priority order.
        // Slots whose status task never started are left for the merge stage,
        // which restores the previous payload or an explainable placeholder.
        var orderedSnapshots: [RepositorySnapshot] = []
        orderedSnapshots.reserveCapacity(completedCount)
        for slot in slots {
            if let snapshot = slot {
                orderedSnapshots.append(snapshot)
            }
        }

        return CoreReadResult(
            snapshots: orderedSnapshots,
            unbornRepositoryPaths: unbornRepositoryPaths,
            completed: completedCount,
            total: paths.count,
            gitStatusCount: counters.status + counters.timeout + counters.failed,
            gitTimeoutCount: counters.timeout,
            gitCancelledCount: counters.cancelled,
            gitFailureCount: counters.failed,
            peakConcurrency: counters.peak
        )
    }

    private struct ProcessReadResult {
        let result: ProcessRunResult
        let path: String
        let previous: RepositorySnapshot?
        let unavailableSince: String?
        let workspaceKind: RepositoryWorkspaceKind?
    }

    private func buildSnapshot(
        output: String,
        read: ProcessReadResult,
        scannedAt: String
    ) -> (snapshot: RepositorySnapshot, hasNoCommits: Bool) {
        let name = (read.path as NSString).lastPathComponent
        let id = RepositoryIdentity.id(for: read.path)
        let branchMeta = GitStatusParser.parseBranchMetadata(output)
        let canReuseCommitMetadata =
            branchMeta.headOID != nil
            && branchMeta.headOID == read.previous?.lastCommitID
            && read.previous?.lastCommitMetadataAvailable == true
        let entries = GitStatusParser.parseStatusEntries(output)
        let summary = GitStatusParser.summarize(entries)
        let changedFiles = entries.map(\.path)
        let changedCount = summary.total
        let status: RepositoryStatus = changedCount > 0 ? .changed : .clean
        let risk = RiskHintEngine.assess(changedFiles: changedFiles)
        let preview = Array(changedFiles.prefix(5)).map { ($0 as NSString).lastPathComponent }
        let ahead = branchMeta.hasUpstream ? branchMeta.aheadCount : nil
        let behind = branchMeta.hasUpstream ? branchMeta.behindCount : nil
        let activityAt = computeActivity(
            previous: read.previous,
            currentStatus: status,
            currentBranch: branchMeta.branch,
            currentTotal: changedCount, scannedAt: scannedAt
        )

        let snapshot = RepositorySnapshot(
            id: id, name: name, path: read.path,
            workspaceKind: read.workspaceKind ?? read.previous?.workspaceKind,
            branch: branchMeta.branch, status: status,
            modifiedFileCount: summary.modified,
            addedFileCount: summary.added,
            deletedFileCount: summary.deleted,
            untrackedFileCount: summary.untracked,
            stagedFileCount: summary.staged,
            unstagedFileCount: summary.unstaged,
            conflictedFileCount: summary.conflicted,
            aheadCount: ahead, behindCount: behind,
            hasUpstream: branchMeta.hasUpstream,
            changedFileCount: changedCount,
            changedFilesPreview: preview, risk: risk.level,
            lastScannedAt: scannedAt,
            dataSource: .current, lastSuccessfulScanAt: scannedAt,
            lastChangedAt: canReuseCommitMetadata ? read.previous?.lastChangedAt : nil,
            lastCommitID: branchMeta.headOID,
            lastCommitSummary: canReuseCommitMetadata ? read.previous?.lastCommitSummary : nil,
            lastCommitMetadataAvailable: branchMeta.hasNoCommits || canReuseCommitMetadata,
            lastActivityAt: activityAt,
            errorMessage: nil,
            isPinned: read.previous?.isPinned ?? false
        )
        return (snapshot, branchMeta.hasNoCommits)
    }

    private func buildFailedSnapshot(read: ProcessReadResult, error: String) -> RepositorySnapshot {
        let path = RepositoryIdentity.canonicalPath(read.path)
        let prev = read.previous.map(RepositoryIdentity.normalize)
        let attemptedAt = DateFormatting.nowISO()
        if let prev {
            return prev.retainingLastSuccessfulData(
                attemptedAt: attemptedAt, errorMessage: error,
                unavailableSince: read.unavailableSince, workspaceKind: read.workspaceKind
            )
        }
        return RepositorySnapshot(
            id: RepositoryIdentity.id(for: path),
            name: (path as NSString).lastPathComponent, path: path,
            workspaceKind: read.workspaceKind, branch: "unknown",
            status: .error, modifiedFileCount: 0, addedFileCount: 0,
            deletedFileCount: 0, untrackedFileCount: 0,
            stagedFileCount: nil, unstagedFileCount: nil,
            conflictedFileCount: nil, aheadCount: nil, behindCount: nil,
            hasUpstream: nil, changedFileCount: 0,
            changedFilesPreview: [], risk: .low,
            lastScannedAt: attemptedAt, dataSource: .unknown,
            lastSuccessfulScanAt: nil, lastChangedAt: nil,
            lastCommitID: nil, lastCommitSummary: nil,
            lastCommitMetadataAvailable: false, lastActivityAt: nil,
            unavailableSince: read.unavailableSince ?? attemptedAt,
            errorMessage: error, isPinned: false
        )
    }

    private func computeActivity(
        previous: RepositorySnapshot?,
        currentStatus: RepositoryStatus,
        currentBranch: String,
        currentTotal: Int,
        scannedAt: String
    ) -> String? {
        guard let prev = previous else {
            return currentStatus == .changed ? scannedAt : nil
        }
        let changed =
            prev.branch != currentBranch
            || prev.changedFileCount != currentTotal
            || prev.status != currentStatus
        if changed { return scannedAt }
        return prev.lastActivityAt ?? prev.lastChangedAt
    }
}

// MARK: - Stage 3: Extended info

extension RefreshEngine {
    private func readExtendedInfo(
        coreResult: CoreReadResult,
        config: ScanConfig,
        previousByPath: [String: RepositorySnapshot],
        overallDeadline: TimeInterval,
        generation: GenerationIsolation.Token,
        gitCommandRunner: @escaping GitCommandRunner,
        warnings: inout [String]
    ) async -> ExtendedReadResult {
        guard !coreResult.snapshots.isEmpty else {
            return ExtendedReadResult(snapshots: [], completed: 0, total: 0, reusedMetadataCount: 0, gitCommandCount: 0)
        }

        let invocationCounter = GitInvocationCounter()
        let countedGitCommandRunner: GitCommandRunner = {
            arguments, workingDirectory, timeout, outputLimit, isCancelled in
            invocationCounter.increment()
            return gitCommandRunner(arguments, workingDirectory, timeout, outputLimit, isCancelled)
        }

        // Every repository keeps its original core-status index. A compact
        // array loses alignment whenever an earlier repository needs
        // `git log`; if that log task is then cancelled or misses its budget,
        // indexing the compact array would duplicate a later repository and
        // drop the unfinished one from the snapshot. The output array keeps
        // core-status order and is updated in place, so a repository that needs
        // `git log` is enriched at its own index and a log task that never
        // reports back keeps its own status snapshot. No index remapping, no
        // per-repository dictionary store/lookup, and no separate reassembly
        // pass over the whole batch.
        var orderedSnapshots = coreResult.snapshots
        var logCompleted = 0
        var needsLog: [(Int, RepositorySnapshot)] = []
        var reusedCount = 0

        for (idx, snapshot) in coreResult.snapshots.enumerated() {
            guard snapshot.resolvedDataSource == .current, snapshot.status != .error else {
                continue
            }

            // Status already proves there is no commit to read. Carry this
            // fact only within the current refresh; a later first commit must
            // still execute log, and an absent/malformed OID is not proof.
            if coreResult.unbornRepositoryPaths.contains(snapshot.path) {
                continue
            }

            let prev = previousByPath[snapshot.path]
            let headChanged = prev?.lastCommitID != snapshot.lastCommitID
            let canReuse =
                snapshot.lastCommitID != nil
                && prev?.lastCommitMetadataAvailable == true && !headChanged

            if canReuse, let prev {
                orderedSnapshots[idx] = snapshot.reusingCommitMetadata(from: prev)
                reusedCount += 1
            } else {
                needsLog.append((idx, snapshot))
            }
        }

        guard !needsLog.isEmpty else {
            return ExtendedReadResult(
                snapshots: orderedSnapshots, completed: orderedSnapshots.count,
                total: coreResult.snapshots.count, reusedMetadataCount: reusedCount,
                gitCommandCount: invocationCounter.value)
        }

        let concurrency = min(config.maxConcurrentGitOps, needsLog.count)

        await withTaskGroup(of: (Int, RepositorySnapshot?).self) { group in
            var nextIdx = 0

            func submit() {
                guard nextIdx < needsLog.count else { return }
                let (origIdx, snapshot) = needsLog[nextIdx]
                nextIdx += 1

                let logToken = GenerationIsolation.Token(generation: generation.generation, epoch: generation.epoch)
                group.addTask { [localToken = logToken] in
                    let isStale = await self.isInvalidated(token: localToken)
                    // Generation check before starting work
                    guard !Task.isCancelled, !isStale else { return (origIdx, nil) }
                    let remaining = overallDeadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { return (origIdx, nil) }
                    let timeout = min(config.gitCommandTimeout, max(0.5, remaining))

                    let logResult = await self.runGitCommandOffExecutor(
                        ["log", "-1", "--pretty=%H%x00%cI%x00%s"],
                        workingDirectory: snapshot.path,
                        timeout: timeout,
                        outputLimit: ProcessRunner.defaultOutputLimit,
                        isCancelled: { self.isCancelled || isStale },
                        gitCommandRunner: countedGitCommandRunner
                    )

                    guard !isStale else {
                        return (origIdx, nil)
                    }

                    guard case .success(let output) = logResult else {
                        return (origIdx, snapshot)  // keep status snapshot without log metadata
                    }

                    let parts =
                        output
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: "\0")
                    let commitID = parts.count > 0 ? parts[0] : nil
                    let committedAt = parts.count > 1 ? parts[1] : nil
                    let summary = parts.count > 2 ? parts[2] : nil

                    let enriched = RepositorySnapshot(
                        id: snapshot.id, name: snapshot.name, path: snapshot.path,
                        workspaceKind: snapshot.workspaceKind,
                        branch: snapshot.branch, status: snapshot.status,
                        modifiedFileCount: snapshot.modifiedFileCount,
                        addedFileCount: snapshot.addedFileCount,
                        deletedFileCount: snapshot.deletedFileCount,
                        untrackedFileCount: snapshot.untrackedFileCount,
                        stagedFileCount: snapshot.stagedFileCount,
                        unstagedFileCount: snapshot.unstagedFileCount,
                        conflictedFileCount: snapshot.conflictedFileCount,
                        aheadCount: snapshot.aheadCount, behindCount: snapshot.behindCount,
                        hasUpstream: snapshot.hasUpstream,
                        changedFileCount: snapshot.changedFileCount,
                        changedFilesPreview: snapshot.changedFilesPreview,
                        risk: snapshot.risk,
                        lastScannedAt: snapshot.lastScannedAt,
                        dataSource: .current, lastSuccessfulScanAt: snapshot.lastScannedAt,
                        lastChangedAt: committedAt ?? snapshot.lastChangedAt,
                        lastCommitID: commitID ?? snapshot.lastCommitID,
                        lastCommitSummary: summary ?? snapshot.lastCommitSummary,
                        lastCommitMetadataAvailable: commitID != nil,
                        lastActivityAt: snapshot.lastActivityAt,
                        errorMessage: snapshot.errorMessage,
                        isPinned: snapshot.isPinned
                    )
                    return (origIdx, enriched)
                }
            }

            for _ in 0..<min(concurrency, needsLog.count) { submit() }

            while let (origIdx, result) = await group.next() {
                defer { submit() }
                // Cross-generation check
                let invalidated2 = await self.isInvalidated(token: generation)
                guard !invalidated2 else {
                    group.cancelAll()
                    break
                }
                if let result {
                    orderedSnapshots[origIdx] = result
                    logCompleted += 1
                }
                if self.isCancelled || Task.isCancelled || ProcessInfo.processInfo.systemUptime >= overallDeadline {
                    group.cancelAll()
                    break
                }
            }
        }

        return ExtendedReadResult(
            snapshots: orderedSnapshots,
            completed: logCompleted,
            total: coreResult.snapshots.count,
            reusedMetadataCount: reusedCount,
            gitCommandCount: invocationCounter.value
        )
    }
}

// MARK: - Stage 4: Merge

extension RefreshEngine {
    private struct MergeOutput {
        let snapshots: [RepositorySnapshot]
        let unavailableSinceByPath: [String: String]
    }

    private func mergeResults(
        discovery: DiscoveredRepositories,
        coreSnapshots: [RepositorySnapshot],
        previousSnapshot: AppGroupData?
    ) -> MergeOutput {
        var byPath: [String: RepositorySnapshot] = [:]
        byPath.reserveCapacity(coreSnapshots.count)
        for rawSnapshot in coreSnapshots {
            let snapshot = RepositoryIdentity.normalize(rawSnapshot)
            let path = snapshot.path
            if let existing = byPath[path], existing.isPinned || snapshot.isPinned {
                var merged = existing
                merged.isPinned = true
                byPath[path] = merged
            } else {
                byPath[path] = snapshot
            }
        }

        // Indexed on first use. Only the two fallback loops below consult it,
        // and they are reached only for paths that produced no snapshot this
        // round, so a refresh where every readable repository returned status
        // never pays for it. Building the index eagerly canonicalized every
        // previous repository and re-normalized it, which derives a repository
        // ID (SHA-256 plus per-byte hex formatting) per entry.
        var previousByPath: [String: RepositorySnapshot]?
        func previousRepository(atCanonicalPath cpath: String) -> RepositorySnapshot? {
            if previousByPath == nil {
                var index: [String: RepositorySnapshot] = [:]
                for prev in previousSnapshot?.repositories ?? [] {
                    index[RepositoryIdentity.canonicalPath(prev.path)] = RepositoryIdentity.normalize(prev)
                }
                previousByPath = index
            }
            return previousByPath?[cpath]
        }

        let previousUnavailableSinceByPath = previousSnapshot?.repositoryUnavailableSinceByPath ?? [:]

        // Preserve every discovered readable path even when its status task did
        // not start before the stage budget expired. Known repositories retain
        // their last successful payload with explicit degraded provenance;
        // newly discovered ones receive an explainable unknown placeholder.
        for readablePath in discovery.readablePaths {
            let cpath = RepositoryIdentity.canonicalPath(readablePath)
            guard byPath[cpath] == nil else { continue }
            let previous = previousRepository(atCanonicalPath: cpath)
            byPath[cpath] = buildFailedSnapshot(
                read: ProcessReadResult(
                    result: .timeout,
                    path: cpath,
                    previous: previous,
                    unavailableSince: previousUnavailableSinceByPath[cpath],
                    workspaceKind: discovery.workspaceKindsByPath[cpath] ?? previous?.workspaceKind
                ),
                error: "本轮未完成扫描"
            )
        }

        // Add unavailable paths as failed while retaining the full previous
        // payload rather than replacing it with zeroed counts.
        for unavailablePath in discovery.unavailablePaths {
            let cpath = RepositoryIdentity.canonicalPath(unavailablePath)
            guard byPath[cpath] == nil else { continue }
            let previous = previousRepository(atCanonicalPath: cpath)
            byPath[cpath] = buildFailedSnapshot(
                read: ProcessReadResult(
                    result: .unavailable,
                    path: cpath,
                    previous: previous,
                    unavailableSince: previousUnavailableSinceByPath[cpath],
                    workspaceKind: discovery.workspaceKindsByPath[cpath] ?? previous?.workspaceKind
                ),
                error: "仓库暂时不可访问"
            )
        }

        var seen = Set<String>()
        var retained: [RepositorySnapshot] = []
        var unavailability: [String: String] = [:]

        for path in discovery.allPaths {
            let cpath = RepositoryIdentity.canonicalPath(path)
            guard seen.insert(cpath).inserted, let snap = byPath[cpath] else { continue }

            if snap.resolvedDataSource == .current && snap.status != .error {
                retained.append(snap)
                continue
            }

            if RepositoryRetentionPolicy.shouldRetain(snap) {
                let since =
                    snap.unavailableSince
                    ?? previousUnavailableSinceByPath[cpath]
                    ?? snap.lastScannedAt
                unavailability[cpath] = since
                retained.append(snap)
            }
            // When shouldRetain returns false the snapshot AND its
            // unavailableSince are dropped to prevent infinite tracking loops.
            // Previously-known repos are always retained — see
            // RepositoryRetentionPolicy.shouldRetain.
        }

        return MergeOutput(snapshots: retained, unavailableSinceByPath: unavailability)
    }
}

// MARK: - Helpers

extension RefreshEngine {
    private func prioritizePaths(
        _ paths: [String],
        previousByPath: [String: RepositorySnapshot]
    ) -> [PrioritizedRepository] {
        // Discovery paths are already canonicalized, and the caller's single
        // previousByPath index avoids re-normalizing every path (and the
        // accompanying filesystem checks) here.
        return paths.map { path in
            let prev = previousByPath[path]
            let priority = RepositoryRefreshPriority(previous: prev)
            return PrioritizedRepository(path: path, priority: priority, previousSnapshot: prev)
        }.sorted { $0.priority < $1.priority }
    }

    private func indexPreviousSnapshots(_ previous: AppGroupData?) -> [String: RepositorySnapshot] {
        var byPath: [String: RepositorySnapshot] = [:]
        for repo in previous?.repositories ?? [] {
            let canonical = RepositoryIdentity.canonicalPath(repo.path)
            if let existing = byPath[canonical] {
                var merged = existing
                merged.isPinned = existing.isPinned || repo.isPinned
                byPath[canonical] = merged
            } else {
                byPath[canonical] = repo
            }
        }
        return byPath
    }

    /// Check whether `token` still matches the current generation identity.
    /// Delegates to `GenerationIsolation.isCurrent` for the canonical comparison.
    private func isInvalidated(token: GenerationIsolation.Token) -> Bool {
        !GenerationIsolation.isCurrent(
            token: token,
            currentGeneration: generation,
            currentEpoch: generationEpoch
        ) || _isCancelled
    }

    private func publishProgress(
        stage: RefreshPipelineStage, total: Int,
        completed: Int, elapsed: TimeInterval,
        finished: Bool, startedAt: TimeInterval
    ) {
        let progress = RefreshStageProgress(
            stage: stage, completedItems: completed, totalItems: total,
            elapsed: elapsed, isFinished: finished
        )
        progressContinuation.yield(
            RefreshProgress(
                phases: [stage: progress],
                overallElapsed: ProcessInfo.processInfo.systemUptime - startedAt,
                isCancelled: _isCancelled,
                currentStage: finished ? nil : stage
            ))
    }

    private func buildCancelled(previous: AppGroupData?, discoveredPaths: [String]) -> RefreshResult {
        progressContinuation.finish()
        return RefreshResult(
            data: previous ?? .empty(),
            warnings: ["扫描已取消，保留上次结果"],
            discoveredRepositoryPaths: discoveredPaths,
            stageDurations: [:],
            isCancelled: true,
            timedOut: false,
            diagnostics: RefreshDiagnostics(
                overallElapsed: 0, discoveryElapsed: 0, coreStatusElapsed: 0,
                extendedInfoElapsed: 0, mergeElapsed: 0, persistenceElapsed: 0,
                widgetSyncElapsed: 0, totalGitCalls: 0, totalGitTimeouts: 0,
                totalGitCancellations: 0, totalGitFailures: 0,
                totalRepositoryCount: previous?.repositories.count ?? 0,
                currentRepositoryCount: 0, reusedSnapshotCount: 0,
                snapshotReuseRatio: 0, peakGitConcurrency: 0,
                cancelled: true, timedOut: false, stageDiagnostics: []
            )
        )
    }

    private func buildPartialCancelled(
        discovery: DiscoveredRepositories,
        coreSnapshots: [RepositorySnapshot],
        previous: AppGroupData?,
        warnings: inout [String]
    ) -> RefreshResult {
        progressContinuation.finish()
        warnings.append("刷新取消; 已完成的部分仓库使用当前数据，其余保留上次成功结果。")

        let prevByPath = indexPreviousSnapshots(previous)
        var merged = coreSnapshots
        var seenPaths = Set(merged.map { RepositoryIdentity.canonicalPath($0.path) })

        for path in discovery.allPaths {
            let cpath = RepositoryIdentity.canonicalPath(path)
            guard !seenPaths.contains(cpath), let prev = prevByPath[cpath] else { continue }
            merged.append(prev)
            seenPaths.insert(cpath)
        }

        let sorted = RepositorySorter.sort(merged)
        return RefreshResult(
            data: AppGroupData(
                schemaVersion: previous?.schemaVersion ?? RepositorySnapshotSchema.version,
                generatedAt: DateFormatting.nowISO(), writtenAt: nil,
                lastSuccessfulRefreshAt: previous?.lastSuccessfulRefreshAt,
                historySchemaVersion: previous?.historySchemaVersion,
                historyRecordingEnabled: previous?.historyRecordingEnabled,
                scanSummary: ScanSummary.build(from: sorted),
                repositories: sorted,
                repositoryUnavailableSinceByPath: previous?.repositoryUnavailableSinceByPath,
                storageRevision: previous?.storageRevision ?? 0,
                persistenceState: .committed,
                pendingItemWidgetSummary: previous?.pendingItemWidgetSummary,
                isRefreshing: false,
                discoveryWasIncomplete: previous?.discoveryWasIncomplete,
                appVersion: previous?.appVersion ?? RepositorySnapshotSchema.currentAppVersion,
                storageFormatVersion: previous?.storageFormatVersion ?? RepositorySnapshotSchema.storageFormatVersion
            ),
            warnings: warnings,
            discoveredRepositoryPaths: discovery.allPaths,
            stageDurations: [:],
            isCancelled: true,
            timedOut: false,
            diagnostics: RefreshDiagnostics(
                overallElapsed: 0, discoveryElapsed: 0, coreStatusElapsed: 0,
                extendedInfoElapsed: 0, mergeElapsed: 0, persistenceElapsed: 0,
                widgetSyncElapsed: 0, totalGitCalls: 0, totalGitTimeouts: 0,
                totalGitCancellations: 0, totalGitFailures: 0,
                totalRepositoryCount: sorted.count,
                currentRepositoryCount: sorted.filter { $0.resolvedDataSource == .current }.count,
                reusedSnapshotCount: 0, snapshotReuseRatio: 0, peakGitConcurrency: 0,
                cancelled: true, timedOut: false, stageDiagnostics: []
            )
        )
    }

    private func logSummary(
        totalElapsed: TimeInterval, discovery: DiscoveredRepositories,
        coreCount: Int, warnings: [String]
    ) {
        logger.info(
            """
                refresh_engine elapsed_ms=\(Int(totalElapsed*1000)) \
                repos=\(discovery.allPaths.count) core=\(coreCount) \
                warnings=\(warnings.count) cancelled=\(self._isCancelled)
            """)
    }
}

// MARK: - RepositorySnapshot helpers

private extension RepositorySnapshot {
    func reusingCommitMetadata(from previous: RepositorySnapshot) -> RepositorySnapshot {
        RepositorySnapshot(
            id: id, name: name, path: path, workspaceKind: workspaceKind,
            branch: branch, status: status,
            modifiedFileCount: modifiedFileCount, addedFileCount: addedFileCount,
            deletedFileCount: deletedFileCount, untrackedFileCount: untrackedFileCount,
            stagedFileCount: stagedFileCount, unstagedFileCount: unstagedFileCount,
            conflictedFileCount: conflictedFileCount,
            aheadCount: aheadCount, behindCount: behindCount,
            hasUpstream: hasUpstream,
            changedFileCount: changedFileCount,
            changedFilesPreview: changedFilesPreview,
            risk: risk,
            lastScannedAt: lastScannedAt,
            dataSource: .current,
            lastSuccessfulScanAt: lastScannedAt,
            lastChangedAt: previous.lastChangedAt,
            lastCommitID: lastCommitID,
            lastCommitSummary: previous.lastCommitSummary,
            lastCommitMetadataAvailable: previous.lastCommitMetadataAvailable,
            lastActivityAt: previous.lastActivityAt,
            errorMessage: errorMessage,
            isPinned: isPinned
        )
    }
}

// MARK: - Diagnostics builder

extension RefreshEngine {
    /// Build a full diagnostics report from a completed refresh execution.
    static func buildDiagnostics(
        from result: RefreshResult,
        overallElapsed: TimeInterval,
        overallTimedOut: Bool,
        totalRepositoryCount: Int,
        currentRepositoryCount: Int,
        reusedSnapshotCount: Int,
        repositoryRetryCount: Int,
        coreMetrics: CoreReadResult?,
        extendedMetrics: ExtendedReadResult?,
        discoveryGitCallCount: Int = 0,
        timeBudgetExhaustedByStage: [RefreshPipelineStage: Bool] = [:],
        persistError: String? = nil,
        widgetSyncError: String? = nil
    ) -> RefreshDiagnostics {
        let totalGitCalls = result.diagnostics.totalGitCalls
        let totalTimeouts = (coreMetrics?.gitTimeoutCount ?? 0)
        let totalCancellations = (coreMetrics?.gitCancelledCount ?? 0)
        let totalFailures = (coreMetrics?.gitFailureCount ?? 0)

        let stageDiagnostics = RefreshPipelineStage.allCases.map { stage in
            StageDiagnostics(
                stage: stage,
                elapsed: result.stageDurations[stage] ?? 0,
                gitCommandCount: stage == .discovery
                    ? discoveryGitCallCount
                    : stage == .coreStatus
                        ? (coreMetrics?.gitStatusCount ?? 0)
                        : stage == .extendedInfo ? (extendedMetrics?.gitCommandCount ?? 0) : 0,
                gitTimeoutCount: stage == .coreStatus ? (coreMetrics?.gitTimeoutCount ?? 0) : 0,
                gitCancellationCount: stage == .coreStatus ? (coreMetrics?.gitCancelledCount ?? 0) : 0,
                gitFailureCount: stage == .coreStatus ? (coreMetrics?.gitFailureCount ?? 0) : 0,
                repositoriesCompleted: stage == .coreStatus
                    ? (coreMetrics?.completed ?? 0)
                    : stage == .extendedInfo
                        ? (extendedMetrics?.completed ?? 0)
                        : stage == .merge ? totalRepositoryCount : 0,
                repositoriesSkipped: 0,
                snapshotReusedCount: stage == .extendedInfo ? (extendedMetrics?.reusedMetadataCount ?? 0) : 0,
                peakConcurrency: stage == .coreStatus ? (coreMetrics?.peakConcurrency ?? 0) : 0,
                cancelled: result.isCancelled && stage.rawValue < RefreshPipelineStage.merge.rawValue,
                timedOut: result.timedOut && stage.rawValue < RefreshPipelineStage.merge.rawValue,
                timeBudgetExhausted: timeBudgetExhaustedByStage[stage],
                persistenceError: stage == .persistence ? persistError : nil,
                widgetSyncError: stage == .widgetSync ? widgetSyncError : nil
            )
        }

        let snapshotReuseRatio =
            totalRepositoryCount > 0
            ? Double(reusedSnapshotCount) / Double(totalRepositoryCount)
            : 0

        return RefreshDiagnostics(
            overallElapsed: overallElapsed,
            discoveryElapsed: result.stageDurations[.discovery] ?? 0,
            coreStatusElapsed: result.stageDurations[.coreStatus] ?? 0,
            extendedInfoElapsed: result.stageDurations[.extendedInfo] ?? 0,
            mergeElapsed: result.stageDurations[.merge] ?? 0,
            persistenceElapsed: result.stageDurations[.persistence] ?? 0,
            widgetSyncElapsed: result.stageDurations[.widgetSync] ?? 0,
            totalGitCalls: totalGitCalls,
            totalGitTimeouts: totalTimeouts,
            totalGitCancellations: totalCancellations,
            totalGitFailures: totalFailures,
            totalRepositoryCount: totalRepositoryCount,
            currentRepositoryCount: currentRepositoryCount,
            reusedSnapshotCount: reusedSnapshotCount,
            snapshotReuseRatio: snapshotReuseRatio,
            peakGitConcurrency: coreMetrics?.peakConcurrency ?? 0,
            cancelled: result.isCancelled,
            timedOut: result.timedOut,
            stageDiagnostics: stageDiagnostics
        )
    }
}

// MARK: - Static discovery bridge on GitRepositoryScanner

extension GitRepositoryScanner {
    /// Re-expose the original scan function with a minimal interface for
    /// callers that need the full result tuple (data, warnings, paths).
    static func performFullScan(
        config: ScanConfig = .default,
        scanRoots: [String]? = nil,
        knownRepositoryPaths: [String]? = nil,
        ignoredRepositoryPaths: Set<String> = [],
        forceRepositoryDiscovery: Bool = false,
        previousSnapshot: AppGroupData? = nil
    ) async -> (data: AppGroupData, warnings: [String], discoveredRepositoryPaths: [String]) {
        await scan(
            config: config,
            scanRoots: scanRoots,
            knownRepositoryPaths: knownRepositoryPaths,
            ignoredRepositoryPaths: ignoredRepositoryPaths,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            previousSnapshot: previousSnapshot
        )
    }
}

// MARK: - Test helpers

extension RefreshEngine {
    /// Test helper: advance the generation token.
    /// Available only via `@testable import DevPulse`.
    func advanceGenerationForTesting() -> GenerationIsolation.Token {
        advanceGeneration()
    }

    /// Test helper: check generation invalidation.
    /// Available only via `@testable import DevPulse`.
    func isInvalidatedForTesting(token: GenerationIsolation.Token) -> Bool {
        isInvalidated(token: token)
    }
}
