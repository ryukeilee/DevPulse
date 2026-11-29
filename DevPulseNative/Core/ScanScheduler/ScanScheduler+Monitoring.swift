import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

extension ScanScheduler {
    // MARK: - Power monitoring

    func updatePowerState() {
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

    func startPowerMonitoring() {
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

    func startSleepWakeMonitoring() {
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

    func startApplicationLifecycleMonitoring() {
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

    func startMemoryPressureMonitoring() {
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

    func completeCurrentScanAndDrain() {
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
}
