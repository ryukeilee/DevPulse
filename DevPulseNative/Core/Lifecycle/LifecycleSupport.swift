import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

// ══════════════════════════════════════════════════════════════════════
//  MARK: - AppGroupData Extensions (version helpers)
// ══════════════════════════════════════════════════════════════════════

extension AppGroupData {
    /// Embed the current app version and storage format version.
    func withLifecycleMetadata(
        schemaVersion: Int = RepositorySnapshotSchema.version,
        generatedAt: String,
        writtenAt: String?,
        lastSuccessfulRefreshAt: String?,
        storageRevision: UInt64,
        persistenceState: SharedSnapshotPersistenceState,
        appVersion: String = RepositorySnapshotSchema.currentAppVersion,
        storageFormatVersion: Int = UnifiedLifecycleSchema.storageFormatVersion
    ) -> AppGroupData {
        AppGroupData(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            writtenAt: writtenAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            historySchemaVersion: nil,
            historyRecordingEnabled: nil,
            scanSummary: scanSummary,
            repositories: repositories,
            recentActivityEvents: recentActivityEvents,
            repositoryUnavailableSinceByPath: repositoryUnavailableSinceByPath,
            storageRevision: storageRevision,
            persistenceState: persistenceState,
            pendingItemWidgetSummary: pendingItemWidgetSummary,
            isRefreshing: nil,
            appVersion: appVersion,
            storageFormatVersion: storageFormatVersion
        )
    }
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Bounded Recovery Context
// ══════════════════════════════════════════════════════════════════════

/// Provides a bounded execution context for recovery operations.
///
/// All file checks, data migration, integrity validation, and recovery
/// operations run within this context, which enforces:
/// - Total time budget
/// - Per-operation timeout
/// - Off-main-thread execution
/// - Resource usage limits (future: CPU/memory monitoring)
struct BoundedRecoveryContext {
    let totalBudget: TimeInterval
    let operationTimeout: TimeInterval

    static let `default` = BoundedRecoveryContext(
        totalBudget: 10.0,
        operationTimeout: 3.0
    )

    static let startup = BoundedRecoveryContext(
        totalBudget: 5.0,
        operationTimeout: 2.0
    )

    static let widget = BoundedRecoveryContext(
        totalBudget: 3.0,
        operationTimeout: 1.0
    )

    /// Run a recovery operation within this context.
    /// Returns `.success` if the operation completed, `.timeout` if it exceeded
    /// the per-operation timeout, `.budgetExceeded` if total budget is depleted.
    func run<T: Sendable>(
        operation: @Sendable @escaping () async throws -> T,
        deadline: inout TimeInterval?
    ) async -> BoundedResult<T> {
        let now = ProcessInfo.processInfo.systemUptime
        if deadline == nil {
            deadline = now + max(0, totalBudget)
        }

        guard let deadline, now < deadline else {
            return .budgetExceeded
        }

        // A structured task group cannot enforce a wall-clock timeout when the
        // operation is blocking or otherwise ignores cancellation: leaving the
        // group waits for that child to finish. Race two unstructured tasks
        // through a single-resume box instead, so startup recovery remains
        // bounded even for a non-cooperative filesystem operation.
        let remainingBudget = deadline - now
        let allowedDuration = min(max(0, operationTimeout), remainingBudget)
        guard allowedDuration > 0 else { return .budgetExceeded }
        let budgetIsLimiting = remainingBudget <= operationTimeout

        return await withCheckedContinuation { continuation in
            let resultBox = TimeoutResultBox<BoundedResult<T>>(continuation)
            let operationTask = Task.detached(priority: .utility) {
                do {
                    resultBox.finish(.success(try await operation()))
                } catch {
                    resultBox.finish(.failure(error))
                }
            }

            Task.detached(priority: .utility) {
                do {
                    try await Task.sleep(for: .seconds(allowedDuration))
                } catch {
                    return
                }
                resultBox.finish(budgetIsLimiting ? .budgetExceeded : .timeout)
                operationTask.cancel()
            }
        }
    }
}

/// Outcome of a self-healing operation with a bounded time/budget window.
///
/// Thread safety: the enum has no mutable state, but the `failure(Error)`
/// payload is not statically `Sendable` (Swift errors are unconstrained), so the
/// conformance stays `@unchecked`. The error value is only read, never mutated,
/// after it is handed across isolation domains. See
/// `docs/concurrency-sendability-audit.md`.
enum BoundedResult<T: Sendable>: @unchecked Sendable {
    case success(T)
    case timeout
    case budgetExceeded
    case failure(Error)
}

enum BoundedRecoveryError: Error, Equatable {
    case timeout
}
