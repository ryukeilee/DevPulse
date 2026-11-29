import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

extension ScanScheduler {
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

    func scheduleNextTimer() {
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

    func updateScanInterval() {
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

    func hadChanges(before: AppGroupData, after: AppGroupData) -> Bool {
        ScanSchedulerPolicy.hasMeaningfulSnapshotChanges(
            previousSnapshot: before,
            nextSnapshot: after
        )
    }

    /// Background resolution deliberately does not refresh or persist bookmarks.
    nonisolated static func resolveScanRootsOffMain(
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

    func scanRoots() -> (roots: [String], warning: String?) {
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

    func restoreActivityEvents() {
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
    func recordHistoryFromSnapshot(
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

    func restorePersistedSnapshot() {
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

    /// 是否还有排队中或正在执行的共享快照写入。只有同步任务真正走到退出点才会
    /// 清除，因此它比采样诊断状态更能证明后台写入已经落地。
    var hasPendingSnapshotSync: Bool { completedSyncGeneration < syncTaskGeneration }

    func invalidatePendingSnapshotSync() {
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
    func discardSupersededRound(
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

    func syncSharedSnapshot(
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

    func syncStoreInspection() {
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

    func recordEvent(_ kind: DiagnosticEvent.Kind, _ message: String) {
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

    func summarizeWarnings(_ warnings: [String], accessWarning: String?) -> [String] {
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

    func scanFailureMessage(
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

    func persistRepositoryTrustFailure(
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

    func failRefresh(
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
}
