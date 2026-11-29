import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

struct ScanSelfCheckReport {
    let success: Bool
    let refreshPhase: RefreshPhase
    let snapshotStoreState: SnapshotStoreState
    let widgetReloadState: WidgetReloadState
    let generatedAt: String?
    let writtenAt: String?
    let reloadRequestedAt: Date?
    let sharedReadError: String?
    let sharedWriteError: String?
    let widgetSnapshotReadError: String?
    let validationIssues: [String]
    let repositoryCount: Int
    let scanMetrics: ScanMetrics?

    var renderedOutput: String {
        var lines = [
            "self_check.result=\(success ? "pass" : "fail")",
            "self_check.refresh_phase=\(label(for: refreshPhase))",
            "self_check.snapshot_store=\(label(for: snapshotStoreState))",
            "self_check.widget_reload=\(label(for: widgetReloadState))",
            "self_check.repository_count=\(repositoryCount)",
            "self_check.validation=\(validationIssues.isEmpty ? "pass" : "mismatch")",
        ]

        if let generatedAt {
            lines.append("self_check.generated_at=\(generatedAt)")
        }
        if let writtenAt {
            lines.append("self_check.written_at=\(writtenAt)")
        }
        if let reloadRequestedAt {
            lines.append("self_check.reload_requested_at=\(DateFormatting.displayString(from: reloadRequestedAt))")
        }
        if let sharedReadError, !sharedReadError.isEmpty {
            lines.append("self_check.shared_read_error=\(sharedReadError)")
        }
        if let sharedWriteError, !sharedWriteError.isEmpty {
            lines.append("self_check.shared_write_error=\(sharedWriteError)")
        }
        if let widgetSnapshotReadError, !widgetSnapshotReadError.isEmpty {
            lines.append("self_check.widget_snapshot_error=\(widgetSnapshotReadError)")
        }
        if !validationIssues.isEmpty {
            lines.append("self_check.validation_issues=\(validationIssues.joined(separator: " | "))")
        }
        if let scanMetrics {
            lines.append("self_check.scan_elapsed_ms=\(Int((scanMetrics.elapsed * 1_000).rounded()))")
            lines.append("self_check.scan_discovery=\(label(for: scanMetrics.discoveryMode))")
            lines.append("self_check.scan_discovery_ms=\(Int((scanMetrics.discoveryElapsed * 1_000).rounded()))")
            lines.append("self_check.scan_repository_count=\(scanMetrics.discoveredRepositoryCount)")
            lines.append("self_check.scan_repository_reads=\(scanMetrics.repositoryReadCount)")
            lines.append("self_check.scan_reused_snapshots=\(scanMetrics.reusedRepositorySnapshotCount)")
            lines.append("self_check.scan_git_calls=\(scanMetrics.gitCommandCount)")
            lines.append("self_check.scan_git_status_calls=\(scanMetrics.gitStatusCommandCount)")
            lines.append("self_check.scan_git_log_calls=\(scanMetrics.gitLogCommandCount)")
            lines.append("self_check.scan_git_timeouts=\(scanMetrics.gitTimeoutCount)")
            lines.append("self_check.scan_git_cancellations=\(scanMetrics.gitCancellationCount)")
            lines.append("self_check.scan_git_failures=\(scanMetrics.gitFailureCount)")
            lines.append("self_check.scan_peak_git_concurrency=\(scanMetrics.peakConcurrentGitCommandCount)")
            lines.append("self_check.scan_peak_full_concurrency=\(scanMetrics.peakConcurrentFullScanCount)")
        }

        return lines.joined(separator: "\n")
    }

    private func label(for refreshPhase: RefreshPhase) -> String {
        switch refreshPhase {
        case .idle:
            return "idle"
        case .refreshing:
            return "refreshing"
        case .success:
            return "success"
        case .degraded:
            return "degraded"
        case .failure:
            return "failure"
        }
    }

    private func label(for snapshotStoreState: SnapshotStoreState) -> String {
        switch snapshotStoreState {
        case .idle:
            return "idle"
        case .restored:
            return "restored"
        case .verified:
            return "verified"
        case .failed:
            return "failed"
        }
    }

    private func label(for widgetReloadState: WidgetReloadState) -> String {
        switch widgetReloadState {
        case .idle:
            return "idle"
        case .requested:
            return "requested"
        case .skipped:
            return "skipped"
        }
    }

    private func label(for discoveryMode: RepositoryDiscoveryMode) -> String {
        switch discoveryMode {
        case .empty:
            return "empty"
        case .reusedKnown:
            return "reused_known"
        case .reusedCache:
            return "reused_cache"
        case .walked:
            return "walked"
        case .incomplete:
            return "incomplete"
        }
    }
}

/// Serializes activity archive writes so an older asynchronous save cannot
/// publish after a newer round and overwrite it with stale content.
