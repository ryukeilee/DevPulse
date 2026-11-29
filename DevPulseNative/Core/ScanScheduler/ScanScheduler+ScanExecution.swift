import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

extension ScanScheduler {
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

    func requestPathAvailabilityRefreshes(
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

    func drainPendingRepositoryRefreshes() {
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

    func pathRecoveryRequiresDiscovery(under rootPath: String?) -> Bool {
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

    func cancelRepositoryRetries() {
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

    func resumeRepositoryRetryDrainWaiters() {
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
}
