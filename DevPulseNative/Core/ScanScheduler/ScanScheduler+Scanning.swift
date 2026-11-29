import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

extension ScanScheduler {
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

    func submitScanRequest(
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

    func startNextCoalescedScanIfNeeded() {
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
}
