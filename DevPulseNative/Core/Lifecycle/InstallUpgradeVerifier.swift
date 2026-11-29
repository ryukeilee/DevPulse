import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

enum InstallUpgradeVerifier {
    static let logger = Logger(
        subsystem: "local.devpulse.app",
        category: "InstallUpgradeVerifier"
    )

    struct VerificationReport: Equatable, Sendable {
        let checks: [VerificationCheck]
        let allPassed: Bool
        let totalDurationMs: Double

        var renderedOutput: String {
            var lines: [String] = [
                "verification.result=\(allPassed ? "pass" : "fail")",
                "verification.checks=\(checks.count)",
                "verification.passed=\(checks.filter(\.passed).count)",
                "verification.failed=\(checks.filter { !$0.passed }.count)",
            ]
            for check in checks {
                lines.append("check.\(check.name)=\(check.passed ? "pass" : "fail") detail=\"\(check.detail)\"")
            }
            return lines.joined(separator: "\n")
        }
    }

    struct VerificationCheck: Equatable, Sendable {
        let name: String
        let passed: Bool
        let detail: String
    }

    /// Run all verification checks.
    static func run(appPath: String = "/Applications/DevPulse.app") async -> VerificationReport {
        let startedAt = ProcessInfo.processInfo.systemUptime
        var checks: [VerificationCheck] = []

        // 1. App bundle structure
        checks.append(verifyAppBundleStructure(appPath: appPath))

        // 2. App binary
        checks.append(verifyAppBinary(appPath: appPath))

        // 3. Widget extension embedded
        checks.append(verifyWidgetExtensionEmbedded(appPath: appPath))

        // 4. Widget extension binary
        checks.append(verifyWidgetExtensionBinary(appPath: appPath))

        // 5. Info.plist fields
        checks.append(verifyInfoPlist(appPath: appPath))

        // 6. Widget Info.plist
        checks.append(verifyWidgetInfoPlist(appPath: appPath))

        // 7. Entitlements
        if let entitlementsCheck = await verifyEntitlements(appPath: appPath) {
            checks.append(entitlementsCheck)
        }

        // 8. Code signing (if applicable)
        checks.append(verifyCodeSigning(appPath: appPath))

        // 9. pluginkit registration (best-effort)
        checks.append(verifyPluginkitRegistration())

        // 10. Shared snapshot
        checks.append(verifySharedSnapshot())

        let allPassed = checks.allSatisfy(\.passed)
        let totalDuration = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
        return VerificationReport(checks: checks, allPassed: allPassed, totalDurationMs: totalDuration)
    }

    // MARK: - Individual Checks

    static func verifyAppBundleStructure(appPath: String) -> VerificationCheck {
        let isDir = FileManager.default.fileExists(atPath: appPath)
        return VerificationCheck(
            name: "appBundle",
            passed: isDir,
            detail: isDir ? "App bundle exists at \(appPath)" : "App bundle NOT found at \(appPath)"
        )
    }

    static func verifyAppBinary(appPath: String) -> VerificationCheck {
        let binaryPath = "\(appPath)/Contents/MacOS/DevPulse"
        let isFile = FileManager.default.isExecutableFile(atPath: binaryPath)
        return VerificationCheck(
            name: "appBinary",
            passed: isFile,
            detail: isFile ? "App executable exists" : "App executable NOT found or not executable"
        )
    }

    static func verifyWidgetExtensionEmbedded(appPath: String) -> VerificationCheck {
        let widgetPath = "\(appPath)/Contents/PlugIns/DevPulseWidgetExtension.appex"
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: widgetPath, isDirectory: &isDir)
        let isValid = exists && isDir.boolValue
        return VerificationCheck(
            name: "widgetExtension",
            passed: isValid,
            detail: isValid
                ? "Widget extension embedded"
                : "Widget extension MISSING from PlugIns"
        )
    }

    static func verifyWidgetExtensionBinary(appPath: String) -> VerificationCheck {
        let binaryPath =
            "\(appPath)/Contents/PlugIns/DevPulseWidgetExtension.appex/Contents/MacOS/DevPulseWidgetExtension"
        let isFile = FileManager.default.isExecutableFile(atPath: binaryPath)
        return VerificationCheck(
            name: "widgetBinary",
            passed: isFile,
            detail: isFile
                ? "Widget extension executable exists"
                : "Widget extension executable NOT found"
        )
    }

    static func verifyInfoPlist(appPath: String) -> VerificationCheck {
        let plistPath = "\(appPath)/Contents/Info.plist"
        guard FileManager.default.fileExists(atPath: plistPath) else {
            return VerificationCheck(name: "infoPlist", passed: false, detail: "Info.plist missing")
        }

        let bundleID = plistValue(plistPath, "CFBundleIdentifier") ?? ""
        let bundleVersion = plistValue(plistPath, "CFBundleShortVersionString") ?? ""
        let minOS = plistValue(plistPath, "LSMinimumSystemVersion") ?? ""

        var issues: [String] = []
        if bundleID != "local.devpulse.app" { issues.append("bundle ID: \(bundleID)") }
        if bundleVersion.isEmpty { issues.append("version missing") }
        if minOS != "14.0" { issues.append("min OS: \(minOS)") }

        return VerificationCheck(
            name: "infoPlist",
            passed: issues.isEmpty,
            detail: issues.isEmpty
                ? "App Info.plist valid (bundle ID: \(bundleID), version: \(bundleVersion))"
                : "App Info.plist issues: \(issues.joined(separator: ", "))"
        )
    }

    static func verifyWidgetInfoPlist(appPath: String) -> VerificationCheck {
        let plistPath = "\(appPath)/Contents/PlugIns/DevPulseWidgetExtension.appex/Contents/Info.plist"
        guard FileManager.default.fileExists(atPath: plistPath) else {
            return VerificationCheck(name: "widgetInfoPlist", passed: false, detail: "Widget Info.plist missing")
        }

        let bundleID = plistValue(plistPath, "CFBundleIdentifier") ?? ""
        let extPoint = plistValue(plistPath, "NSExtension:NSExtensionPointIdentifier") ?? ""
        let wkAppID = plistValue(plistPath, "NSExtension:NSExtensionAttributes:WKAppBundleIdentifier") ?? ""

        var issues: [String] = []
        if bundleID != "local.devpulse.app.widget" { issues.append("bundle ID: \(bundleID)") }
        if extPoint != "com.apple.widgetkit-extension" { issues.append("extension point: \(extPoint)") }
        if wkAppID != "local.devpulse.app" { issues.append("WKAppBundleID: \(wkAppID)") }

        return VerificationCheck(
            name: "widgetInfoPlist",
            passed: issues.isEmpty,
            detail: issues.isEmpty
                ? "Widget Info.plist valid"
                : "Widget Info.plist issues: \(issues.joined(separator: ", "))"
        )
    }

    static func verifyEntitlements(appPath: String) async -> VerificationCheck? {
        // Use codesign to dump entitlements
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-d", "--entitlements", ":-", appPath]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                if output.contains("group.local.devpulse") {
                    return VerificationCheck(
                        name: "entitlements",
                        passed: true,
                        detail: "Entitlements include App Group group.local.devpulse"
                    )
                }
                return VerificationCheck(
                    name: "entitlements",
                    passed: false,
                    detail: "Entitlements missing App Group"
                )
            }
        } catch {
            // codesign may not be available
        }
        return nil
    }

    static func verifyCodeSigning(appPath: String) -> VerificationCheck {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-v", appPath]

        do {
            try process.run()
            process.waitUntilExit()
            let signed = process.terminationStatus == 0
            return VerificationCheck(
                name: "codeSigning",
                passed: signed,
                detail: signed ? "App is signed" : "App is NOT signed"
            )
        } catch {
            return VerificationCheck(
                name: "codeSigning",
                passed: false,
                detail: "codesign check failed: \(error.localizedDescription)"
            )
        }
    }

    static func verifyPluginkitRegistration() -> VerificationCheck {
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
                let registered = output.contains("local.devpulse.app.widget")
                return VerificationCheck(
                    name: "pluginkit",
                    passed: registered,
                    detail: registered
                        ? "Widget registered with pluginkit"
                        : "Widget NOT registered with pluginkit"
                )
            }
        } catch {
            return VerificationCheck(
                name: "pluginkit",
                passed: false,
                detail: "pluginkit unavailable: \(error.localizedDescription)"
            )
        }
        return VerificationCheck(
            name: "pluginkit",
            passed: false,
            detail: "pluginkit check failed"
        )
    }

    static func verifySharedSnapshot() -> VerificationCheck {
        guard let containerURL = SharedSnapshotLocation.containerURL else {
            return VerificationCheck(
                name: "sharedSnapshot",
                passed: false,
                detail: "App Group container unavailable"
            )
        }

        let store = SharedSnapshotStore(
            directoryURL: containerURL,
            fileName: SharedSnapshotLocation.fileName
        )

        switch store.load() {
        case .success(let read):
            let source: String = {
                switch read.source {
                case .primary: return "primary"
                case .migratedPrimary: return "migrated"
                case .backup: return "backup"
                }
            }()
            return VerificationCheck(
                name: "sharedSnapshot",
                passed: true,
                detail:
                    "Snapshot readable from \(source) (v\(read.snapshot.schemaVersion), rev \(read.snapshot.storageRevision))"
            )
        case .failure(let error):
            return VerificationCheck(
                name: "sharedSnapshot",
                passed: false,
                detail: "Snapshot read failed: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Helpers

    private static func plistValue(_ path: String, _ keyPath: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/libexec/PlistBuddy")
        process.arguments = ["-c", "Print :\(keyPath)", path]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
