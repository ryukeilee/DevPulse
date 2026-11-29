import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

actor LifecycleCoordinator {
    nonisolated let logger = Logger(
        subsystem: "local.devpulse.app",
        category: "LifecycleCoordinator"
    )

    // MARK: - State

    private(set) var installState: InstallState = .indeterminate(reason: "not yet determined")
    private(set) var widgetRegistrationState: WidgetRegistrationState = .unknown
    private(set) var lastSelfHealReport: SelfHealingRunner.SelfHealReport?

    // Generation tracking
    private var generation: UInt64 = 0
    private var generationEpoch: UInt64 = 0

    /// Whether the coordinator has completed its startup sequence.
    private(set) var isReady = false

    /// Callback invoked after startup self-heal completes.
    var onReady: (@Sendable (LifecycleCoordinator) async -> Void)?

    // MARK: - Initialization

    // Widget recovery manager used for coordinated timeline reloads.
    private let widgetManager = WidgetRecoveryManager()

    /// Perform the full startup lifecycle.
    /// Must be called once at app launch, before any scanning or UI.
    func performStartup() async {
        let startedAt = ProcessInfo.processInfo.systemUptime
        logger.info("LifecycleCoordinator startup began")

        // Step 1: Determine install state.
        self.installState = await Self.determineInstallState()

        // Step 2: Run self-healing checks.
        let healRunner = SelfHealingRunner()
        let healReport = await healRunner.run()
        self.lastSelfHealReport = healReport

        // Step 3: Determine widget registration state.
        self.widgetRegistrationState = await Self.determineWidgetRegistrationState()

        // Step 4: Handle install-state specific actions.
        await self.handleInstallState(self.installState)

        // Step 5: Trigger widget timeline reload if self-heal recovered anything
        // or the install state indicates a lifecycle event occurred.
        let needsWidgetReload: Bool = {
            if healReport.recoveredCount > 0 { return true }
            if case .upgrade = self.installState { return true }
            if case .firstInstall = self.installState { return true }
            if self.widgetRegistrationState == .active { return true }
            return healReport.allPassed
        }()
        if needsWidgetReload || healReport.allPassed {
            let token = self.currentGeneration()
            await self.widgetManager.requestTimelineReload(
                generation: token,
                force: true
            )
            logger.info("Widget timeline reload triggered after startup")
        }

        // Step 6: Mark as ready.
        self.isReady = true
        let elapsed = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
        logger.info("LifecycleCoordinator startup completed in \(Int(elapsed))ms")

        // Step 7: Fire ready callback.
        if let onReady {
            await onReady(self)
        }
    }

    /// Access the shared widget recovery manager.
    nonisolated func widgetRecoveryManager() -> WidgetRecoveryManager {
        widgetManager
    }

    /// Advance the generation counter and return a new token.
    func nextGeneration() -> GenerationIsolation.Token {
        let old = generation
        generation &+= 1
        if old == UInt64.max {
            generationEpoch &+= 1
        }
        return GenerationIsolation.Token(
            generation: generation,
            epoch: generationEpoch
        )
    }

    /// Return a generation token for the current generation (no advance).
    func currentGeneration() -> GenerationIsolation.Token {
        GenerationIsolation.Token(
            generation: generation,
            epoch: generationEpoch
        )
    }

    // MARK: - Install State Determination

    /// Determine the install state by inspecting the App Group container
    /// and comparing the last-known app version with the current version.
    static func determineInstallState(
        fileManager: FileManager = .default,
        appGroupIdentifier: String = SharedSnapshotLocation.appGroupIdentifier,
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
    ) async -> InstallState {
        // Check if App Group container exists and has a snapshot.
        guard let containerURL = SharedSnapshotLocation.containerURL(forGroupIdentifier: appGroupIdentifier) else {
            return .firstInstall
        }

        let snapshotURL = containerURL.appendingPathComponent(SharedSnapshotLocation.fileName)
        guard fileManager.fileExists(atPath: snapshotURL.path) else {
            // No snapshot — could be first install or cleaned data.
            return .firstInstall
        }

        // Try to read version info from the snapshot.
        do {
            let data = try Data(contentsOf: snapshotURL, options: [.mappedIfSafe])
            let decoder = JSONDecoder()
            let header = try decoder.decode(SnapshotVersionHeader.self, from: data)
            let lastAppVersion = header.appVersion ?? "0.0.0"

            guard lastAppVersion != currentVersion else {
                return .normalLaunch
            }

            // Compare versions.
            let lastParts = lastAppVersion.split(separator: ".").compactMap { Int($0) }
            let currentParts = currentVersion.split(separator: ".").compactMap { Int($0) }

            let isUpgrade = Self.isVersionGreater(currentParts, than: lastParts)
            if isUpgrade {
                return .upgrade(fromVersion: lastAppVersion, toVersion: currentVersion)
            } else {
                return .cleanReinstall(marketingVersion: currentVersion)
            }
        } catch {
            // Cannot read header — assume indeterminate.
            return .indeterminate(reason: "cannot read snapshot version header: \(error.localizedDescription)")
        }
    }

    private static func isVersionGreater(
        _ lhs: [Int],
        than rhs: [Int]
    ) -> Bool {
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l > r { return true }
            if l < r { return false }
        }
        return false
    }

    // MARK: - Widget Registration State

    static func determineWidgetRegistrationState() async -> WidgetRegistrationState {
        // Check extension embedding.
        guard let appBundle = Bundle.main.bundlePath as NSString? else {
            return .unknown
        }
        let plugInsPath = appBundle.appendingPathComponent("Contents/PlugIns")
        let widgetExtensionPath = plugInsPath + "/DevPulseWidgetExtension.appex"
        var isDir: ObjCBool = false
        let extensionExists =
            FileManager.default.fileExists(
                atPath: widgetExtensionPath,
                isDirectory: &isDir
            ) && isDir.boolValue

        guard extensionExists else {
            return .missingExtension
        }

        // Check pluginkit registration.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-p", "com.apple.widgetkit-extension", "-i", "local.devpulse.app.widget"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if output.contains("local.devpulse.app.widget") {
                    return .active
                }
                return .notRegistered(reason: "pluginkit did not list the widget")
            }
        } catch {
            // pluginkit may be unavailable
        }

        return .notRegistered(reason: "pluginkit check failed")
    }

    // MARK: - Install State Actions

    private func handleInstallState(_ state: InstallState) async {
        switch state {
        case .firstInstall:
            logger.info("First install detected — no migration needed")
            // Create a minimal empty snapshot so the Widget can render
            // a first-launch state instead of showing a pure white placeholder.
            if let containerURL = SharedSnapshotLocation.containerURL {
                let store = SharedSnapshotStore(
                    directoryURL: containerURL,
                    fileName: SharedSnapshotLocation.fileName
                )
                let emptySnapshot = AppGroupData.empty()
                _ = store.commit(emptySnapshot)
                logger.info("Initial empty snapshot committed for first install")
            }

        case .cleanReinstall:
            logger.info("Clean reinstall detected — no migration needed")
            // Force widget reload so the Widget refreshes its placeholder.
            let token = self.currentGeneration()
            await self.widgetManager.requestTimelineReload(
                generation: token,
                force: true
            )

        case .upgrade(let fromVersion, let toVersion):
            logger.info("Upgrade detected: \(fromVersion) → \(toVersion)")
            // Ensure snapshot schema is up to date.
            // SharedSnapshotStore handles legacy migration automatically.
            // Force widget reload so the Widget picks up any format changes.
            let token = self.currentGeneration()
            await self.widgetManager.requestTimelineReload(
                generation: token,
                force: true
            )

        case .normalLaunch:
            logger.debug("Normal launch — no special action needed")

        case .indeterminate(let reason):
            logger.warning("Indeterminate install state: \(reason)")
            // Still attempt a widget reload to recover from uncertain state.
            let token = self.currentGeneration()
            await self.widgetManager.requestTimelineReload(
                generation: token,
                force: true
            )
        }
    }
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Widget Recovery Manager
// ══════════════════════════════════════════════════════════════════════

/// Manages Widget extension recovery operations and timeline reload.
///
/// All operations are bounded and run off the main thread.
