import Foundation

// MARK: - Shared store errors

enum AppGroupStoreError: LocalizedError, Equatable {
    case appGroupUnavailable
    case snapshotMissing
    case schemaVersionMismatch(expected: Int, actual: Int)
    case readFailed(String)
    case decodeFailed(String)
    case invalidSnapshot(String)
    case recoveryFailed(primary: String, backup: String)
    case lockFailed(String)
    case writeFailed(String)
    case verificationFailed(String)
    case crossProcessWriteDetected(observed: UInt64, actual: UInt64)

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            return "App Group container is unavailable."
        case .snapshotMissing:
            return "Shared snapshot file is missing."
        case .schemaVersionMismatch(let expected, let actual):
            return "Shared snapshot schema mismatch. Expected v\(expected), found v\(actual)."
        case .readFailed(let reason):
            return "Failed to read shared snapshot: \(reason)"
        case .decodeFailed(let reason):
            return "Failed to decode shared snapshot: \(reason)"
        case .invalidSnapshot(let reason):
            return "Shared snapshot is incomplete or invalid: \(reason)"
        case .recoveryFailed(let primary, let backup):
            return "Shared snapshot recovery failed. Primary: \(primary) Backup: \(backup)"
        case .lockFailed(let reason):
            return "Failed to coordinate shared snapshot access: \(reason)"
        case .writeFailed(let reason):
            return "Failed to write shared snapshot: \(reason)"
        case .verificationFailed(let reason):
            return "Shared snapshot verification failed: \(reason)"
        case .crossProcessWriteDetected(let observed, let actual):
            // 中立描述：磁盘版本与本轮观察值不一致（可能更新，也可能是外部删除/
            // 恢复导致回退），两边都要点名。
            return
                "Cross-process write conflict: on-disk revision \(actual) does not match the observed revision \(observed)."
        }
    }
}

// MARK: - Data Freshness State

/// Unified freshness state for the main app and Widget.
/// Each case has a succinct title (reason) and a recovery action.
/// Concrete builders derive the correct state from whatever runtime
/// context is available (RefreshPhase, SnapshotTrustAssessment,
/// WidgetLoadState, SharedSnapshotPersistenceState, etc.)
/// without requiring callers to import multiple enums.
enum DataFreshnessState: Equatable, Sendable {
    /// Data is current and fresh — everything works.
    case normal(reason: String)
    /// A refresh is in progress.
    case refreshing(reason: String)
    /// Data exists but is stale/expired — needs refresh.
    case stale(reason: String)
    /// Data came from recovery, migration, or partial read.
    case degraded(reason: String)
    /// A real failure occurred — no usable data.
    case failed(reason: String)

    var label: String {
        switch self {
        case .normal: return "正常"
        case .refreshing: return "刷新中"
        case .stale: return "数据过期"
        case .degraded: return "读取降级"
        case .failed: return "读取失败"
        }
    }

    /// Concise one-line recovery suggestion.
    var recoveryAction: String {
        switch self {
        case .normal:
            return "无需操作"
        case .refreshing:
            return "等待刷新完成"
        case .stale:
            return "点按 Rescan Now 重新刷新"
        case .degraded:
            return "点按 Rescan 重新确认"
        case .failed:
            return "检查 Settings › Diagnostics 后重试"
        }
    }
}

/// Builds a unified DataFreshnessState from available runtime context.
/// Every path produces one of the 5 canonical states so the app and Widget
/// share the same vocabulary for reasons and recovery actions.
enum DataFreshnessBuilder {

    /// Derive from app-side context (ScanScheduler has all state).
    static func build(
        refreshPhase: RefreshPhase,
        trustAssessment: SnapshotTrustAssessment,
        persistenceState: SharedSnapshotPersistenceState,
        repositories: [RepositorySnapshot],
        isRefreshing: Bool
    ) -> DataFreshnessState {
        // 1. Refreshing takes priority — a running scan means we are in that
        //    state until the pipeline finishes, regardless of previous data.
        if isRefreshing || refreshPhase == .refreshing {
            let errorCount = repositories.filter {
                $0.resolvedDataSource != .current || $0.status == .error
            }.count
            if errorCount > 0 {
                return .refreshing(reason: "刷新中，\(errorCount) 个仓库等待重试")
            }
            return .refreshing(reason: "正在更新仓库状态")
        }

        // 2. Persistence provenance — migrated/recovered means the payload
        //    is not from a freshly confirmed scan.
        if persistenceState != .committed {
            let detail: String
            switch persistenceState {
            case .migrated:
                detail = "快照从旧版迁移，待重新确认"
            case .recovered:
                detail = "恢复数据待重新扫描确认"
            case .committed:
                detail = ""
            }
            return .degraded(reason: detail)
        }

        // 3. Pipeline-level failure / degraded.
        switch refreshPhase {
        case .failure:
            return .failed(reason: trustAssessment.title)
        case .degraded:
            let unavailableCount = repositories.filter {
                $0.resolvedDataSource != .current || $0.status == .error
            }.count
            if unavailableCount > 0 {
                return .degraded(reason: "\(unavailableCount) 个仓库读取降级")
            }
            return .degraded(reason: "部分数据来自上次成功快照")
        case .refreshing:
            // Already handled above.
            return .refreshing(reason: "正在更新仓库状态")
        case .idle, .success:
            break
        }

        // 4. Time-based freshness of the snapshot.
        switch trustAssessment.state {
        case .fresh:
            let allCurrent = repositories.allSatisfy {
                $0.resolvedDataSource == .current
            }
            if allCurrent {
                return .normal(reason: trustAssessment.title)
            }
            // Some repos are degraded even though the snapshot is fresh
            // (shouldn't happen in practice, but handle gracefully).
            return .degraded(reason: "部分仓库数据来自上次成功快照")
        case .stale:
            return .stale(reason: trustAssessment.title)
        case .expired:
            return .stale(reason: trustAssessment.title)
        case .degraded:
            return .degraded(reason: trustAssessment.title)
        case .unknown:
            return .failed(reason: trustAssessment.title)
        case .failed:
            return .failed(reason: trustAssessment.title)
        }
    }

}

// MARK: - Scan-location toggle

struct ScanLocationToggle: Identifiable, Codable {
    let id: String
    let path: String
    var isEnabled: Bool
    let isBuiltIn: Bool
}

// MARK: - Custom scan directory

struct ScanLocationConfiguration: Codable, Equatable {
    static let currentVersion = 1

    let version: Int
    var enabledBuiltInPaths: Set<String>
    var customDirectories: [CustomScanDirectory]

    init(
        version: Int = ScanLocationConfiguration.currentVersion,
        enabledBuiltInPaths: Set<String>,
        customDirectories: [CustomScanDirectory]
    ) {
        self.version = version
        self.enabledBuiltInPaths = enabledBuiltInPaths
        self.customDirectories = customDirectories
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        enabledBuiltInPaths = try container.decodeIfPresent(Set<String>.self, forKey: .enabledBuiltInPaths) ?? []
        customDirectories = try container.decodeIfPresent([CustomScanDirectory].self, forKey: .customDirectories) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case enabledBuiltInPaths
        case customDirectories
    }
}

struct CustomScanDirectory: Identifiable, Codable, Equatable {
    let id: String
    let path: String
    let bookmarkData: Data?

    init(id: String = UUID().uuidString, path: String, bookmarkData: Data? = nil) {
        self.id = id
        self.path = path
        self.bookmarkData = bookmarkData
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPath = try container.decode(String.self, forKey: .path)
        path = decodedPath
        id =
            try container.decodeIfPresent(String.self, forKey: .id)
            ?? RepositoryIdentity.id(for: decodedPath)
        bookmarkData = try container.decodeIfPresent(Data.self, forKey: .bookmarkData)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case bookmarkData
    }
}
