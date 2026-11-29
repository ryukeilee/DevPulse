import Darwin
import Foundation
import OSLog
#if canImport(WidgetKit)
    import WidgetKit
#endif

enum GenerationIsolation {
    static let logger = Logger(
        subsystem: "local.devpulse.app",
        category: "GenerationIsolation"
    )

    /// A generation token captured at task creation time.
    struct Token: Equatable, Sendable {
        let generation: UInt64
        let epoch: UInt64
    }

    /// A cross-process generation reference captured from the shared snapshot.
    struct CrossProcessToken: Equatable, Sendable {
        let storageRevision: UInt64
        let generation: UInt64
        let epoch: UInt64
    }

    /// Check if the task's token is still valid against the current generation.
    /// Returns `true` if the task should continue; `false` if it's stale.
    static func isCurrent(
        token: Token,
        currentGeneration: UInt64,
        currentEpoch: UInt64
    ) -> Bool {
        token.generation == currentGeneration && token.epoch == currentEpoch
    }

    /// Validate cross-process token: the snapshot's storageRevision must not
    /// have advanced past what the caller observed when starting work.
    static func validateCrossProcess(
        observedRevision: UInt64,
        snapshotRevision: UInt64
    ) -> CrossProcessValidation {
        if snapshotRevision > observedRevision {
            return .stale(
                reason: "storageRevision advanced from \(observedRevision) to \(snapshotRevision)"
            )
        }
        return .current
    }

    enum CrossProcessValidation: Equatable {
        case current
        case stale(reason: String)
    }
}

// ══════════════════════════════════════════════════════════════════════
//  MARK: - Self-Healing Runner
// ══════════════════════════════════════════════════════════════════════

/// Runs startup self-checks and attempted recovery in a bounded background
/// context. Never blocks the main thread. Produces a structured report.
