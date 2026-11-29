import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

actor WidgetRecoveryManager {
    nonisolated let logger = Logger(
        subsystem: "local.devpulse.app",
        category: "WidgetRecoveryManager"
    )

    /// Minimum interval between forced widget timeline reloads.
    nonisolated static let minimumReloadInterval: TimeInterval = 60

    /// UserDefaults key to persist last forced reload timestamp across restarts.
    private static let lastReloadUserDefaultsKey = "DevPulseWidgetLastForcedReloadAt"

    private var lastForcedReloadAt: Date?

    init() {
        // Restore last reload timestamp from UserDefaults so the throttle
        // survives app restart, crash, or upgrade, preventing a burst of
        // redundant timeline reloads immediately after launch.
        if let saved = AppGroupStore.defaults?
            .object(forKey: Self.lastReloadUserDefaultsKey) as? Date
        {
            self.lastForcedReloadAt = saved
        }
    }

    /// Request a widget timeline reload with generation isolation.
    /// The reload is skipped if one was requested within `minimumReloadInterval`,
    /// unless `force` is true. The generation token is logged for diagnostic
    /// purposes and can be used by callers to correlate reload requests with
    /// scan generations.
    func requestTimelineReload(
        generation: GenerationIsolation.Token?,
        force: Bool = false,
        now: Date = Date()
    ) {
        if !force,
            let lastReload = lastForcedReloadAt,
            now.timeIntervalSince(lastReload) < Self.minimumReloadInterval
        {
            logger.debug(
                "Widget reload throttled (last: \(Int(Self.minimumReloadInterval - now.timeIntervalSince(lastReload)), privacy: .public)s ago)"
            )
            return
        }

        let genDesc = generation.map { "gen:\($0.generation) epoch:\($0.epoch)" } ?? "no-generation"
        logger.info("Widget timeline reload requested [\(genDesc)]")
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetIdentity.kind)
        #endif
        lastForcedReloadAt = now

        // Persist timestamp so throttle survives app restart/crash.
        AppGroupStore.defaults?
            .set(now, forKey: Self.lastReloadUserDefaultsKey)
    }

    /// Attempt to verify that the Widget can read the current snapshot.
    /// Returns a structured report of what the Widget would render.
    func verifyWidgetReadiness() async -> WidgetReadinessReport {
        guard let containerURL = SharedSnapshotLocation.containerURL else {
            return WidgetReadinessReport(
                canReadSnapshot: false,
                error: "App Group container unavailable"
            )
        }

        let store = SharedSnapshotStore(
            directoryURL: containerURL,
            fileName: SharedSnapshotLocation.fileName
        )
        let loadResult = store.load()

        switch loadResult {
        case .success(let read):
            return WidgetReadinessReport(
                canReadSnapshot: true,
                schemaVersion: read.snapshot.schemaVersion,
                storageRevision: read.snapshot.storageRevision,
                persistenceState: read.snapshot.persistenceState,
                source: String(describing: read.source),
                appVersion: read.snapshot.appVersion
            )
        case .failure(let error):
            return WidgetReadinessReport(
                canReadSnapshot: false,
                error: error.localizedDescription
            )
        }
    }
}

struct WidgetReadinessReport: Equatable, Sendable {
    let canReadSnapshot: Bool
    let schemaVersion: Int?
    let storageRevision: UInt64?
    let persistenceState: SharedSnapshotPersistenceState?
    let source: String?
    let appVersion: String?
    let error: String?

    init(
        canReadSnapshot: Bool,
        schemaVersion: Int? = nil,
        storageRevision: UInt64? = nil,
        persistenceState: SharedSnapshotPersistenceState? = nil,
        source: String? = nil,
        appVersion: String? = nil,
        error: String? = nil
    ) {
        self.canReadSnapshot = canReadSnapshot
        self.schemaVersion = schemaVersion
        self.storageRevision = storageRevision
        self.persistenceState = persistenceState
        self.source = source
        self.appVersion = appVersion
        self.error = error
    }
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Install/Upgrade Verifier (CLI)
// ══════════════════════════════════════════════════════════════════════

/// CLI-based install/upgrade verification tool.
///
/// Designed to be called from shell scripts (verify-install-upgrade.sh)
/// with structured output for automated verification.
///
/// Verification sequence:
///   1. App bundle structure and binary
///   2. Widget extension embedding
///   3. Info.plist consistency (bundle IDs, versions)
///   4. Entitlements consistency (App Group, sandbox)
///   5. Code signing status
///   6. pluginkit registration
///   7. Shared snapshot readability from App Group
///   8. Widget timeline load simulation (via WidgetRecoveryManager)
