import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

enum ScanSchedulerPolicy {
    static func migratedBuiltInPaths(
        configWasLoaded: Bool,
        configuredBuiltIns: Set<String>,
        directoryBuiltIns: Set<String>,
        defaultBuiltIns: Set<String>
    ) -> Set<String> {
        if configWasLoaded { return configuredBuiltIns }
        return directoryBuiltIns.isEmpty ? defaultBuiltIns : directoryBuiltIns
    }
    struct StartupRefreshDecision: Equatable {
        let shouldRefreshImmediately: Bool
        let forceRepositoryDiscovery: Bool
    }

    static func startupRefreshDecision(
        snapshotIsFresh: Bool,
        currentRootsSignature: String,
        lastDiscoveryRootsSignature: String?
    ) -> StartupRefreshDecision {
        let rootsChanged = currentRootsSignature != (lastDiscoveryRootsSignature ?? "")
        return StartupRefreshDecision(
            shouldRefreshImmediately: !snapshotIsFresh || rootsChanged,
            forceRepositoryDiscovery: rootsChanged
        )
    }

    static func shouldRefreshForLifecycle(
        lastSuccessfulRefreshAt: Date?,
        refreshPhase: RefreshPhase,
        now: Date = Date()
    ) -> Bool {
        if refreshPhase == .failure || refreshPhase == .degraded {
            return true
        }

        return RefreshStatusFormatter.freshness(
            for: lastSuccessfulRefreshAt,
            now: now
        ) != .fresh
    }

    static func repositoriesNeedingPathRefresh(
        _ repositories: [RepositorySnapshot],
        under rootPath: String?,
        isAvailable: Bool,
        pathIsReachable: (String) -> Bool
    ) -> [RepositorySnapshot] {
        if !isAvailable, rootPath == nil {
            return []
        }
        let canonicalRoot = rootPath.map(RepositoryIdentity.canonicalPath)
        return repositories.filter { repository in
            if let canonicalRoot,
                !RepositoryIdentity.isSameOrDescendantPath(
                    repository.path,
                    of: canonicalRoot
                )
            {
                return false
            }

            if isAvailable {
                return repository.needsReadRetry && pathIsReachable(repository.path)
            }
            return true
        }
    }

    static let repositoryRediscoveryInterval: TimeInterval = 60 * 60

    static func allRepositoryDataUnavailable(_ repositories: [RepositorySnapshot]) -> Bool {
        RepositoryDataAvailability.allUnavailable(repositories)
    }

    struct WidgetReloadDecision: Equatable {
        let shouldRequest: Bool
        let detail: String
    }

    struct WakeRefreshDecision: Equatable {
        let shouldRefreshImmediately: Bool
        let forceRepositoryDiscovery: Bool
        let detail: String
    }

    static func shouldRediscoverRepositories(
        forceRepositoryDiscovery: Bool,
        knownRepositoryPaths: [String],
        lastRepositoryDiscoveryAt: Date?,
        currentScanRootsSignature: String = "",
        lastScanRootsSignature: String? = "",
        now: Date = Date()
    ) -> Bool {
        if forceRepositoryDiscovery || knownRepositoryPaths.isEmpty {
            return true
        }

        guard lastScanRootsSignature == currentScanRootsSignature else {
            return true
        }

        guard let lastRepositoryDiscoveryAt else {
            return true
        }

        return now.timeIntervalSince(lastRepositoryDiscoveryAt) >= repositoryRediscoveryInterval
    }

    static func shouldPreserveDiscoveryScopeAfterIncompleteRefresh(
        knownRepositoryPaths: [String],
        currentScanRootsSignature: String,
        lastScanRootsSignature: String?
    ) -> Bool {
        !knownRepositoryPaths.isEmpty
            && lastScanRootsSignature == currentScanRootsSignature
    }

    static func scanRootsSignature(_ scanRoots: [String]) -> String {
        scanRoots
            .map {
                ScanLocationProvider.canonicalExistingFilePath($0, resolveBuiltIn: true)
            }
            .sorted()
            .joined(separator: "\n")
    }

    static func shouldRequestWidgetReload(
        previousSnapshot: AppGroupData,
        nextSnapshot: AppGroupData,
        reason: String
    ) -> Bool {
        widgetReloadDecision(
            previousSnapshot: previousSnapshot,
            nextSnapshot: nextSnapshot,
            reason: reason
        ).shouldRequest
    }

    static func widgetReloadDecision(
        previousSnapshot: AppGroupData,
        nextSnapshot: AppGroupData,
        reason: String
    ) -> WidgetReloadDecision {
        // "scan" 与 "scan-nochanges" 都走内容比较：无变化扫描的写回仅用于
        // 清除 isRefreshing，快照内容无实质变化时跳过 reload（空闲扫描每小时
        // 6–12 次都 reload 属于无意义开销；Widget 会在 60 秒内自愈重读）。
        guard reason == "scan" || reason == "scan-nochanges" else {
            return WidgetReloadDecision(
                shouldRequest: true,
                detail: "此次同步由 \(reason) 触发，不走扫描内容比较，已直接请求 Widget reload。"
            )
        }

        if hasMeaningfulSnapshotChanges(previousSnapshot: previousSnapshot, nextSnapshot: nextSnapshot) {
            return WidgetReloadDecision(
                shouldRequest: true,
                detail: "共享快照内容发生变化，已请求 Widget reload。"
            )
        }

        return WidgetReloadDecision(
            shouldRequest: false,
            detail: "共享快照无实质变化，本次跳过 Widget reload。"
        )
    }

    static func wakeRefreshDecision(
        lastScanAt: Date?,
        refreshPhase: RefreshPhase,
        sleepBeganAt: Date?,
        refreshStartedAt: Date?,
        refreshCompletedAt: Date?,
        now: Date = Date()
    ) -> WakeRefreshDecision {
        if refreshPhase == .refreshing,
            let sleepBeganAt,
            let refreshStartedAt,
            refreshStartedAt <= sleepBeganAt,
            refreshCompletedAt == nil || refreshCompletedAt.map({ $0 < sleepBeganAt }) == true
        {
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "系统休眠前刷新尚未完成，唤醒后立即补一次刷新恢复状态。"
            )
        }

        if refreshPhase == .failure {
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "上次刷新处于失败状态，唤醒后立即重试恢复。"
            )
        }

        if refreshPhase == .degraded {
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "上次只有部分仓库刷新成功，唤醒后立即重试未确认项目。"
            )
        }

        switch RefreshStatusFormatter.freshness(for: lastScanAt, now: now) {
        case .fresh:
            return WakeRefreshDecision(
                shouldRefreshImmediately: false,
                forceRepositoryDiscovery: false,
                detail: "当前共享快照仍然新鲜，唤醒后仅恢复后台定时器。"
            )
        case .stale:
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "共享快照已超过 10 分钟未刷新，唤醒后立即补一次刷新。"
            )
        case .expired:
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "共享快照已超过 30 分钟未刷新，唤醒后立即补一次刷新。"
            )
        case .unknown:
            return WakeRefreshDecision(
                shouldRefreshImmediately: true,
                forceRepositoryDiscovery: false,
                detail: "还没有可用的刷新记录，唤醒后立即执行首次恢复刷新。"
            )
        }
    }

    static func hasMeaningfulSnapshotChanges(
        previousSnapshot: AppGroupData,
        nextSnapshot: AppGroupData
    ) -> Bool {
        guard previousSnapshot.scanSummary == nextSnapshot.scanSummary,
            previousSnapshot.repositories.count == nextSnapshot.repositories.count
        else {
            return true
        }

        return zip(previousSnapshot.repositories, nextSnapshot.repositories)
            .contains { !isMeaningfullySameRepository(previous: $0, next: $1) }
    }

    private static func isMeaningfullySameRepository(
        previous: RepositorySnapshot,
        next: RepositorySnapshot
    ) -> Bool {
        previous.id == next.id
            && previous.name == next.name
            && previous.path == next.path
            && previous.branch == next.branch
            && previous.status == next.status
            && previous.modifiedFileCount == next.modifiedFileCount
            && previous.addedFileCount == next.addedFileCount
            && previous.deletedFileCount == next.deletedFileCount
            && previous.untrackedFileCount == next.untrackedFileCount
            && previous.stagedFileCount == next.stagedFileCount
            && previous.unstagedFileCount == next.unstagedFileCount
            && previous.conflictedFileCount == next.conflictedFileCount
            && previous.aheadCount == next.aheadCount
            && previous.behindCount == next.behindCount
            && previous.hasUpstream == next.hasUpstream
            && previous.changedFileCount == next.changedFileCount
            && previous.changedFilesPreview == next.changedFilesPreview
            && previous.risk == next.risk
            && previous.resolvedDataSource == next.resolvedDataSource
            && (previous.resolvedDataSource == .current
                || previous.resolvedLastSuccessfulScanAt == next.resolvedLastSuccessfulScanAt)
            && previous.lastChangedAt == next.lastChangedAt
            && previous.lastCommitID == next.lastCommitID
            && previous.lastCommitSummary == next.lastCommitSummary
            && previous.lastCommitMetadataAvailable == next.lastCommitMetadataAvailable
            && previous.lastActivityAt == next.lastActivityAt
            && previous.unavailableSince == next.unavailableSince
            && previous.errorMessage == next.errorMessage
            && previous.isPinned == next.isPinned
    }
}
