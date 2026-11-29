import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

// MARK: - Power state

private enum PowerState {
    case normal
    case lowPower
    case onBattery
}

enum ScanRefreshSource: Int, Sendable {
    case timer
    case startup
    case windowReopen
    case foreground
    case wake
    case lifecycleRecovery
    case pathRecovery
    case configuration
    case manual

    var taskPriority: TaskPriority {
        switch self {
        case .manual, .configuration:
            return .userInitiated
        case .pathRecovery, .lifecycleRecovery, .wake, .foreground, .windowReopen, .startup:
            return .utility
        case .timer:
            return .background
        }
    }

    var isAutomatic: Bool {
        switch self {
        case .startup, .timer, .windowReopen, .foreground, .wake, .lifecycleRecovery, .pathRecovery:
            return true
        case .manual, .configuration:
            return false
        }
    }

    var preservesSuccessorForMatchingRun: Bool {
        self == .lifecycleRecovery
    }
}

enum ScanLifecycleRefreshEvent: Equatable, Sendable {
    case startup
    case lifecycleRecovery
    case windowReopened
    case applicationBecameActive
    case wake
    case systemTimeChanged
    case pathAvailabilityChanged(rootPath: String?, isAvailable: Bool)
}

struct ScanExecutionRequest: Sendable {
    let config: ScanConfig
    let roots: [String]
    let rootsSignature: String
    let knownRepositoryPaths: [String]
    let ignoredRepositoryPaths: Set<String>
    let forceRepositoryDiscovery: Bool
    let previousSnapshot: AppGroupData?
    let source: ScanRefreshSource
    let metrics: ScanMetricsCollector
    let progressHandler: (@Sendable (RefreshProgress) -> Void)?

    init(
        config: ScanConfig,
        roots: [String],
        rootsSignature: String,
        knownRepositoryPaths: [String],
        ignoredRepositoryPaths: Set<String> = [],
        forceRepositoryDiscovery: Bool,
        previousSnapshot: AppGroupData? = nil,
        source: ScanRefreshSource = .manual,
        metrics: ScanMetricsCollector = ScanMetricsCollector(),
        progressHandler: (@Sendable (RefreshProgress) -> Void)? = nil
    ) {
        self.config = config
        self.roots = roots
        self.rootsSignature = rootsSignature
        self.knownRepositoryPaths = knownRepositoryPaths
        self.ignoredRepositoryPaths = ignoredRepositoryPaths
        self.forceRepositoryDiscovery = forceRepositoryDiscovery
        self.previousSnapshot = previousSnapshot
        self.source = source
        self.metrics = metrics
        self.progressHandler = progressHandler
    }
}
typealias ScanExecution =
    @Sendable (ScanExecutionRequest) async -> (
        data: AppGroupData, warnings: [String], discoveredRepositoryPaths: [String]
    )
typealias RepositoryRetryExecution =
    @Sendable (
        _ config: ScanConfig,
        _ previousSnapshot: RepositorySnapshot
    ) async -> RepositorySnapshot?

protocol RefreshMeasurementSink: Sendable {
    func record(name: String, duration: TimeInterval, calls: Int)
}

struct DeferredScanRefresh {
    let forceRepositoryDiscovery: Bool
    let source: ScanRefreshSource

    func merging(
        forceRepositoryDiscovery: Bool,
        source: ScanRefreshSource
    ) -> DeferredScanRefresh {
        DeferredScanRefresh(
            forceRepositoryDiscovery: self.forceRepositoryDiscovery || forceRepositoryDiscovery,
            source: self.source.rawValue >= source.rawValue ? self.source : source
        )
    }
}

/// Coalesces scan refresh requests without retaining UI or scanner state.
