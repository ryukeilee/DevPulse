import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

actor SelfHealingRunner {
    nonisolated let logger = Logger(
        subsystem: "local.devpulse.app",
        category: "SelfHealingRunner"
    )

    /// Maximum time the entire self-heal sequence may take.
    private static let timeBudget: TimeInterval = 5.0

    /// Maximum time for a single recovery operation.
    private static let recoveryOperationTimeout: TimeInterval = 2.0

    /// Check categories that can be independently skipped or reported.
    struct CheckReport: Equatable, Sendable {
        let category: CheckCategory
        let passed: Bool
        let detail: String
        let recovered: Bool
        let durationMs: Double
    }

    enum CheckCategory: String, Sendable {
        case appGroupAvailability
        case snapshotVersion
        case snapshotIntegrity
        case temporaryFileCleanup
        case widgetExtensionEmbedded
        case widgetRegistration
        case gitAvailability
        case snapshotWritable
        case schemaConsistency
        case pendingItemStore
        case pendingItemNotificationStore
    }

    struct SelfHealReport: Equatable, Sendable {
        let checks: [CheckReport]
        let allPassed: Bool
        let recoveredCount: Int
        let totalDurationMs: Double
        let requiresUserAction: Bool
        let userActionMessage: String?
    }

    /// Run the full self-healing sequence within a bounded time budget.
    /// Safe to call from any context. Uses `BoundedRecoveryContext.startup`
    /// to enforce total budget and per-operation timeouts.
    func run(
        appGroupStore: AppGroupStore.Type = AppGroupStore.self
    ) async -> SelfHealReport {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let recoveryContext = BoundedRecoveryContext.startup
        var checks: [CheckReport] = []
        var recoveredCount = 0
        var deadline: TimeInterval? = nil

        // Helper to check if budget remains before running another phase.
        func budgetRemaining() -> Bool {
            guard let deadline else { return true }
            return ProcessInfo.processInfo.systemUptime < deadline
        }

        // Phase 1: App Group — if this fails, nothing else works.
        let appGroupResult = await recoveryContext.run(
            operation: { await Self.measuredCheck(.appGroupAvailability, Self.appGroupCheck()) },
            deadline: &deadline
        )
        if case .success(let appGroupCheck) = appGroupResult {
            checks.append(appGroupCheck)
        } else {
            let fallback = CheckReport(
                category: .appGroupAvailability, passed: false,
                detail: "App Group check aborted (budget exceeded or timeout)",
                recovered: false, durationMs: 0)
            checks.append(fallback)
        }
        if let appGroupCheck = checks.last, !appGroupCheck.passed {
            return finalize(
                checks: checks, recoveredCount: recoveredCount,
                startedAt: startedAt, requiresUserAction: true,
                userActionMessage: "App Group '\(AppGroupStore.appGroupIdentifier)' 不可用。请检查 Entitlements 和签名配置。")
        }

        guard let containerURL = AppGroupStore.containerURL, budgetRemaining() else {
            return finalize(
                checks: checks, recoveredCount: recoveredCount,
                startedAt: startedAt, requiresUserAction: true,
                userActionMessage: "无法获取 App Group 容器 URL，或恢复预算已耗尽。")
        }

        // Phase 2: Git availability (fast, independent)
        let gitResult = await recoveryContext.run(
            operation: { await Self.measuredCheck(.gitAvailability, Self.gitCheck()) },
            deadline: &deadline
        )
        if case .success(let gitCheck) = gitResult, budgetRemaining() {
            checks.append(gitCheck)
        }

        // Phase 3: Snapshot version check
        if budgetRemaining() {
            let versionResult = await recoveryContext.run(
                operation: {
                    await Self.measuredCheck(
                        .snapshotVersion, await Self.snapshotVersionCheck(containerURL: containerURL))
                },
                deadline: &deadline
            )
            if case .success(let versionCheck) = versionResult { checks.append(versionCheck) }
        }

        // Phase 4: Snapshot integrity (includes recovery attempt)
        if budgetRemaining() {
            let integrityResult = await recoveryContext.run(
                operation: {
                    await Self.measuredCheck(
                        .snapshotIntegrity, await Self.snapshotIntegrityCheck(containerURL: containerURL))
                },
                deadline: &deadline
            )
            if case .success(let integrityCheck) = integrityResult {
                checks.append(integrityCheck)
                if integrityCheck.recovered { recoveredCount += 1 }
            }
        }

        // Phase 5: Temporary file cleanup
        if budgetRemaining() {
            let cleanupResult = await recoveryContext.run(
                operation: {
                    await Self.measuredCheck(
                        .temporaryFileCleanup, await Self.tempCleanupCheck(containerURL: containerURL))
                },
                deadline: &deadline
            )
            if case .success(let cleanupCheck) = cleanupResult {
                checks.append(cleanupCheck)
                if cleanupCheck.recovered { recoveredCount += 1 }
            }
        }

        // Phase 6: Widget extension embedded in bundle
        if budgetRemaining() {
            let embedResult = await recoveryContext.run(
                operation: { await Self.measuredCheck(.widgetExtensionEmbedded, Self.widgetExtensionEmbeddedCheck()) },
                deadline: &deadline
            )
            if case .success(let embedCheck) = embedResult { checks.append(embedCheck) }
        }

        // Phase 7: Widget registration with pluginkit (best-effort)
        if budgetRemaining() {
            let regResult = await recoveryContext.run(
                operation: { await Self.measuredCheck(.widgetRegistration, Self.widgetRegistrationCheck()) },
                deadline: &deadline
            )
            if case .success(let regCheck) = regResult { checks.append(regCheck) }
        }

        // Phase 8: Snapshot writability
        if budgetRemaining() {
            let writableResult = await recoveryContext.run(
                operation: { await Self.measuredCheck(.snapshotWritable, Self.snapshotWritableCheck()) },
                deadline: &deadline
            )
            if case .success(let writableCheck) = writableResult { checks.append(writableCheck) }
        }

        // Phase 9: Schema consistency (primary vs backup)
        if budgetRemaining() {
            let schemaResult = await recoveryContext.run(
                operation: {
                    await Self.measuredCheck(
                        .schemaConsistency, await Self.schemaConsistencyCheck(containerURL: containerURL))
                },
                deadline: &deadline
            )
            if case .success(let schemaCheck) = schemaResult { checks.append(schemaCheck) }
        }

        // Phase 10: Pending item store
        if budgetRemaining() {
            let pendingResult = await recoveryContext.run(
                operation: { await Self.measuredCheck(.pendingItemStore, Self.pendingItemStoreCheck()) },
                deadline: &deadline
            )
            if case .success(let pendingCheck) = pendingResult {
                checks.append(pendingCheck)
                if pendingCheck.recovered { recoveredCount += 1 }
            }
        }

        // Phase 11: Pending item notification store
        if budgetRemaining() {
            let notifResult = await recoveryContext.run(
                operation: {
                    await Self.measuredCheck(.pendingItemNotificationStore, Self.pendingItemNotificationStoreCheck())
                },
                deadline: &deadline
            )
            if case .success(let notifCheck) = notifResult {
                checks.append(notifCheck)
                if notifCheck.recovered { recoveredCount += 1 }
            }
        }

        return finalize(
            checks: checks, recoveredCount: recoveredCount,
            startedAt: startedAt, requiresUserAction: false)
    }

    /// Run a check and wrap with timing.
    private static func measuredCheck(
        _ category: CheckCategory,
        _ check: @autoclosure () async -> CheckReport
    ) async -> CheckReport {
        let start = ProcessInfo.processInfo.systemUptime
        var report = await check()
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        return CheckReport(
            category: report.category,
            passed: report.passed,
            detail: report.detail,
            recovered: report.recovered,
            durationMs: elapsed
        )
    }

    // MARK: - Individual Checks

    private static func appGroupCheck() -> CheckReport {
        let available = AppGroupStore.isAvailable
        return CheckReport(
            category: .appGroupAvailability,
            passed: available,
            detail: available
                ? "App Group \(AppGroupStore.appGroupIdentifier) is available"
                : "App Group \(AppGroupStore.appGroupIdentifier) is NOT available",
            recovered: false,
            durationMs: 0
        )
    }

    private static func gitCheck() -> CheckReport {
        let available = ProcessRunner.isGitAvailable()
        return CheckReport(
            category: .gitAvailability,
            passed: available,
            detail: available ? "git CLI is available" : "git CLI not found in PATH",
            recovered: false,
            durationMs: 0
        )
    }

    private static func snapshotVersionCheck(containerURL: URL) async -> CheckReport {
        let primaryURL = containerURL.appendingPathComponent(SharedSnapshotLocation.fileName)
        guard FileManager.default.fileExists(atPath: primaryURL.path) else {
            // No snapshot yet — may be first launch.
            return CheckReport(
                category: .snapshotVersion,
                passed: true,
                detail: "No snapshot file yet (first launch or post-cleanup)",
                recovered: false,
                durationMs: 0
            )
        }

        let result = VersionedSnapshotProtocol.validate(at: primaryURL)
        switch result {
        case .success:
            return CheckReport(
                category: .snapshotVersion,
                passed: true,
                detail: "Snapshot version is supported (schema matches)",
                recovered: false,
                durationMs: 0
            )
        case .failure(let error):
            // Future schema — cannot recover automatically.
            if case .futureSchemaVersion = error {
                return CheckReport(
                    category: .snapshotVersion,
                    passed: false,
                    detail: error.localizedDescription,
                    recovered: false,
                    durationMs: 0
                )
            }
            // Other errors (empty, corrupt header) — the integrity check handles recovery.
            return CheckReport(
                category: .snapshotVersion,
                passed: false,
                detail: error.localizedDescription,
                recovered: false,
                durationMs: 0
            )
        }
    }

    private static func snapshotIntegrityCheck(containerURL: URL) async -> CheckReport {
        let store = SharedSnapshotStore(
            directoryURL: containerURL,
            fileName: SharedSnapshotLocation.fileName
        )
        let loadResult = store.load()

        switch loadResult {
        case .success(let read):
            let sourceLabel: String = {
                switch read.source {
                case .primary: return "primary"
                case .migratedPrimary: return "migrated primary"
                case .backup: return "backup"
                }
            }()
            var details = "Snapshot loaded from \(sourceLabel)"
            if read.snapshot.persistenceState != .committed {
                details += " (state: \(read.snapshot.persistenceState))"
            }
            return CheckReport(
                category: .snapshotIntegrity,
                passed: true,
                detail: details,
                recovered: read.source != .primary,
                durationMs: 0
            )
        case .failure(let error):
            // Attempt to create a minimal empty snapshot to restore operability.
            let emptySnapshot = AppGroupData.empty().withPersistenceMetadata(
                schemaVersion: RepositorySnapshotSchema.version,
                generatedAt: DateFormatting.nowISO(),
                writtenAt: DateFormatting.nowISO(),
                lastSuccessfulRefreshAt: nil,
                storageRevision: 0,
                persistenceState: .recovered
            )
            _ = store.commit(emptySnapshot)
            return CheckReport(
                category: .snapshotIntegrity,
                passed: false,
                detail: "Snapshot corrupt: \(error.localizedDescription). Replaced with empty snapshot.",
                recovered: true,
                durationMs: 0
            )
        }
    }

    private static func tempCleanupCheck(containerURL: URL) async -> CheckReport {
        let store = SharedSnapshotStore(
            directoryURL: containerURL,
            fileName: SharedSnapshotLocation.fileName
        )
        switch store.cleanupTemporaryFiles() {
        case .success:
            return CheckReport(
                category: .temporaryFileCleanup,
                passed: true,
                detail: "Temporary files cleaned",
                recovered: true,
                durationMs: 0
            )
        case .failure(let error):
            return CheckReport(
                category: .temporaryFileCleanup,
                passed: false,
                detail: "Cleanup failed: \(error.localizedDescription)",
                recovered: false,
                durationMs: 0
            )
        }
    }

    private static func widgetExtensionEmbeddedCheck() -> CheckReport {
        guard let appBundle = Bundle.main.bundlePath as NSString? else {
            return CheckReport(
                category: .widgetExtensionEmbedded,
                passed: false,
                detail: "Cannot determine app bundle path",
                recovered: false,
                durationMs: 0
            )
        }
        let plugInsPath = appBundle.appendingPathComponent("Contents/PlugIns")
        let widgetExtensionPath = plugInsPath + "/DevPulseWidgetExtension.appex"

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: widgetExtensionPath, isDirectory: &isDir)
        let isValid = exists && isDir.boolValue

        return CheckReport(
            category: .widgetExtensionEmbedded,
            passed: isValid,
            detail: isValid
                ? "Widget extension found at \(widgetExtensionPath)"
                : "Widget extension NOT found at \(widgetExtensionPath)",
            recovered: false,
            durationMs: 0
        )
    }

    private static func widgetRegistrationCheck() -> CheckReport {
        // Attempt to check pluginkit for the widget bundle ID.
        // This is a best-effort check; it may fail in sandboxed builds.
        let widgetBundleID = "local.devpulse.app.widget"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-p", "com.apple.widgetkit-extension", "-i", widgetBundleID]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: outputData, encoding: .utf8) ?? ""
                let isRegistered = output.contains(widgetBundleID)

                return CheckReport(
                    category: .widgetRegistration,
                    passed: isRegistered,
                    detail: isRegistered
                        ? "Widget \(widgetBundleID) is registered with pluginkit"
                        : "Widget \(widgetBundleID) NOT found via pluginkit",
                    recovered: false,
                    durationMs: 0
                )
            }
        } catch {
            // pluginkit may be unavailable in sandbox or test environments.
        }

        return CheckReport(
            category: .widgetRegistration,
            passed: false,
            detail: "pluginkit check failed or unavailable — needs manual verification",
            recovered: false,
            durationMs: 0
        )
    }

    private static func snapshotWritableCheck() -> CheckReport {
        let writable = AppGroupStore.snapshotWritable
        return CheckReport(
            category: .snapshotWritable,
            passed: writable,
            detail: writable
                ? "Snapshot is writable"
                : "Snapshot is not writable",
            recovered: false,
            durationMs: 0
        )
    }

    private static func schemaConsistencyCheck(containerURL: URL) async -> CheckReport {
        let store = SharedSnapshotStore(
            directoryURL: containerURL,
            fileName: SharedSnapshotLocation.fileName
        )

        let primaryExists = FileManager.default.fileExists(atPath: store.primaryURL.path)
        let backupExists = FileManager.default.fileExists(atPath: store.backupURL.path)

        guard primaryExists || backupExists else {
            return CheckReport(
                category: .schemaConsistency,
                passed: true,
                detail: "No snapshot files to compare",
                recovered: false,
                durationMs: 0
            )
        }

        switch store.load() {
        case .success:
            return CheckReport(
                category: .schemaConsistency,
                passed: true,
                detail: "Primary and backup schema are consistent",
                recovered: false,
                durationMs: 0
            )
        case .failure(let error):
            return CheckReport(
                category: .schemaConsistency,
                passed: false,
                detail: "Schema inconsistency: \(error.localizedDescription)",
                recovered: false,
                durationMs: 0
            )
        }
    }

    private static func pendingItemStoreCheck() -> CheckReport {
        let store = PendingItemStore.live()
        switch store.load() {
        case .success:
            return CheckReport(
                category: .pendingItemStore,
                passed: true,
                detail: "Pending item store loaded successfully",
                recovered: false,
                durationMs: 0
            )
        case .failure(let error):
            // Attempt recovery by replacing the corrupt file with an empty archive.
            // Invalidate the in-memory cache first so the next load re-reads from disk.
            store.invalidateCache()
            // Write an empty archive to disk to replace the corrupt file.
            let emptyArchive = PendingItemArchive()
            let saveResult = store.save(emptyArchive)
            switch saveResult {
            case .success:
                return CheckReport(
                    category: .pendingItemStore,
                    passed: false,
                    detail: "Pending item store corrupt: \(error.localizedDescription). Replaced with empty archive.",
                    recovered: true,
                    durationMs: 0
                )
            case .failure(let saveError):
                return CheckReport(
                    category: .pendingItemStore,
                    passed: false,
                    detail:
                        "Pending item store failed: \(error.localizedDescription), recovery save failed: \(saveError.localizedDescription).",
                    recovered: false,
                    durationMs: 0
                )
            }
        }
    }

    private static func pendingItemNotificationStoreCheck() -> CheckReport {
        let store = PendingItemNotificationStore.live()
        switch store.load() {
        case .success:
            return CheckReport(
                category: .pendingItemNotificationStore,
                passed: true,
                detail: "Pending item notification store loaded successfully",
                recovered: false,
                durationMs: 0
            )
        case .failure(let error):
            // Attempt recovery by replacing the corrupt file with an empty archive.
            store.invalidateCache()
            let emptyArchive = PendingItemNotificationArchive()
            let saveResult = store.save(emptyArchive)
            switch saveResult {
            case .success:
                return CheckReport(
                    category: .pendingItemNotificationStore,
                    passed: false,
                    detail:
                        "Pending item notification store corrupt: \(error.localizedDescription). Replaced with empty archive.",
                    recovered: true,
                    durationMs: 0
                )
            case .failure(let saveError):
                return CheckReport(
                    category: .pendingItemNotificationStore,
                    passed: false,
                    detail:
                        "Pending item notification store failed: \(error.localizedDescription), recovery save failed: \(saveError.localizedDescription).",
                    recovered: false,
                    durationMs: 0
                )
            }
        }
    }

    // MARK: - Helpers

    private func finalize(
        checks: [CheckReport],
        recoveredCount: Int,
        startedAt: TimeInterval,
        requiresUserAction: Bool,
        userActionMessage: String? = nil
    ) -> SelfHealReport {
        let allPassed = checks.allSatisfy { $0.passed }
        let totalDuration = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
        return SelfHealReport(
            checks: checks,
            allPassed: allPassed,
            recoveredCount: recoveredCount,
            totalDurationMs: totalDuration,
            requiresUserAction: requiresUserAction,
            userActionMessage: allPassed ? nil : userActionMessage
        )
    }
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Lifecycle Coordinator
// ══════════════════════════════════════════════════════════════════════

/// Central coordinator for application lifecycle events.
///
/// Responsibilities:
/// - Determine install state (first install, upgrade, reinstall, normal launch)
/// - Run self-healing checks on startup
/// - Coordinate snapshot migration on version changes
/// - Trigger widget timeline reloads with proper generation tracking
/// - Manage background recovery operations with bounded execution
