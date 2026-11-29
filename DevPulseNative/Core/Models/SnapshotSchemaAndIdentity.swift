import CryptoKit
import Darwin
import Foundation

// MARK: - Schema constants

enum RepositorySnapshotSchema {
    static let version = 3
    static let oldestMigratableVersion = 1

    /// On-disk envelope format version for the metadata header.
    /// Increment when adding new required fields to the header that every
    /// reader must recognise to safely interpret the payload.
    static let storageFormatVersion = 1

    /// Current app version marker written into every committed snapshot.
    static var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
            ?? "0.2.0"
    }

    static let v3HistoryVersionKey = "historySchemaVersion"
}

/// Describes how the persisted payload reached its current representation.
/// Repository-level provenance still decides whether individual Git values are
/// current; this state prevents a recovered or migrated container from being
/// presented as a freshly confirmed snapshot before another successful scan.
enum SharedSnapshotPersistenceState: String, Codable, Equatable {
    case committed
    case migrated
    case recovered
}

/// Lowercase hex encoding of a SHA-256 digest.
///
/// `digest.map { String(format: "%02x", $0) }.joined()` re-enters the C
/// varargs formatter once per byte. Measured on this machine a 32-byte digest
/// costs ~28 µs that way against ~0.26 µs for the digit-table encoding below,
/// which produces the byte-identical string. The slow idiom had been copied
/// into every identifier, checksum and fingerprint in Core; it lives here once
/// so those call sites share one encoding and one cost.
enum DigestHex {
    private static let digits: [UInt8] = Array("0123456789abcdef".utf8)

    static func encode(_ digest: SHA256Digest) -> String {
        digest.withUnsafeBytes { buffer in
            var hex = [UInt8]()
            hex.reserveCapacity(buffer.count * 2)
            for byte in buffer {
                hex.append(digits[Int(byte >> 4)])
                hex.append(digits[Int(byte & 0x0F)])
            }
            return String(decoding: hex, as: UTF8.self)
        }
    }
}

/// Stable repository identity shared by the app, scheduler, and Widget.
///
/// The identity is deliberately based on a canonical filesystem path rather
/// than process-seeded hashing. The version prefix makes future
/// migrations explicit and keeps IDs from older algorithms distinguishable.
enum RepositoryIdentity {
    static let version = 1
    private static let prefix = "repo-v\(version)-"
    private static let homePaths = (
        user: resolvedUserHomeDirectory(),
        sandbox: NSHomeDirectory()
    )
    private static let legacyContainerPrefix = homePaths.user + "/Library/Containers/local.devpulse.app/Data"

    static func isSameOrDescendantPath(_ path: String, of prefix: String) -> Bool {
        let normalizedPrefix: String
        if prefix.count > 1, prefix.hasSuffix("/") {
            normalizedPrefix = String(prefix.dropLast())
        } else {
            normalizedPrefix = prefix
        }
        guard !normalizedPrefix.isEmpty else { return false }
        if normalizedPrefix == "/" {
            return path.hasPrefix("/")
        }
        return path == normalizedPrefix || path.hasPrefix(normalizedPrefix + "/")
    }

    /// Resolve `rawPath` to the canonical form used for repository identity.
    ///
    /// Inside a `CanonicalizationScope` — installed for exactly one refresh by
    /// `withRefreshCanonicalizationScope(_:)` — the result for a given raw
    /// input is reused, so the filesystem work in `computeCanonicalPath(_:)`
    /// runs once per distinct input per refresh instead of once per call site.
    /// Outside a scope this is the unbuffered computation, unchanged.
    static func canonicalPath(_ rawPath: String) -> String {
        guard let scope = activeCanonicalizationScope else {
            return computeCanonicalPath(rawPath)
        }
        return scope.resolve(rawPath) { computeCanonicalPath($0) }
    }

    /// Unbuffered canonicalization. Callers must go through `canonicalPath(_:)`.
    private static func computeCanonicalPath(_ rawPath: String) -> String {
        // Empty or whitespace-only paths cannot be resolved to a real location.
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let expanded: String
        if trimmed == "~" {
            expanded = homePaths.user
        } else if trimmed.hasPrefix("~/") {
            expanded = homePaths.user + String(trimmed.dropFirst(1))
        } else {
            expanded = trimmed
        }

        // Home paths are fixed for this app or Widget process. Existence and
        // symlink resolution below still use the current filesystem.
        let (home, sandboxHome) = homePaths
        let migratedPath: String
        if isSameOrDescendantPath(expanded, of: legacyContainerPrefix) {
            migratedPath = home + String(expanded.dropFirst(legacyContainerPrefix.count))
        } else if sandboxHome != home, isSameOrDescendantPath(expanded, of: sandboxHome) {
            migratedPath = home + String(expanded.dropFirst(sandboxHome.count))
        } else {
            migratedPath = expanded
        }

        let standardized = URL(fileURLWithPath: migratedPath).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: standardized) else {
            return standardized
        }
        return URL(fileURLWithPath: standardized)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }

    private static func resolvedUserHomeDirectory() -> String {
        let candidates: [String?] = [
            passwdHomeDirectory(),
            ProcessInfo.processInfo.environment["HOME"],
            NSHomeDirectory(),
        ]
        for candidate in candidates.compactMap({ $0 }) {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                !trimmed.contains("/Library/Containers/"),
                !trimmed.contains("/Containers/local.devpulse.app/")
            else { continue }
            return trimmed
        }
        let username = NSUserName()
        return username.isEmpty ? "/Users" : "/Users/\(username)"
    }

    // MARK: - Refresh-scoped canonicalization reuse

    /// Task-scoped reuse map for `canonicalPath(_:)`.
    ///
    /// The value is installed either for the dynamic extent of one refresh or
    /// one synchronous post-processing operation, then released on return. It
    /// is never process-lifetime state or shared across processes. Reads outside
    /// those scopes see `nil`, including in the Widget extension.
    @TaskLocal private static var activeCanonicalizationScope: CanonicalizationScope?

    /// Reuse map for resolved canonical paths within one scope.
    ///
    /// `reuseEnabled == false` disables reuse while keeping the counters, which
    /// reproduces the pre-optimization work exactly. It exists so a test can
    /// measure the same scenario with and without reuse through one code path.
    final class CanonicalizationScope: @unchecked Sendable {
        struct Metrics: Equatable {
            /// `canonicalPath(_:)` calls served inside the scope.
            let lookups: Int
            /// Calls that ran `computeCanonicalPath(_:)` (filesystem access).
            let computations: Int
            /// Calls answered from the reuse map instead of recomputing.
            let reuses: Int
            /// Distinct raw inputs the scope was asked to resolve.
            let distinctInputs: Int
        }

        let reuseEnabled: Bool

        private let lock = NSLock()
        private var resolved: [String: String] = [:]
        private var lookups = 0
        private var computations = 0
        private var reuses = 0

        init(reuseEnabled: Bool = true) {
            self.reuseEnabled = reuseEnabled
        }

        var metrics: Metrics {
            lock.lock()
            defer { lock.unlock() }
            return Metrics(
                lookups: lookups,
                computations: computations,
                reuses: reuses,
                distinctInputs: resolved.count)
        }

        func resolve(_ rawPath: String, compute: (String) -> String) -> String {
            lock.lock()
            lookups += 1
            if reuseEnabled, let cached = resolved[rawPath] {
                reuses += 1
                lock.unlock()
                return cached
            }
            computations += 1
            lock.unlock()

            // Compute outside the lock so concurrent callers keep running in
            // parallel. Two callers racing on the same raw input produce the
            // same value, so the last write wins harmlessly.
            let value = compute(rawPath)

            lock.lock()
            resolved[rawPath] = value
            lock.unlock()
            return value
        }
    }

    /// Run `operation` with `scope` installed, overriding any outer scope.
    /// Test/diagnostic entry point for measuring with and without reuse.
    static func withCanonicalizationScope<T>(
        _ scope: CanonicalizationScope,
        _ operation: sending () async -> T
    ) async -> T {
        await $activeCanonicalizationScope.withValue(scope, operation: operation)
    }

    /// Run one synchronous post-processing operation with a short-lived scope.
    /// This keeps reuse local to a single filtering/snapshot operation rather
    /// than extending a refresh scope across MainActor user actions.
    static func withCanonicalizationScopeSync<T>(
        _ scope: CanonicalizationScope,
        _ operation: () -> T
    ) -> T {
        $activeCanonicalizationScope.withValue(scope, operation: operation)
    }

    /// Run one refresh with a canonicalization scope installed.
    /// A nested call inherits the already-installed scope so that exactly one
    /// reuse map is alive per outermost refresh.
    static func withRefreshCanonicalizationScope<T>(
        _ operation: sending () async -> T
    ) async -> T {
        if activeCanonicalizationScope != nil {
            return await operation()
        }
        return await $activeCanonicalizationScope.withValue(
            CanonicalizationScope(),
            operation: operation
        )
    }

    private static func passwdHomeDirectory() -> String? {
        let uid = getuid()
        guard let entry = getpwuid(uid), let home = entry.pointee.pw_dir else { return nil }
        return String(cString: home)
    }

    /// Encode a SHA-256 digest as lowercase hex. See `DigestHex`.
    /// Repository identity is recomputed several times per repository on every
    /// refresh (normalization, identity migration, scope filtering and the scan
    /// itself), so this is one of the app's hotter encodings.
    static func hexDigest(_ digest: SHA256Digest) -> String {
        DigestHex.encode(digest)
    }

    static func id(for rawPath: String) -> String {
        let path = canonicalPath(rawPath)
        let digest = SHA256.hash(data: Data(path.utf8))
        return prefix + hexDigest(digest)
    }

    static func normalize(_ snapshot: RepositorySnapshot) -> RepositorySnapshot {
        let path = canonicalPath(snapshot.path)
        return RepositorySnapshot(
            id: id(for: path),
            name: snapshot.name,
            path: path,
            workspaceKind: snapshot.workspaceKind,
            branch: snapshot.branch,
            status: snapshot.status,
            modifiedFileCount: snapshot.modifiedFileCount,
            addedFileCount: snapshot.addedFileCount,
            deletedFileCount: snapshot.deletedFileCount,
            untrackedFileCount: snapshot.untrackedFileCount,
            stagedFileCount: snapshot.stagedFileCount,
            unstagedFileCount: snapshot.unstagedFileCount,
            conflictedFileCount: snapshot.conflictedFileCount,
            aheadCount: snapshot.aheadCount,
            behindCount: snapshot.behindCount,
            hasUpstream: snapshot.hasUpstream,
            changedFileCount: snapshot.changedFileCount,
            changedFilesPreview: snapshot.changedFilesPreview,
            risk: snapshot.risk,
            lastScannedAt: snapshot.lastScannedAt,
            dataSource: snapshot.resolvedDataSource,
            lastSuccessfulScanAt: snapshot.resolvedLastSuccessfulScanAt,
            lastChangedAt: snapshot.lastChangedAt,
            lastCommitID: snapshot.lastCommitID,
            lastCommitSummary: snapshot.lastCommitSummary,
            lastCommitMetadataAvailable: snapshot.lastCommitMetadataAvailable,
            lastActivityAt: snapshot.lastActivityAt,
            unavailableSince: snapshot.unavailableSince,
            errorMessage: snapshot.errorMessage,
            isPinned: snapshot.isPinned
        )
    }

    static func normalize(_ data: AppGroupData) -> AppGroupData {
        var byPath: [String: RepositorySnapshot] = [:]
        var normalizedIDsByLegacyID: [String: Set<String>] = [:]
        for repository in data.repositories {
            let normalized = normalize(repository)
            normalizedIDsByLegacyID[repository.id, default: []].insert(normalized.id)
            if let existing = byPath[normalized.path] {
                byPath[normalized.path] = mergeDuplicate(existing, normalized)
            } else {
                byPath[normalized.path] = normalized
            }
        }

        var repositories: [RepositorySnapshot] = []
        var seenPaths: Set<String> = []
        for repository in data.repositories {
            let path = canonicalPath(repository.path)
            guard seenPaths.insert(path).inserted, let normalized = byPath[path] else { continue }
            repositories.append(normalized)
        }

        let summary = ScanSummary.build(from: repositories)
        let repositoryIDs = Set(repositories.map(\.id))
        var unavailableSinceByPath: [String: String] = [:]
        for (rawPath, timestamp) in data.repositoryUnavailableSinceByPath ?? [:] {
            let path = canonicalPath(rawPath)
            guard !path.isEmpty else { continue }
            if let existing = unavailableSinceByPath[path],
                let existingDate = DateFormatting.date(from: existing),
                let candidateDate = DateFormatting.date(from: timestamp),
                existingDate <= candidateDate
            {
                continue
            }
            unavailableSinceByPath[path] = timestamp
        }
        let recentActivityEvents = data.recentActivityEvents?.compactMap { event -> ActivityEventSummary? in
            let normalizedID: String
            if repositoryIDs.contains(event.repositoryID) {
                normalizedID = event.repositoryID
            } else if let candidates = normalizedIDsByLegacyID[event.repositoryID],
                candidates.count == 1,
                let migratedID = candidates.first,
                repositoryIDs.contains(migratedID)
            {
                normalizedID = migratedID
            } else {
                return nil
            }
            return event.remappingRepositoryID(to: normalizedID)
        }
        return AppGroupData(
            schemaVersion: data.schemaVersion,
            generatedAt: data.generatedAt,
            writtenAt: data.writtenAt,
            lastSuccessfulRefreshAt: data.lastSuccessfulRefreshAt,
            historySchemaVersion: data.historySchemaVersion,
            historyRecordingEnabled: data.historyRecordingEnabled,
            scanSummary: summary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: unavailableSinceByPath.isEmpty ? nil : unavailableSinceByPath,
            storageRevision: data.storageRevision,
            persistenceState: data.persistenceState,
            pendingItemWidgetSummary: data.pendingItemWidgetSummary,
            isRefreshing: data.isRefreshing,
            discoveryWasIncomplete: data.discoveryWasIncomplete,
            appVersion: data.appVersion,
            storageFormatVersion: data.storageFormatVersion
        )
    }

    private static func mergeDuplicate(
        _ lhs: RepositorySnapshot,
        _ rhs: RepositorySnapshot
    ) -> RepositorySnapshot {
        return RepositorySnapshot(
            id: lhs.id,
            name: lhs.name,
            path: lhs.path,
            workspaceKind: lhs.workspaceKind ?? rhs.workspaceKind,
            branch: lhs.branch,
            status: lhs.status,
            modifiedFileCount: lhs.modifiedFileCount,
            addedFileCount: lhs.addedFileCount,
            deletedFileCount: lhs.deletedFileCount,
            untrackedFileCount: lhs.untrackedFileCount,
            stagedFileCount: lhs.stagedFileCount,
            unstagedFileCount: lhs.unstagedFileCount,
            conflictedFileCount: lhs.conflictedFileCount,
            aheadCount: lhs.aheadCount,
            behindCount: lhs.behindCount,
            hasUpstream: lhs.hasUpstream,
            changedFileCount: lhs.changedFileCount,
            changedFilesPreview: lhs.changedFilesPreview,
            risk: lhs.risk,
            lastScannedAt: lhs.lastScannedAt,
            dataSource: lhs.resolvedDataSource,
            lastSuccessfulScanAt: lhs.resolvedLastSuccessfulScanAt,
            lastChangedAt: lhs.lastChangedAt,
            lastCommitID: lhs.lastCommitID,
            lastCommitSummary: lhs.lastCommitSummary,
            lastCommitMetadataAvailable: lhs.lastCommitMetadataAvailable,
            lastActivityAt: lhs.lastActivityAt,
            unavailableSince: lhs.unavailableSince,
            errorMessage: lhs.errorMessage,
            isPinned: lhs.isPinned || rhs.isPinned
        )
    }
}

struct RepositoryIdentityMigrationResult: Equatable {
    let snapshot: AppGroupData
    let pinnedIDs: Set<String>
    let repositoryIDMigrations: [String: String]
    let changed: Bool
}

enum RepositoryIdentityMigration {
    /// Normalize one persisted snapshot and safely translate pins that can be
    /// unambiguously mapped from legacy ID -> path relationships.
    static func migrate(
        snapshot: AppGroupData,
        pinnedIDs: Set<String>
    ) -> RepositoryIdentityMigrationResult {
        var pathsByLegacyID: [String: Set<String>] = [:]
        for repository in snapshot.repositories {
            let path = RepositoryIdentity.canonicalPath(repository.path)
            pathsByLegacyID[repository.id, default: []].insert(path)
        }

        // A legacy ID that points at multiple working trees cannot tell us
        // which one the user meant to pin. Older snapshots may have copied
        // the same `isPinned` value onto every colliding row, so only trust a
        // row-level pin when that legacy ID resolves to exactly one path.
        var pinsFromSnapshot: Set<String> = []
        for repository in snapshot.repositories where repository.isPinned {
            let path = RepositoryIdentity.canonicalPath(repository.path)
            guard pathsByLegacyID[repository.id]?.count == 1 else { continue }
            pinsFromSnapshot.insert(RepositoryIdentity.id(for: path))
        }

        var migratedPins = pinsFromSnapshot
        var repositoryIDMigrations: [String: String] = [:]
        for (legacyID, paths) in pathsByLegacyID where paths.count == 1 {
            guard let path = paths.first else { continue }
            repositoryIDMigrations[legacyID] = RepositoryIdentity.id(for: path)
        }
        for pinnedID in pinnedIDs {
            guard let paths = pathsByLegacyID[pinnedID], paths.count == 1,
                let path = paths.first
            else {
                // Preserve unknown or ambiguous values. They cannot safely be
                // attached to a new repository identity yet.
                migratedPins.insert(pinnedID)
                continue
            }
            migratedPins.insert(RepositoryIdentity.id(for: path))
        }

        let normalizedSnapshot = RepositoryIdentity.normalize(snapshot)
        let pinnedSnapshot = AppGroupData(
            schemaVersion: normalizedSnapshot.schemaVersion,
            generatedAt: normalizedSnapshot.generatedAt,
            writtenAt: normalizedSnapshot.writtenAt,
            lastSuccessfulRefreshAt: normalizedSnapshot.lastSuccessfulRefreshAt,
            historySchemaVersion: normalizedSnapshot.historySchemaVersion,
            historyRecordingEnabled: normalizedSnapshot.historyRecordingEnabled,
            scanSummary: normalizedSnapshot.scanSummary,
            repositories: normalizedSnapshot.repositories.map { repository in
                var copy = repository
                copy.isPinned = migratedPins.contains(repository.id)
                return copy
            },
            recentActivityEvents: normalizedSnapshot.recentActivityEvents,
            repositoryUnavailableSinceByPath: normalizedSnapshot.repositoryUnavailableSinceByPath,
            storageRevision: normalizedSnapshot.storageRevision,
            persistenceState: normalizedSnapshot.persistenceState,
            pendingItemWidgetSummary: normalizedSnapshot.pendingItemWidgetSummary,
            isRefreshing: normalizedSnapshot.isRefreshing,
            discoveryWasIncomplete: normalizedSnapshot.discoveryWasIncomplete,
            appVersion: normalizedSnapshot.appVersion,
            storageFormatVersion: normalizedSnapshot.storageFormatVersion
        )

        return RepositoryIdentityMigrationResult(
            snapshot: pinnedSnapshot,
            pinnedIDs: migratedPins,
            repositoryIDMigrations: repositoryIDMigrations,
            changed: pinnedSnapshot != snapshot || migratedPins != pinnedIDs
        )
    }
}
