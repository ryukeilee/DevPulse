import Foundation
import SwiftUI
import WidgetKit

#if WIDGET_TEST
    @testable import DevPulse
#endif

enum WidgetSnapshotStore {
    private static let snapshotFileName = SharedSnapshotLocation.fileName

    static func load() -> Result<AppGroupData, WidgetSnapshotLoadError> {
        guard let containerURL = SharedSnapshotLocation.containerURL else {
            return .failure(.appGroupUnavailable)
        }

        let snapshotStore = SharedSnapshotStore(
            directoryURL: containerURL,
            fileName: snapshotFileName
        )
        switch snapshotStore.load() {
        case .success(let read):
            // The shared loader owns schema migration, validation, backup
            // recovery, and conservative provenance downgrade for both targets.
            let normalized = RepositoryIdentity.normalize(read.snapshot)
            return .success(
                RepositoryScope.filtering(
                    normalized,
                    excluding: ignoredRepositoryPaths()
                ))
        case .failure(.snapshotMissing):
            return .failure(.snapshotMissing(path: snapshotStore.primaryURL.path))
        case .failure(.schemaVersionMismatch(let expected, let actual)):
            return .failure(.schemaMismatch(expected: expected, actual: actual))
        case .failure(.readFailed(let reason)):
            return .failure(.readFailed(path: snapshotStore.primaryURL.path, reason: reason))
        case .failure(let error):
            return .failure(
                .decodeFailed(
                    path: snapshotStore.primaryURL.path,
                    reason: error.localizedDescription
                ))
        }
    }

    private static func ignoredRepositoryPaths() -> Set<String> {
        let defaults = SharedSnapshotLocation.defaults
        if let data = defaults?.data(forKey: "ignored_repositories_v1_json"),
            let archive = try? JSONDecoder().decode(IgnoredRepositoryArchive.self, from: data)
        {
            return RepositoryScope.canonicalPathSet(archive.paths)
        }
        return RepositoryScope.canonicalPathSet(
            defaults?.stringArray(forKey: "ignored_repository_paths") ?? []
        )
    }
}

enum WidgetSnapshotLoadError: LocalizedError, Equatable {
    case appGroupUnavailable
    case snapshotMissing(path: String)
    case readFailed(path: String, reason: String)
    case decodeFailed(path: String, reason: String)
    case schemaMismatch(expected: Int, actual: Int)

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            return "App Group container is unavailable."
        case .snapshotMissing(let path):
            return "Shared snapshot file is missing at \(path)."
        case .readFailed(let path, let reason):
            return "Shared snapshot read failed at \(path): \(reason)"
        case .decodeFailed(let path, let reason):
            return "Shared snapshot decode failed at \(path): \(reason)"
        case .schemaMismatch(let expected, let actual):
            return "Shared snapshot schema mismatch. Expected v\(expected), found v\(actual)."
        }
    }
}

enum WidgetLoadState: Equatable {
    case placeholder
    case noSnapshot
    case loadFailed
    case ready
}

struct WidgetLoadFailurePresentation: Equatable {
    let title: String
    let detail: String
    let icon: String
    let footerText: String
}

extension WidgetSnapshotLoadError {
    var widgetTitle: String {
        switch self {
        case .appGroupUnavailable:
            return "共享容器不可用"
        case .snapshotMissing:
            return WidgetRefreshCopy.waitingFirstRefreshTitle
        case .readFailed:
            return "共享快照读取失败"
        case .decodeFailed:
            return "共享快照损坏"
        case .schemaMismatch:
            return "快照版本不匹配"
        }
    }

    var widgetDetail: String {
        switch self {
        case .appGroupUnavailable:
            return "检查 App 与 Widget 是否使用同一 Team / App Group，然后打开 Diagnostics"
        case .snapshotMissing:
            return WidgetRefreshCopy.waitingFirstRefreshDetail
        case .readFailed:
            return "打开 Diagnostics 检查 snapshot 路径、权限和共享容器状态"
        case .decodeFailed:
            return "在 DevPulse 执行 Refresh Data，重写共享 snapshot"
        case .schemaMismatch:
            return "重新构建 App 与 Widget 后，再执行 Refresh Data"
        }
    }

    var widgetIcon: String {
        switch self {
        case .appGroupUnavailable:
            return "externaldrive.badge.exclamationmark"
        case .snapshotMissing:
            return "arrow.triangle.2.circlepath"
        case .readFailed:
            return "exclamationmark.triangle.fill"
        case .decodeFailed:
            return "doc.badge.gearshape"
        case .schemaMismatch:
            return "arrow.triangle.2.circlepath.circle"
        }
    }

    var footerText: String {
        switch self {
        case .appGroupUnavailable:
            return "最近刷新: 共享容器不可用"
        case .snapshotMissing:
            return "最近刷新: \(WidgetRefreshCopy.waitingFirstRefreshTitle)"
        case .readFailed:
            return "最近刷新: snapshot 读取失败"
        case .decodeFailed:
            return "最近刷新: snapshot 解码失败"
        case .schemaMismatch:
            return "最近刷新: snapshot 版本不匹配"
        }
    }
}
