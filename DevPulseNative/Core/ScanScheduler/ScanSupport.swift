import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

actor ActivityEventSaveQueue {
    func save(
        _ events: [ActivityEvent],
        using store: ActivityEventStore
    ) -> Result<[ActivityEvent], ActivityEventStoreError> {
        store.save(events)
    }
}

enum StartupRestoreDetailBuilder {
    static func build(
        source: SharedSnapshotReadSource,
        persistenceState: SharedSnapshotPersistenceState,
        repositoryCount: Int
    ) -> String {
        switch (source, persistenceState) {
        case (.primary, .committed):
            return "启动时已恢复 \(repositoryCount) 个仓库的共享快照。"
        case (.migratedPrimary, .migrated):
            return "启动时已迁移旧版共享快照，并保守恢复 \(repositoryCount) 个仓库。"
        case (.migratedPrimary, .recovered):
            return "原共享快照不可用，启动时已重建空白恢复快照，等待重新扫描确认。"
        case (.backup, .recovered):
            return "主快照不可用，启动时已从最后验证备份恢复 \(repositoryCount) 个仓库；等待重新扫描确认。"
        case (.primary, .recovered):
            return "启动时已读取恢复快照，仓库状态待重新扫描确认。"
        default:
            return "启动时已读取共享快照，仓库状态待重新扫描确认。"
        }
    }
}

/// Shared synchronous root collection. Bookmark side effects remain with the
/// caller; no caching or security-scope lifetime changes are introduced here.
enum ScanRootResolver {
    enum WarningContext { case settings, scan }

    static func resolve(
        _ configuration: ScanLocationConfiguration,
        warningContext: WarningContext,
        resolveCustomURL: (CustomScanDirectory) -> URL?
    ) -> (roots: [String], warning: String?) {
        assemble(configuration, warningContext: warningContext) { index in
            resolveCustomURL(configuration.customDirectories[index])
        }
    }

    /// Resolves the custom-directory URLs with bounded concurrency and then
    /// assembles exactly like `resolve`. Each resolution is a synchronous XPC
    /// round trip to the bookmark agent, so a small pool overlaps the waits.
    ///
    /// Only the *timing* of the resolutions changes: every resolved URL is put
    /// back at its original index and the shared assembly walks the original
    /// order, so the root set, its order, the counters and the warning text are
    /// identical to the sequential path. Read-only resolution only — bookmark
    /// refresh/persist stays with the caller's sequential path.
    static func resolveConcurrently(
        _ configuration: ScanLocationConfiguration,
        warningContext: WarningContext,
        maximumConcurrentResolutions: Int = maximumConcurrentBookmarkResolutions,
        resolveCustomURL: @escaping @Sendable (CustomScanDirectory) -> URL?
    ) async -> (roots: [String], warning: String?) {
        let directories = configuration.customDirectories
        guard directories.count > 1 else {
            return resolve(configuration, warningContext: warningContext, resolveCustomURL: resolveCustomURL)
        }
        // A non-positive width must degrade to the sequential path rather than
        // skipping every fill iteration, which would return an all-nil buffer.
        let width = max(1, min(maximumConcurrentResolutions, directories.count))
        let resolvedURLs: [URL?] = await withTaskGroup(of: (offset: Int, url: URL?).self) { group in
            var buffer = [URL?](repeating: nil, count: directories.count)
            var pending = 0
            while pending < width {
                let offset = pending
                group.addTask { (offset, resolveCustomURL(directories[offset])) }
                pending += 1
            }
            while let finished = await group.next() {
                buffer[finished.offset] = finished.url
                if pending < directories.count {
                    let offset = pending
                    group.addTask { (offset, resolveCustomURL(directories[offset])) }
                    pending += 1
                }
            }
            return buffer
        }
        return assemble(configuration, warningContext: warningContext) { index in
            resolvedURLs[index]
        }
    }

    /// Concurrency width for security-scoped bookmark resolution. Bounded so the
    /// blocking XPC waits cannot saturate the cooperative pool or starve the UI.
    static let maximumConcurrentBookmarkResolutions = 6

    private static func assemble(
        _ configuration: ScanLocationConfiguration,
        warningContext: WarningContext,
        customURLAtIndex: (Int) -> URL?
    ) -> (roots: [String], warning: String?) {
        let enabledBuiltIns = ScanLocationProvider.builtInLocations
            .map(ScanLocationProvider.expandTilde)
            .filter { configuration.enabledBuiltInPaths.contains($0) }
        var roots: [String] = []
        var inaccessibleCount = 0
        var containerCount = 0

        func append(_ rawPath: String) {
            let path = ScanLocationProvider.canonicalExistingFilePath(rawPath)
            guard !ScanLocationProvider.isLikelySandboxContainerPath(path) else {
                containerCount += 1
                return
            }
            var isDirectory: ObjCBool = false
            if !(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                inaccessibleCount += 1
            }
            // Retain unavailable roots so a later scan can recover automatically.
            roots.append(path)
        }

        enabledBuiltIns.forEach(append)
        for (index, directory) in configuration.customDirectories.enumerated() {
            append(customURLAtIndex(index)?.path ?? directory.path)
        }

        let deduped = Array(Set(roots)).sorted()
        let warning: String?
        if deduped.isEmpty {
            warning =
                warningContext == .settings
                ? "未发现可用的扫描目录。请在 Settings 启用一个默认目录或添加真实的仓库根目录后再刷新。"
                : "没有找到可用的扫描目录。请在设置中添加一个真实的仓库根目录。"
        } else if containerCount > 0 {
            warning = "检测到沙盒容器路径，已忽略。请把扫描目录改回真实用户目录。"
        } else if inaccessibleCount > 0 {
            warning =
                warningContext == .settings
                ? "部分目录权限失效，请在 Settings 重新授权。"
                : "部分目录权限失效，请在设置中重新授权。"
        } else {
            warning = nil
        }
        return (deduped, warning)
    }
}
