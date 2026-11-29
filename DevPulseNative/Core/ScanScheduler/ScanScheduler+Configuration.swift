import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

extension ScanScheduler {
    // MARK: - Pins

    func applyPins(_ data: AppGroupData) -> AppGroupData {
        applyPins(data, using: RepositoryIdentity.CanonicalizationScope())
    }

    /// Apply ignore filtering, identity migration, pin state and ordering.
    ///
    /// `scope` is the canonical-path reuse map for this derivation. Callers
    /// that perform several derivations over one payload — the scan-completion
    /// sequence and every shared-snapshot sync sequence — pass one map to all
    /// of them, because those derivations ask about the same repository paths
    /// and a map per derivation only repeated the same filesystem resolution.
    /// Each map's lifetime is exactly the sequence that owns it.
    func applyPins(
        _ data: AppGroupData,
        using scope: RepositoryIdentity.CanonicalizationScope
    ) -> AppGroupData {
        RepositoryIdentity.withCanonicalizationScopeSync(scope) {
            let scopedData = RepositoryScope.filtering(
                data,
                excluding: ignoredRepositoryPaths
            )
            let migration = RepositoryIdentityMigration.migrate(
                snapshot: scopedData,
                pinnedIDs: pinnedRepoIDs
            )
            if migration.pinnedIDs != pinnedRepoIDs {
                pinnedRepoIDs = migration.pinnedIDs
            }
            let pinnedIDs = migration.pinnedIDs
            var repos = migration.snapshot.repositories.map { repo -> RepositorySnapshot in
                var copy = repo
                copy.isPinned = pinnedIDs.contains(repo.id)
                return copy
            }
            repos = RepositorySorter.sort(repos)

            return AppGroupData(
                schemaVersion: migration.snapshot.schemaVersion,
                generatedAt: migration.snapshot.generatedAt,
                writtenAt: migration.snapshot.writtenAt,
                lastSuccessfulRefreshAt: migration.snapshot.lastSuccessfulRefreshAt,
                historySchemaVersion: migration.snapshot.historySchemaVersion,
                historyRecordingEnabled: migration.snapshot.historyRecordingEnabled,
                scanSummary: migration.snapshot.scanSummary,
                repositories: repos,
                recentActivityEvents: migration.snapshot.recentActivityEvents,
                repositoryUnavailableSinceByPath: migration.snapshot.repositoryUnavailableSinceByPath,
                storageRevision: migration.snapshot.storageRevision,
                persistenceState: migration.snapshot.persistenceState,
                pendingItemWidgetSummary: migration.snapshot.pendingItemWidgetSummary,
                isRefreshing: migration.snapshot.isRefreshing,
                discoveryWasIncomplete: migration.snapshot.discoveryWasIncomplete,
                appVersion: migration.snapshot.appVersion,
                storageFormatVersion: migration.snapshot.storageFormatVersion
            )
        }
    }

    func togglePin(repoID: String) {
        var current = pinnedRepoIDs
        if current.contains(repoID) {
            current.remove(repoID)
        } else {
            current.insert(repoID)
        }
        pinnedRepoIDs = current
        let updated = applyPins(lastResult)
        lastResult = updated
        syncSharedSnapshot(from: updated, reason: "pin toggle")
    }

    func cleanupRemovedRepositoryPins(previous: AppGroupData, current: AppGroupData) {
        let removedIDs = Set(previous.repositories.map(\.id))
            .subtracting(current.repositories.map(\.id))
        guard !removedIDs.isEmpty else { return }
        var pins = pinnedRepoIDs
        pins.subtract(removedIDs)
        pinnedRepoIDs = pins
    }

    // MARK: - Ignored repositories

    func ignoreRepository(path: String) {
        let canonicalPath = RepositoryIdentity.canonicalPath(path)
        guard !canonicalPath.isEmpty,
            !ignoredRepositoryPaths.contains(canonicalPath)
        else { return }

        let previousSnapshot = lastResult
        ignoredRepositories = (ignoredRepositories + [IgnoredRepository(path: canonicalPath)])
            .sorted { $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending }
        persistIgnoredRepositories()

        var pins = pinnedRepoIDs
        pins.remove(RepositoryIdentity.id(for: canonicalPath))
        pinnedRepoIDs = pins
        lastDiscoveredRepositoryPaths = lastDiscoveredRepositoryPaths.filter {
            RepositoryIdentity.canonicalPath($0) != canonicalPath
        }

        let scoped = applyPins(lastResult)
        lastResult = recordActivityEvents(
            previous: previousSnapshot,
            current: scoped,
            observedAt: DateFormatting.nowISO()
        )
        syncSharedSnapshot(
            from: lastResult,
            previousSnapshot: previousSnapshot,
            reason: "repository ignored"
        )
        scanNow(forceRepositoryDiscovery: true, source: .configuration)
    }

    func restoreIgnoredRepository(path: String) {
        let canonicalPath = RepositoryIdentity.canonicalPath(path)
        let restored = ignoredRepositories.filter {
            RepositoryIdentity.canonicalPath($0.path) != canonicalPath
        }
        guard restored.count != ignoredRepositories.count else { return }

        ignoredRepositories = restored
        persistIgnoredRepositories()
        // A forced discovery walks the existing roots, so users never need to
        // re-add a scan directory when restoring a repository.
        scanNow(forceRepositoryDiscovery: true, source: .configuration)
    }

    func loadIgnoredRepositories() {
        let defaults = AppGroupStore.defaults
        let archive: IgnoredRepositoryArchive
        if let data = defaults?.data(forKey: ignoredRepositoriesKey),
            let decoded = try? JSONDecoder().decode(IgnoredRepositoryArchive.self, from: data)
        {
            archive = decoded
        } else {
            archive = IgnoredRepositoryArchive(
                paths: defaults?.stringArray(forKey: legacyIgnoredRepositoryPathsKey) ?? []
            )
        }

        ignoredRepositories = archive.paths.map(IgnoredRepository.init(path:))
            .sorted { $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending }
        persistIgnoredRepositories()
        defaults?.removeObject(forKey: legacyIgnoredRepositoryPathsKey)
    }

    private func persistIgnoredRepositories() {
        let archive = IgnoredRepositoryArchive(paths: ignoredRepositories.map(\.path))
        guard let data = try? JSONEncoder().encode(archive) else { return }
        AppGroupStore.defaults?
            .set(data, forKey: ignoredRepositoriesKey)
    }

    // MARK: - Config persistence

    private func persistScanLocations() {
        guard let data = try? JSONEncoder().encode(scanLocationConfiguration) else { return }
        AppGroupStore.defaults?
            .set(data, forKey: scanLocationsKey)
    }

    func loadConfig() {
        guard
            let data = AppGroupStore.defaults?
                .data(forKey: configKey),
            let decoded = try? JSONDecoder().decode(ScanConfig.self, from: data)
        else {
            configLoadedFromPersistence = false
            config = defaultScanConfig()
            return
        }
        configLoadedFromPersistence = true
        config = normalizeConfig(decoded)

        // Load last interval
        if let saved = AppGroupStore.defaults?
            .double(forKey: lastScanIntervalKey), saved >= 300
        {
            scanIntervalSeconds = saved
        }
    }

    func loadScanDirectories() {
        if let data = AppGroupStore.defaults?.data(forKey: scanLocationsKey),
            let decoded = try? JSONDecoder().decode(ScanLocationConfiguration.self, from: data)
        {
            scanLocationConfiguration = ScanLocationConfiguration(
                enabledBuiltInPaths: Set(
                    decoded.enabledBuiltInPaths.map(ScanLocationProvider.normalizePersistedPath).filter(
                        ScanLocationProvider.isBuiltInPath)),
                customDirectories: sanitizeScanDirectories(decoded.customDirectories)
            )
            scanRootAccessWarning = scanRoots().warning
            return
        }
        let configuredBuiltIns = config.enabledBuiltInPaths
            .map(ScanLocationProvider.normalizePersistedPath)
        let customDirectories: [CustomScanDirectory]
        if let data = AppGroupStore.defaults?
            .data(forKey: scanDirectoriesKey),
            let decoded = try? JSONDecoder().decode([CustomScanDirectory].self, from: data)
        {
            let sanitized = sanitizeScanDirectories(decoded)
            let builtInPaths = Set(sanitized.map(\.path).filter(ScanLocationProvider.isBuiltInPath))
            customDirectories = sanitized.filter { !ScanLocationProvider.isBuiltInPath($0.path) }
            config.enabledBuiltInPaths = ScanSchedulerPolicy.migratedBuiltInPaths(
                configWasLoaded: configLoadedFromPersistence,
                configuredBuiltIns: Set(configuredBuiltIns),
                directoryBuiltIns: builtInPaths,
                defaultBuiltIns: ScanLocationProvider.builtInAbsoluteSet
            )
        } else {
            customDirectories = sanitizeScanDirectories(
                config.customPaths.map { CustomScanDirectory(path: $0, bookmarkData: nil) }
            )
            if !configLoadedFromPersistence && configuredBuiltIns.isEmpty && config.customPaths.isEmpty {
                config.enabledBuiltInPaths = ScanLocationProvider.builtInAbsoluteSet
            } else {
                config.enabledBuiltInPaths = Set(configuredBuiltIns)
            }
        }

        scanLocationConfiguration = ScanLocationConfiguration(
            enabledBuiltInPaths: config.enabledBuiltInPaths,
            customDirectories: customDirectories
        )
        scanRootAccessWarning = scanRoots().warning
        persistScanLocations()
    }

    // MARK: - Enabled toggles

    func isBuiltInEnabled(path: String) -> Bool {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        return scanLocationConfiguration.enabledBuiltInPaths.contains(normalized)
    }

    func toggleBuiltIn(path: String, enabled: Bool) {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        var updated = scanLocationConfiguration
        if enabled {
            updated.enabledBuiltInPaths.insert(normalized)
        } else {
            updated.enabledBuiltInPaths.remove(normalized)
        }
        guard updated != scanLocationConfiguration else { return }
        scanLocationConfiguration = updated
        persistScanLocations()
        scanRootAccessWarning = scanRoots().warning
        requestLocationRefresh()
    }

    @discardableResult
    func addCustomPath(_ path: String) -> Bool {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            scanRootAccessWarning = "请输入有效的扫描目录路径。"
            return false
        }

        let expanded = ScanLocationProvider.canonicalExistingFilePath(path)
        guard !ScanLocationProvider.isBuiltInPath(expanded) else {
            toggleBuiltIn(path: expanded, enabled: true)
            return true
        }
        guard !isAppContainerPath(expanded) else {
            scanRootAccessWarning = "不能把 DevPulse 自己的沙盒容器当作扫描目录，请选择真实的用户目录。"
            return false
        }
        guard isAccessibleScanRoot(expanded) else {
            scanRootAccessWarning = "所选路径不存在、不是文件夹或当前无法访问，请选择可访问的目录。"
            return false
        }
        if let existingIndex = scanLocationConfiguration.customDirectories.firstIndex(where: { $0.path == expanded }) {
            if scanLocationConfiguration.customDirectories[existingIndex].bookmarkData == nil,
                let refreshed = bookmarkData(for: URL(fileURLWithPath: expanded))
            {
                scanLocationConfiguration.customDirectories[existingIndex] = CustomScanDirectory(
                    id: scanLocationConfiguration.customDirectories[existingIndex].id,
                    path: expanded,
                    bookmarkData: refreshed
                )
                persistScanLocations()
                requestLocationRefresh()
            }
            scanRootAccessWarning = nil
            return true
        }

        let bookmarkData = bookmarkData(for: URL(fileURLWithPath: expanded))
        let provisionalEntry = CustomScanDirectory(path: expanded, bookmarkData: bookmarkData)
        let entry = CustomScanDirectory(
            path: ScanLocationProvider.canonicalExistingFilePath(resolvedURL(for: provisionalEntry)?.path ?? expanded),
            bookmarkData: bookmarkData
        )
        scanLocationConfiguration.customDirectories.append(entry)
        scanRootAccessWarning = nil
        persistScanLocations()
        requestLocationRefresh()
        return true
    }

    func removeCustomPath(_ path: String) {
        let normalized = ScanLocationProvider.canonicalExistingFilePath(path)
        scanLocationConfiguration.customDirectories.removeAll { $0.path == normalized }
        persistScanLocations()
        requestLocationRefresh()
    }

    private func requestLocationRefresh() {
        submitScanRequest(
            forceRepositoryDiscovery: true,
            source: .configuration,
            coalescingNanoseconds: Self.refreshCoalescingNanoseconds
        )
    }

    private func normalizeConfig(_ config: ScanConfig) -> ScanConfig {
        var normalized = config
        // Keep a configured custom path even while it is temporarily
        // inaccessible. Dropping it here makes a revoked permission or
        // unmounted volume impossible to recover from without re-adding it;
        // the scan-root resolver will surface the access warning and retry it
        // after the path becomes available again.
        var existingRoots: [String] = []
        var seenRoots = Set<String>()
        for rawPath in config.customPaths {
            let normalizedPath = ScanLocationProvider.normalizePersistedPath(rawPath)
            guard !normalizedPath.isEmpty,
                !isAppContainerPath(normalizedPath),
                !ScanLocationProvider.isBuiltInPath(normalizedPath),
                seenRoots.insert(normalizedPath).inserted
            else {
                continue
            }
            existingRoots.append(normalizedPath)
        }
        let enabledBuiltIns = config.enabledBuiltInPaths
            .map(ScanLocationProvider.normalizePersistedPath)
            .filter(ScanLocationProvider.isBuiltInPath)
        normalized.enabledBuiltInPaths = Set(enabledBuiltIns)
        normalized.customPaths = existingRoots
        return normalized
    }

    private func defaultScanConfig() -> ScanConfig {
        var defaultConfig = ScanConfig.default
        defaultConfig.enabledBuiltInPaths = ScanLocationProvider.builtInAbsoluteSet
        return defaultConfig
    }

    func scanConfigForExecution() -> ScanConfig {
        var executionConfig = config
        executionConfig.enabledBuiltInPaths = scanLocationConfiguration.enabledBuiltInPaths
        executionConfig.customPaths = scanLocationConfiguration.customDirectories.map(\.path)
        return executionConfig
    }

    private func sanitizeScanDirectories(_ directories: [CustomScanDirectory]) -> [CustomScanDirectory] {
        var sanitized: [CustomScanDirectory] = []
        var inaccessibleCount = 0
        var containerCount = 0

        for directory in directories {
            let normalizedPath = ScanLocationProvider.canonicalExistingFilePath(
                resolvedURL(for: directory)?.path ?? directory.path)
            if isAppContainerPath(normalizedPath) {
                containerCount += 1
            } else {
                let accessible = isAccessibleScanRoot(normalizedPath)
                if !accessible { inaccessibleCount += 1 }
                let bookmarkData =
                    directory.bookmarkData
                    ?? (accessible ? bookmarkData(for: URL(fileURLWithPath: normalizedPath)) : nil)
                sanitized.append(
                    CustomScanDirectory(id: directory.id, path: normalizedPath, bookmarkData: bookmarkData))
            }
        }

        if containerCount > 0 {
            scanRootAccessWarning = "检测到旧的沙盒容器路径，已自动忽略。请确认扫描目录仍指向你的真实仓库根目录。"
        } else if inaccessibleCount > 0 {
            scanRootAccessWarning = "部分目录权限失效，请在 Settings 重新授权。"
        }

        return Array(Dictionary(grouping: sanitized, by: \.path).values.compactMap { $0.first })
            .sorted { $0.path < $1.path }
    }

    func resolvedURL(for directory: CustomScanDirectory) -> URL? {
        if let bookmarkData = directory.bookmarkData {
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
            else {
                return nil
            }
            let resolvedPath = ScanLocationProvider.canonicalExistingFilePath(url.path)
            if stale || resolvedPath != RepositoryIdentity.canonicalPath(directory.path) {
                let refreshed = self.bookmarkData(for: url) ?? bookmarkData
                updateBookmark(
                    for: directory.path,
                    resolvedPath: resolvedPath,
                    with: refreshed
                )
            }
            return url
        }

        return FileManager.default.fileExists(atPath: directory.path) ? URL(fileURLWithPath: directory.path) : nil
    }

    func isAccessibleScanRoot(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
            isDir.boolValue
        else {
            return false
        }
        return true
    }

    private func bookmarkData(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func updateBookmark(for path: String, resolvedPath: String, with data: Data) {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        guard let index = scanLocationConfiguration.customDirectories.firstIndex(where: { $0.path == normalized })
        else { return }
        scanLocationConfiguration.customDirectories[index] = CustomScanDirectory(
            id: scanLocationConfiguration.customDirectories[index].id,
            path: RepositoryIdentity.canonicalPath(resolvedPath),
            bookmarkData: data
        )
        scanLocationConfiguration.customDirectories = sanitizeScanDirectories(
            scanLocationConfiguration.customDirectories
        )
        persistScanLocations()
    }

    private func isAppContainerPath(_ path: String) -> Bool {
        ScanLocationProvider.isLikelySandboxContainerPath(path)
    }

    var shouldRunImmediateStartupScan: Bool {
        if requiresStartupScopeRefresh { return true }
        guard refreshPhase != .failure, refreshPhase != .degraded else { return true }
        guard !lastResult.repositories.isEmpty else { return true }

        switch RefreshStatusFormatter.freshness(for: lastSuccessfulRefreshAt) {
        case .fresh:
            return false
        case .stale, .expired, .unknown:
            return true
        }
    }

    var lastRepositoryDiscoveryAt: Date? {
        get {
            AppGroupStore.defaults?
                .object(forKey: lastRepositoryDiscoveryAtKey) as? Date
        }
        set {
            AppGroupStore.defaults?
                .set(newValue, forKey: lastRepositoryDiscoveryAtKey)
        }
    }

    var lastDiscoveredRepositoryPaths: [String] {
        get {
            let defaults = AppGroupStore.defaults
            let raw = defaults?.stringArray(forKey: lastDiscoveredRepositoryPathsKey) ?? []
            // `ignoredRepositoryPaths` canonicalizes every ignored path against
            // the filesystem, so it is read once per access rather than once per
            // discovered path. Reading it inside the filter below made this
            // accessor cost O(discovered x ignored) path resolutions instead of
            // O(discovered + ignored).
            let ignored = ignoredRepositoryPaths
            let normalized = Array(Set(raw.map(RepositoryIdentity.canonicalPath)))
                .filter { !ignored.contains($0) }
                .sorted()
            if normalized != raw {
                defaults?.set(normalized, forKey: lastDiscoveredRepositoryPathsKey)
            }
            return normalized
        }
        set {
            let ignored = ignoredRepositoryPaths
            let normalized = Array(Set(newValue.map(RepositoryIdentity.canonicalPath)))
                .filter { !ignored.contains($0) }
                .sorted()
            AppGroupStore.defaults?
                .set(normalized, forKey: lastDiscoveredRepositoryPathsKey)
        }
    }

    var lastRepositoryDiscoveryScanRootsSignature: String? {
        get {
            AppGroupStore.defaults?
                .string(forKey: lastRepositoryDiscoveryScanRootsKey)
        }
        set {
            AppGroupStore.defaults?
                .set(newValue, forKey: lastRepositoryDiscoveryScanRootsKey)
        }
    }

    func suggestedNextSteps(from issues: [String]) -> [String] {
        if issues.isEmpty {
            if diagnostics.scanRoots.isEmpty {
                return ["在 Settings 添加至少一个真实的仓库根目录，然后执行 Rescan。"]
            }
            return ["当前链路看起来正常；如果 Widget 未立即变化，等待 macOS 刷新时间线或手动重新添加 Widget。"]
        }

        var steps: [String] = []

        if issues.contains(where: { $0.contains("沙盒容器路径") }) {
            steps.append("把扫描目录从 DevPulse 容器路径改回 `/Users/...` 下的真实目录。")
        }
        if issues.contains(where: { $0.contains("权限") || $0.contains("unavailable") }) {
            steps.append("在 Settings 重新选择扫描目录，确认目录可读且 App Group entitlement 生效。")
        }
        if issues.contains(where: { $0.contains("快照") || $0.contains("snapshot") }) {
            steps.append("先执行一次 Rescan，再检查 Diagnostics 里的 shared write、widget snapshot 和 reload requested。")
        }
        if issues.contains(where: { $0.contains("decode") || $0.contains("schema") }) {
            steps.append("删除损坏的共享快照后重新扫描，确认 App 与 Widget 使用同一份 schema。")
        }

        if steps.isEmpty {
            steps.append("根据 Diagnostics 的失败项重新执行一次 Rescan，并核对扫描目录、App Group 和共享快照文件路径。")
        }

        return steps
    }

    func makeSelfCheckReport() -> ScanSelfCheckReport {
        ScanSelfCheckReport(
            success: refreshPhase == .success
                && diagnostics.validationIssues.isEmpty
                && diagnostics.sharedDataWriteError == nil
                && diagnostics.sharedDataReadError == nil
                && diagnostics.widgetSnapshotReadError == nil,
            refreshPhase: refreshPhase,
            snapshotStoreState: diagnostics.lastSnapshotStoreState,
            widgetReloadState: diagnostics.lastWidgetReloadState,
            generatedAt: diagnostics.lastGeneratedAt,
            writtenAt: diagnostics.lastWrittenAt,
            reloadRequestedAt: diagnostics.lastReloadRequestedAt,
            sharedReadError: diagnostics.sharedDataReadError,
            sharedWriteError: diagnostics.sharedDataWriteError,
            widgetSnapshotReadError: diagnostics.widgetSnapshotReadError,
            validationIssues: diagnostics.validationIssues,
            repositoryCount: lastResult.repositories.count,
            scanMetrics: lastScanMetrics
        )
    }
}
