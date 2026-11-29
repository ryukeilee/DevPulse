import Foundation

// MARK: - Scan summary

struct ScanSummary: Codable, Equatable {
    let totalRepositories: Int
    let changedRepositories: Int
    let totalChangedFiles: Int
    let errorRepositories: Int

    static func build(
        from repositories: [RepositorySnapshot],
        totalRepositories: Int? = nil
    ) -> ScanSummary {
        let currentRepositories = repositories.filter {
            $0.resolvedDataSource == .current && $0.status != .error
        }
        let total = max(repositories.count, totalRepositories ?? repositories.count)
        let totalChangedFiles = currentRepositories.reduce(0) { partial, repository in
            let addition = partial.addingReportingOverflow(max(0, repository.changedFileCount))
            return addition.overflow ? Int.max : addition.partialValue
        }
        return ScanSummary(
            totalRepositories: total,
            changedRepositories: currentRepositories.filter { $0.status == .changed }.count,
            totalChangedFiles: totalChangedFiles,
            errorRepositories: repositories.filter {
                $0.resolvedDataSource != .current || $0.status == .error
            }.count
        )
    }
}

// MARK: - Widget 摘要条（与 App 内变更计数单位一致）

struct WidgetScanSummaryCell: Equatable {
    enum Tone: Equatable {
        case normal
        case warning
    }

    let label: String
    let value: String
    let tone: Tone
}

/// 中/大号 Widget 顶部摘要条的派生。变更计数沿用 App 内各模块统一的
/// "处改动" 单位（`totalChangedFiles` 与列表/详情/健康/优先摘要同源于
/// `changedFileCount`），避免同一快照字段在相邻 UI 显示 "文件 N" 与
/// "N 处改动" 两种口径。
enum WidgetScanSummaryStripBuilder {
    static func build(from summary: ScanSummary) -> [WidgetScanSummaryCell] {
        var cells = [
            WidgetScanSummaryCell(label: "仓库", value: "\(summary.totalRepositories)", tone: .normal),
            WidgetScanSummaryCell(label: "有改动", value: "\(summary.changedRepositories)", tone: .normal),
            WidgetScanSummaryCell(label: "处改动", value: "\(summary.totalChangedFiles)", tone: .normal),
        ]
        if summary.errorRepositories > 0 {
            cells.append(
                WidgetScanSummaryCell(label: "待确认", value: "\(summary.errorRepositories)", tone: .warning)
            )
        }
        return cells
    }
}

// MARK: - App Group root data

struct AppGroupData: Codable, Equatable {
    let schemaVersion: Int
    let generatedAt: String
    let writtenAt: String?
    /// Latest refresh where the complete discovered repository set was read
    /// successfully. Unlike `writtenAt`, this is evidence about Git data, not
    /// merely evidence that the shared snapshot file was rewritten.
    let lastSuccessfulRefreshAt: String?
    let scanSummary: ScanSummary
    let repositories: [RepositorySnapshot]
    /// Small Widget-facing projection only. The full local event history is
    /// persisted separately and is never embedded in the shared snapshot.
    /// Schema version of the persisted history store (present on v3+).
    let historySchemaVersion: Int?
    /// Whether history recording is enabled for this snapshot generation.
    let historyRecordingEnabled: Bool?
    let recentActivityEvents: [ActivityEventSummary]?
    /// Hidden discovery tombstones. They keep the first-unavailable time for
    /// repositories that aged out of every presentation, allowing a recovered
    /// path to return without periodically resurrecting an unreadable cache.
    let repositoryUnavailableSinceByPath: [String: String]?
    /// Monotonic commit sequence assigned only by `SharedSnapshotStore`.
    /// In-memory scan results inherit the latest committed value until the next
    /// atomic store commit advances it.
    let storageRevision: UInt64
    /// File-level provenance. This is deliberately independent from each
    /// repository's Git-data provenance.
    let persistenceState: SharedSnapshotPersistenceState
    /// Lightweight pending-item summary for Widget consumption.
    /// Full items are persisted separately and never embedded in the
    /// shared snapshot. This field is set during refresh persistence
    /// and read by the Widget extension.
    let pendingItemWidgetSummary: PendingItemWidgetSummary?
    /// Whether the host app is currently performing a refresh scan.
    /// Written during the persistence phase so the Widget can distinguish
    /// "refreshing" from "stale" / "degraded".
    let isRefreshing: Bool?
    /// Whether repository discovery was incomplete for this snapshot.
    /// Optional so older snapshots remain readable without migration.
    let discoveryWasIncomplete: Bool?
    /// App version that wrote this snapshot. Written by `SharedSnapshotStore`
    /// during commit. Readers can use this to detect stale-format payloads
    /// that may need aggressive recovery.
    let appVersion: String?
    /// Storage format version of the on-disk envelope. Incremented when the
    /// metadata header gains new mandatory fields.
    let storageFormatVersion: Int?

    init(
        schemaVersion: Int,
        generatedAt: String,
        writtenAt: String?,
        lastSuccessfulRefreshAt: String? = nil,
        historySchemaVersion: Int? = nil,
        historyRecordingEnabled: Bool? = nil,
        scanSummary: ScanSummary,
        repositories: [RepositorySnapshot],
        recentActivityEvents: [ActivityEventSummary]? = nil,
        repositoryUnavailableSinceByPath: [String: String]? = nil,
        storageRevision: UInt64 = 0,
        persistenceState: SharedSnapshotPersistenceState = .committed,
        pendingItemWidgetSummary: PendingItemWidgetSummary? = nil,
        isRefreshing: Bool? = nil,
        discoveryWasIncomplete: Bool? = nil,
        appVersion: String? = nil,
        storageFormatVersion: Int? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.writtenAt = writtenAt
        self.lastSuccessfulRefreshAt = lastSuccessfulRefreshAt
        self.historySchemaVersion = historySchemaVersion
        self.historyRecordingEnabled = historyRecordingEnabled
        self.scanSummary = scanSummary
        self.repositories = repositories
        self.recentActivityEvents = recentActivityEvents
        self.repositoryUnavailableSinceByPath = repositoryUnavailableSinceByPath
        self.storageRevision = storageRevision
        self.persistenceState = persistenceState
        self.pendingItemWidgetSummary = pendingItemWidgetSummary
        self.isRefreshing = isRefreshing
        self.discoveryWasIncomplete = discoveryWasIncomplete
        self.appVersion = appVersion
        self.storageFormatVersion = storageFormatVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let storageRevision: UInt64
        let persistenceState: SharedSnapshotPersistenceState
        if schemaVersion >= RepositorySnapshotSchema.version {
            storageRevision = try container.decode(UInt64.self, forKey: .storageRevision)
            persistenceState = try container.decode(
                SharedSnapshotPersistenceState.self,
                forKey: .persistenceState
            )
        } else {
            storageRevision =
                try container.decodeIfPresent(
                    UInt64.self,
                    forKey: .storageRevision
                ) ?? 0
            persistenceState =
                try container.decodeIfPresent(
                    SharedSnapshotPersistenceState.self,
                    forKey: .persistenceState
                ) ?? .migrated
        }
        let historySchemaVersion = try container.decodeIfPresent(
            Int.self,
            forKey: .historySchemaVersion
        )
        let historyRecordingEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .historyRecordingEnabled
        )
        let decodedPendingItemSummary = try container.decodeIfPresent(
            PendingItemWidgetSummary.self,
            forKey: .pendingItemWidgetSummary
        )
        let decodedAppVersion = try container.decodeIfPresent(
            String.self,
            forKey: .appVersion
        )
        let decodedStorageFormatVersion = try container.decodeIfPresent(
            Int.self,
            forKey: .storageFormatVersion
        )
        let decodedIsRefreshing = try container.decodeIfPresent(
            Bool.self,
            forKey: .isRefreshing
        )
        let decodedDiscoveryWasIncomplete = try container.decodeIfPresent(
            Bool.self,
            forKey: .discoveryWasIncomplete
        )
        self.init(
            schemaVersion: schemaVersion,
            generatedAt: try container.decode(String.self, forKey: .generatedAt),
            writtenAt: try container.decodeIfPresent(String.self, forKey: .writtenAt),
            lastSuccessfulRefreshAt: try container.decodeIfPresent(
                String.self,
                forKey: .lastSuccessfulRefreshAt
            ),
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: try container.decode(ScanSummary.self, forKey: .scanSummary),
            repositories: try container.decode([RepositorySnapshot].self, forKey: .repositories),
            recentActivityEvents: try container.decodeIfPresent(
                [ActivityEventSummary].self,
                forKey: .recentActivityEvents
            ),
            repositoryUnavailableSinceByPath: try container.decodeIfPresent(
                [String: String].self,
                forKey: .repositoryUnavailableSinceByPath
            ),
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: decodedPendingItemSummary,
            isRefreshing: decodedIsRefreshing,
            discoveryWasIncomplete: decodedDiscoveryWasIncomplete,
            appVersion: decodedAppVersion,
            storageFormatVersion: decodedStorageFormatVersion
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encodeIfPresent(writtenAt, forKey: .writtenAt)
        try container.encodeIfPresent(lastSuccessfulRefreshAt, forKey: .lastSuccessfulRefreshAt)
        try container.encodeIfPresent(historySchemaVersion, forKey: .historySchemaVersion)
        try container.encodeIfPresent(historyRecordingEnabled, forKey: .historyRecordingEnabled)
        try container.encode(scanSummary, forKey: .scanSummary)
        try container.encode(repositories, forKey: .repositories)
        try container.encodeIfPresent(recentActivityEvents, forKey: .recentActivityEvents)
        try container.encodeIfPresent(
            repositoryUnavailableSinceByPath,
            forKey: .repositoryUnavailableSinceByPath
        )
        try container.encode(storageRevision, forKey: .storageRevision)
        try container.encode(persistenceState, forKey: .persistenceState)
        try container.encodeIfPresent(pendingItemWidgetSummary, forKey: .pendingItemWidgetSummary)
        try container.encodeIfPresent(isRefreshing, forKey: .isRefreshing)
        try container.encodeIfPresent(discoveryWasIncomplete, forKey: .discoveryWasIncomplete)
        try container.encodeIfPresent(appVersion, forKey: .appVersion)
        try container.encodeIfPresent(storageFormatVersion, forKey: .storageFormatVersion)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case generatedAt
        case writtenAt
        case lastSuccessfulRefreshAt
        case scanSummary
        case repositories
        case recentActivityEvents
        case repositoryUnavailableSinceByPath
        case storageRevision
        case persistenceState
        case historySchemaVersion
        case historyRecordingEnabled
        case pendingItemWidgetSummary
        case isRefreshing
        case discoveryWasIncomplete
        case appVersion
        case storageFormatVersion
    }

    static func empty() -> AppGroupData {
        AppGroupData(
            schemaVersion: RepositorySnapshotSchema.version,
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            writtenAt: nil,
            lastSuccessfulRefreshAt: nil,
            historySchemaVersion: nil,
            historyRecordingEnabled: nil,
            scanSummary: ScanSummary(
                totalRepositories: 0,
                changedRepositories: 0,
                totalChangedFiles: 0,
                errorRepositories: 0
            ),
            repositories: [],
            recentActivityEvents: nil,
            repositoryUnavailableSinceByPath: nil,
            storageRevision: 0,
            persistenceState: .committed,
            pendingItemWidgetSummary: nil,
            isRefreshing: nil,
            appVersion: RepositorySnapshotSchema.currentAppVersion,
            storageFormatVersion: RepositorySnapshotSchema.storageFormatVersion
        )
    }

    func withStorageRevision(_ revision: UInt64) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: revision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withWrittenAt(_ writtenAt: String) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withLastSuccessfulRefreshAt(_ timestamp: String?) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: timestamp,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withDiscoveryWasIncomplete(_ incomplete: Bool?) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: incomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withIsRefreshing(_ refreshing: Bool?) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: refreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withRecentActivityEvents(_ events: [ActivityEventSummary]) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: events,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withHistoryMetadata(
        historySchemaVersion: Int?,
        historyRecordingEnabled: Bool?
    ) -> AppGroupData {
        AppGroupData(
            schemaVersion: self.schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withPendingItemWidgetSummary(_ summary: PendingItemWidgetSummary?) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: summary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    func withPersistenceMetadata(
        schemaVersion: Int,
        generatedAt: String,
        writtenAt: String?,
        lastSuccessfulRefreshAt: String?,
        storageRevision: UInt64,
        persistenceState: SharedSnapshotPersistenceState
    ) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: RepositorySnapshotSchema.currentAppVersion,
            storageFormatVersion: RepositorySnapshotSchema.storageFormatVersion
        )
    }

    /// Mark every formerly-current repository as retained data when the file
    /// itself came from migration or backup recovery. This keeps useful values
    /// visible without claiming that a recovery operation performed a Git scan.
    func downgradedForPersistenceRecovery(
        reason: String,
        state: SharedSnapshotPersistenceState
    ) -> AppGroupData {
        let downgradedRepositories = repositories.map { repository in
            guard repository.resolvedDataSource == .current,
                repository.status != .error
            else {
                return repository
            }
            return repository.retainingLastSuccessfulData(
                attemptedAt: repository.lastScannedAt,
                errorMessage: reason,
                unavailableSince: repository.unavailableSince ?? generatedAt
            )
        }
        return AppGroupData(
            schemaVersion: RepositorySnapshotSchema.version,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: ScanSummary.build(
                from: downgradedRepositories,
                totalRepositories: max(scanSummary.totalRepositories, downgradedRepositories.count)
            ),
            repositories: downgradedRepositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: state,
            pendingItemWidgetSummary: nil,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }

    /// Conservative coverage watermark for a mixed-time snapshot. When every
    /// repository is current, the oldest successful repository observation is
    /// the latest point at which the whole set is provably covered.
    var completeRepositorySuccessWatermark: String? {
        guard !repositories.isEmpty else { return nil }

        var candidates: [(timestamp: String, date: Date)] = []
        candidates.reserveCapacity(repositories.count)
        for repository in repositories {
            guard repository.resolvedDataSource == .current,
                repository.status != .error,
                let timestamp = repository.resolvedLastSuccessfulScanAt,
                let date = DateFormatting.date(from: timestamp)
            else {
                return nil
            }
            candidates.append((timestamp, date))
        }

        return candidates.min(by: { $0.date < $1.date })?.timestamp
    }

    /// Retain the last payload after a scan-level failure and downgrade every
    /// repository's provenance. `generatedAt` remains the last completed scan
    /// represented by this payload; the separately persisted successful time
    /// and repository values do not advance.
    func retainingLastSuccessfulRepositories(
        attemptedAt: String,
        errorMessage: String
    ) -> AppGroupData {
        let retainedRepositories = repositories.map {
            $0.retainingLastSuccessfulData(
                attemptedAt: attemptedAt,
                errorMessage: errorMessage
            )
        }
        return AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: historySchemaVersion,
            historyRecordingEnabled: historyRecordingEnabled,
            scanSummary: ScanSummary.build(
                from: retainedRepositories,
                totalRepositories: max(scanSummary.totalRepositories, retainedRepositories.count)
            ),
            repositories: retainedRepositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: nil,
            isRefreshing: isRefreshing,
            discoveryWasIncomplete: discoveryWasIncomplete,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }
}
