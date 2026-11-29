import AppKit
import Darwin
import SwiftUI

@main
struct DevPulseApp: App {
    @NSApplicationDelegateAdaptor(StartupCommandDelegate.self) private var startupCommandDelegate
    @StateObject private var scheduler: ScanScheduler
    @StateObject private var launchAtLoginController: LaunchAtLoginController
    private let lifecycleCoordinator: LifecycleCoordinator

    init() {
        let startupCommand = AppCommand(arguments: ProcessInfo.processInfo.arguments)
        let eventStore =
            startupCommand == nil && !Self.isRunningTests
            ? ActivityEventStore.live()
            : nil
        let scheduler = ScanScheduler(
            commandMode: startupCommand != nil,
            activityEventStore: eventStore
        )
        let launchAtLoginController = LaunchAtLoginController()
        let coordinator = LifecycleCoordinator()

        if startupCommand == nil && !Self.isRunningTests {
            // Start lifecycle coordinator on a background task.
            // The `scheduler` reference is captured from the local
            // before it is wrapped in StateObject. After lifecycle
            // startup completes, trigger a lifecycle recovery scan
            // to pick up any snapshot issues found during self-heal.
            Task { @MainActor in
                await coordinator.performStartup()
                scheduler.handleLifecycleRefresh(.lifecycleRecovery)
            }
        }

        // Re-opening the running app (Dock icon, Finder double-click) has no
        // window to restore when the user closed it, so the delegate forwards
        // that event here. This keeps the launch-at-login status and the
        // lifecycle refresh path that the removed menu-bar item used to drive.
        StartupCommandDelegate.reopenHandler = {
            launchAtLoginController.refreshStatus()
            scheduler.handleLifecycleRefresh(.windowReopened)
        }

        _scheduler = StateObject(wrappedValue: scheduler)
        _launchAtLoginController = StateObject(wrappedValue: launchAtLoginController)
        lifecycleCoordinator = coordinator
    }

    var body: some Scene {
        // A regular window app: the window scene is the only UI, the Dock icon
        // is the entry point, and the app quits through the system app menu.
        WindowGroup {
            ContentView()
                .environmentObject(scheduler)
                .environmentObject(launchAtLoginController)
                // Replaces the old NSWindow.contentMinSize floor: the window can
                // still be resized down to roughly 600x480, never smaller.
                .frame(minWidth: 600, minHeight: 480)
        }
        .defaultSize(width: 720, height: 560)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
    }

    fileprivate static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

final class StartupCommandDelegate: NSObject, NSApplicationDelegate {
    /// Installed by `DevPulseApp.init()`: the delegate adaptor cannot receive
    /// initializer dependencies, and the reopen path needs the app's scheduler
    /// and launch-at-login controller.
    ///
    /// Main-actor isolated, matching `applicationShouldHandleReopen(_:hasVisibleWindows:)`
    /// (`NS_SWIFT_UI_ACTOR`), so the call site needs no `assumeIsolated`.
    @MainActor static var reopenHandler: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if DevPulseApp.isRunningTests {
            // A test host must not steal focus or add a second window to the
            // user's session while the suite runs.
            NSApp?.setActivationPolicy(.accessory)
        }

        // Recover any pending restore transaction from a previous crash
        let backupManager = BackupManager()
        let restoreManager = RestoreManager(backupManager: backupManager)
        restoreManager.recoverPendingTransaction(config: .default)

        guard let command = AppCommand(arguments: ProcessInfo.processInfo.arguments) else { return }

        Task { @MainActor in
            switch command {
            case .launchAtLogin(let launchAtLoginCommand):
                let controller = LaunchAtLoginController()
                print(controller.run(command: launchAtLoginCommand))
                fflush(stdout)
                Darwin.exit(EXIT_SUCCESS)
            case .selfCheck:
                let scheduler = ScanScheduler(activityEventStore: ActivityEventStore.live())
                let scanReport = await scheduler.runSelfCheck()

                // Run lifecycle self-heal and install verification
                let healRunner = SelfHealingRunner()
                let healReport = await healRunner.run()

                let installState = await LifecycleCoordinator.determineInstallState()
                let widgetReg = await LifecycleCoordinator.determineWidgetRegistrationState()

                var lines = [scanReport.renderedOutput]
                lines.append("lifecycle.install_state=\(installStateDescription(installState))")
                lines.append("lifecycle.widget_registration=\(widgetRegistrationDescription(widgetReg))")
                lines.append("lifecycle.self_heal=^\(healReport.allPassed ? "pass" : "fail")")
                lines.append("lifecycle.self_heal_checks=\(healReport.checks.count)")
                lines.append("lifecycle.self_heal_recovered=\(healReport.recoveredCount)")
                if let msg = healReport.userActionMessage {
                    lines.append("lifecycle.user_action=\(msg)")
                }
                if !healReport.allPassed {
                    for check in healReport.checks where !check.passed {
                        lines.append("lifecycle.failed_check.\(check.category.rawValue)=\(check.detail)")
                    }
                }

                let output = lines.joined(separator: "\n")
                print(output)
                fflush(stdout)
                Darwin.exit(healReport.allPassed && scanReport.success ? EXIT_SUCCESS : EXIT_FAILURE)
            }

            fflush(stdout)
        }
    }

    /// macOS asks the running app to re-open when the user clicks the Dock
    /// icon or double-clicks the bundle while no window is visible. Treat it as
    /// the old "Open DevPulse" menu-bar command: refresh the window state and
    /// request the `.windowReopened` lifecycle refresh.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        StartupCommandDelegate.reopenHandler?()
        return true
    }

    private func installStateDescription(_ state: InstallState) -> String {
        switch state {
        case .firstInstall: return "first_install"
        case .cleanReinstall(let version): return "reinstall_v\(version)"
        case .upgrade(let from, let to): return "upgrade_\(from)_to_\(to)"
        case .normalLaunch: return "normal"
        case .indeterminate(let reason): return "indeterminate_\(reason)"
        }
    }

    private func widgetRegistrationDescription(_ state: WidgetRegistrationState) -> String {
        switch state {
        case .embedded: return "embedded_only"
        case .registered: return "registered_only"
        case .active: return "active"
        case .missingExtension: return "missing_extension"
        case .notRegistered(let reason): return "not_registered_\(reason)"
        case .unknown: return "unknown"
        }
    }
}
