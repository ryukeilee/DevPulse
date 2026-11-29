import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

// MARK: - Unified Lifecycle System
//
// 统一生命周期系统：将 DevPulse 的启动、升级、安装与 Widget 恢复链路
// 重构为可自愈的统一系统。
//
// 子系统划分：
//   1. LifecycleCoordinator    — 生命周期协调器
//   2. VersionedSnapshotProtocol — 版本化快照协议
//   3. GenerationIsolation     — 代次隔离规则
//   4. SelfHealingRunner       — 自愈恢复流程
//   5. WidgetRecoveryManager   — Widget 恢复管理器
//   6. InstallUpgradeVerifier  — 安装升级验证器
//   7. BoundedRecoveryContext   — 后台有界恢复执行
//
// Design: v1 (2025)

import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Constants
// ══════════════════════════════════════════════════════════════════════

/// Schema constants unified with RepositorySnapshotSchema.
///
/// Every value is derived from RepositorySnapshotSchema to prevent
/// drift between the two definitions — if a schema constant is updated
/// in Models.swift, this enum automatically picks up the change.
enum UnifiedLifecycleSchema {
    /// The current storage format version. Increment when adding new
    /// required fields to the snapshot metadata header that every reader
    /// must recognise.
    static let storageFormatVersion = RepositorySnapshotSchema.storageFormatVersion

    /// The maximum storage format version this process can read.
    static let supportedStorageFormatVersion = RepositorySnapshotSchema.storageFormatVersion

    /// Current schema version for AppGroupData payload.
    static let schemaVersion = RepositorySnapshotSchema.version
    static let oldestMigratableSchemaVersion = RepositorySnapshotSchema.oldestMigratableVersion
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Lifecycle Identity
// ══════════════════════════════════════════════════════════════════════

/// Describes the installation state of the DevPulse application.
/// Determined at startup by inspecting the bundle, App Group container,
/// and snapshot state.
enum InstallState: Equatable, Sendable {
    /// First-ever launch — no App Group container, no snapshot, no pending items.
    case firstInstall
    /// App was reinstalled (same version overwritten).
    case cleanReinstall(marketingVersion: String)
    /// App was upgraded from a previous version.
    case upgrade(fromVersion: String, toVersion: String)
    /// No change detected — normal launch.
    case normalLaunch
    /// Could not determine state.
    case indeterminate(reason: String)
}

/// Describes Widget extension registration state as observed by the host app.
enum WidgetRegistrationState: Equatable, Sendable {
    /// Widget extension is embedded in the app bundle.
    case embedded
    /// Widget is registered with WidgetKit (pluginkit).
    case registered
    /// Both embedded and registered.
    case active
    /// Widget extension is missing from PlugIns directory.
    case missingExtension
    /// Widget is not registered with pluginkit (may need re-registration).
    case notRegistered(reason: String)
    /// Could not determine.
    case unknown
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Versioned Snapshot Protocol
// ══════════════════════════════════════════════════════════════════════

/// Defines the contract for reading/writing versioned shared snapshots
/// with safe degradation across app upgrades, downgrades, and corruption.
///
/// Rules:
/// - Writers always increment `storageFormatVersion` when adding mandatory
///   header fields.
/// - Readers reject files with `storageFormatVersion > supported`.
/// - `appVersion` is written for diagnostic purposes only — never used for
///   compatibility decisions.
/// - `schemaVersion` is the data-model version; migration is attempted
///   when reader supports it.
/// - `storageRevision` is a monotonic counter set only by SharedSnapshotStore.
/// - Readers MUST handle: primary missing, backup available; both missing;
///   primary corrupt + backup valid; future schema; empty file; I/O error.
enum VersionedSnapshotProtocol {
    static let logger = Logger(
        subsystem: "local.devpulse.app",
        category: "VersionedSnapshotProtocol"
    )

    /// Validate that the reader can safely interpret the file at `url`.
    /// Returns `.ok` when safe, or a specific error explaining why not.
    static func validate(
        at url: URL,
        expectedSchemaVersion: Int = UnifiedLifecycleSchema.schemaVersion,
        supportedFormatVersion: Int = UnifiedLifecycleSchema.supportedStorageFormatVersion
    ) -> Result<Void, VersionedSnapshotError> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(.fileNotFound(url.path))
        }

        let bytes: Data
        do {
            bytes = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            return .failure(.ioError(error.localizedDescription))
        }

        guard !bytes.isEmpty else {
            return .failure(.emptyFile(url.path))
        }

        let decoder = JSONDecoder()
        let header: SnapshotVersionHeader
        do {
            header = try decoder.decode(SnapshotVersionHeader.self, from: bytes)
        } catch {
            return .failure(.headerDecodeFailed(error.localizedDescription))
        }

        // Reject future storage format versions.
        if let fileFormatVersion = header.storageFormatVersion,
            fileFormatVersion > supportedFormatVersion
        {
            return .failure(
                .futureStorageFormatVersion(
                    supported: supportedFormatVersion,
                    actual: fileFormatVersion
                ))
        }

        // Reject unsupported schema versions.
        if header.schemaVersion > expectedSchemaVersion {
            return .failure(
                .futureSchemaVersion(
                    expected: expectedSchemaVersion,
                    actual: header.schemaVersion,
                    appVersion: header.appVersion
                ))
        }

        if header.schemaVersion < UnifiedLifecycleSchema.oldestMigratableSchemaVersion {
            return .failure(.unsupportedSchemaVersion(header.schemaVersion))
        }

        return .success(())
    }
}

enum VersionedSnapshotError: LocalizedError, Equatable {
    case fileNotFound(String)
    case ioError(String)
    case emptyFile(String)
    case headerDecodeFailed(String)
    case futureStorageFormatVersion(supported: Int, actual: Int)
    case futureSchemaVersion(expected: Int, actual: Int, appVersion: String?)
    case unsupportedSchemaVersion(Int)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "Snapshot file not found at \(path)"
        case .ioError(let reason):
            return "Snapshot I/O error: \(reason)"
        case .emptyFile(let path):
            return "Snapshot file at \(path) is empty"
        case .headerDecodeFailed(let reason):
            return "Snapshot header decode failed: \(reason)"
        case .futureStorageFormatVersion(let supported, let actual):
            return "Snapshot uses storage format v\(actual), this process supports v\(supported)"
        case .futureSchemaVersion(let expected, let actual, let appVersion):
            let app = appVersion.map { " (written by app v\($0))" } ?? ""
            return "Snapshot schema v\(actual) is newer than v\(expected)\(app)"
        case .unsupportedSchemaVersion(let version):
            return "Snapshot schema v\(version) is too old to migrate"
        }
    }
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Generation Isolation Rules
// ══════════════════════════════════════════════════════════════════════

/// Generation isolation prevents stale tasks, stale snapshots, and delayed
/// callbacks from overwriting newer trusted results.
///
/// The system assigns a monotonically-advancing `generation` to each
/// refresh cycle. Every async task, snapshot write, and widget timeline
/// reload captures the generation at spawn time and checks it before
/// committing results.
///
/// Cross-process isolation: `storageRevision` in the shared snapshot
/// serves as the cross-process generation counter. A writer that observed
/// `storageRevision = N` must verify it hasn't advanced past N before
/// committing (optimistic concurrency).
