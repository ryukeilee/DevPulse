import Foundation

// MARK: - Repository scan scope

struct IgnoredRepository: Identifiable, Equatable {
    let path: String

    var id: String { RepositoryIdentity.id(for: path) }
    var name: String { (path as NSString).lastPathComponent }
    var displayPath: String { RepositoryPathPresentation.compactPath(path) }
}

struct IgnoredRepositoryArchive: Codable, Equatable {
    static let currentVersion = 1

    let version: Int
    let paths: [String]

    init(version: Int = IgnoredRepositoryArchive.currentVersion, paths: [String]) {
        self.version = version
        self.paths = Self.normalizedPaths(paths)
    }

    init(from decoder: Decoder) throws {
        if let legacyPaths = try? decoder.singleValueContainer().decode([String].self) {
            self.init(paths: legacyPaths)
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version =
            try container.decodeIfPresent(Int.self, forKey: .version)
            ?? container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? Self.currentVersion
        let paths =
            try container.decodeIfPresent([String].self, forKey: .paths)
            ?? container.decodeIfPresent([String].self, forKey: .ignoredRepositoryPaths)
            ?? []
        self.init(version: version, paths: paths)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(paths, forKey: .paths)
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case schemaVersion
        case paths
        case ignoredRepositoryPaths
    }

    private static func normalizedPaths(_ paths: [String]) -> [String] {
        Array(Set(paths.map(RepositoryIdentity.canonicalPath).filter { !$0.isEmpty })).sorted()
    }
}

enum RepositoryPathPresentation {
    static func compactPath(_ rawPath: String) -> String {
        let path = RepositoryIdentity.canonicalPath(rawPath)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if RepositoryIdentity.isSameOrDescendantPath(path, of: home) {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}

enum RepositoryScope {
    static func canonicalPathSet(_ paths: some Sequence<String>) -> Set<String> {
        Set(paths.map(RepositoryIdentity.canonicalPath).filter { !$0.isEmpty })
    }

    static func contains(_ path: String, in canonicalPaths: Set<String>) -> Bool {
        canonicalPaths.contains(RepositoryIdentity.canonicalPath(path))
    }

    static func filtering(_ data: AppGroupData, excluding ignoredPaths: Set<String>) -> AppGroupData {
        let canonicalIgnored = canonicalPathSet(ignoredPaths)
        guard !canonicalIgnored.isEmpty else { return RepositoryIdentity.normalize(data) }

        let repositories = data.repositories.filter {
            !contains($0.path, in: canonicalIgnored)
        }
        let unavailability = data.repositoryUnavailableSinceByPath?.filter {
            !contains($0.key, in: canonicalIgnored)
        }
        let repositoryIDs = Set(repositories.map { RepositoryIdentity.id(for: $0.path) })
        let filtered = AppGroupData(
            schemaVersion: data.schemaVersion,
            generatedAt: data.generatedAt,
            writtenAt: data.writtenAt,
            lastSuccessfulRefreshAt: data.lastSuccessfulRefreshAt,
            historySchemaVersion: data.historySchemaVersion,
            historyRecordingEnabled: data.historyRecordingEnabled,
            scanSummary: ScanSummary.build(from: repositories),
            repositories: repositories,
            recentActivityEvents: data.recentActivityEvents?.filter {
                repositoryIDs.contains($0.repositoryID)
            },
            repositoryUnavailableSinceByPath: unavailability,
            storageRevision: data.storageRevision,
            persistenceState: data.persistenceState,
            pendingItemWidgetSummary: data.pendingItemWidgetSummary,
            isRefreshing: data.isRefreshing,
            discoveryWasIncomplete: data.discoveryWasIncomplete,
            appVersion: data.appVersion,
            storageFormatVersion: data.storageFormatVersion
        )
        return RepositoryIdentity.normalize(filtered)
    }
}

enum SharedSnapshotLocation {
    static let appGroupIdentifier = "group.local.devpulse"
    static let fileName = "repositories.json"

    /// Environment variable used by the test harness to redirect all shared
    /// storage into a scratch directory. Absent during normal app execution.
    private static let containerPathOverrideKey = "DEVPULSE_APP_GROUP_CONTAINER_PATH"

    /// App Group container directory for `identifier`. The real group lookup is
    /// replaced by the override path only for the real App Group identifier, so
    /// code that deliberately probes a non-existent group still sees `nil`.
    static func containerURL(forGroupIdentifier identifier: String) -> URL? {
        if identifier == appGroupIdentifier,
            let path = ProcessInfo.processInfo.environment[containerPathOverrideKey],
            !path.isEmpty
        {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: identifier
        )
    }

    /// App Group container directory, or `nil` when the group is unavailable.
    static var containerURL: URL? {
        containerURL(forGroupIdentifier: appGroupIdentifier)
    }

    /// Environment variable used by the test harness to redirect the App Group
    /// preferences domain into a scratch suite. Absent during normal execution.
    private static let defaultsSuiteOverrideKey = "DEVPULSE_APP_GROUP_DEFAULTS_SUITE"

    /// Preferences suite that backs the App Group keys.
    static var defaultsSuiteName: String {
        if let suite = ProcessInfo.processInfo.environment[defaultsSuiteOverrideKey],
            !suite.isEmpty
        {
            return suite
        }
        return appGroupIdentifier
    }

    /// Preferences domain shared between the app and the widget.
    static var defaults: UserDefaults? {
        UserDefaults(suiteName: defaultsSuiteName)
    }
}

enum WidgetIdentity {
    static let kind = "DevPulseWidget"
}
