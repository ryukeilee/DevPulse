import Foundation

// MARK: - Widget-specific display entry

struct WidgetRepositoryEntry: Codable {
    let id: String
    let name: String
    let branch: String
    let status: RepositoryStatus
    let changedFileCount: Int
    let risk: RiskLevel
    let topChangedFile: String?

    init(from snapshot: RepositorySnapshot) {
        self.id = snapshot.id
        self.name = snapshot.name
        self.branch = snapshot.branch
        self.status = snapshot.status
        self.changedFileCount = snapshot.changedFileCount
        self.risk = snapshot.risk
        self.topChangedFile = snapshot.changedFilesPreview.first
    }
}

// MARK: - Diagnostics

struct DiagnosticEvent: Identifiable, Equatable {
    enum Kind: String, Codable {
        case scanStarted
        case scanSucceeded
        case scanFailed
        case sharedDataWritten
        case sharedDataWriteFailed
        case sharedDataReadFailed
        case widgetReloadRequested
        case widgetReloadSkipped
        case validationPassed
        case validationFailed
    }

    let id = UUID()
    let timestamp: String
    let kind: Kind
    let message: String
}

struct DiagnosticsSnapshot {
    var lastRefreshStartedAt: Date?
    var lastRefreshCompletedAt: Date?
    var appBundleIdentifier: String = Bundle.main.bundleIdentifier ?? "unknown"
    var widgetBundleIdentifier: String = "local.devpulse.app.widget"
    var appGroupIdentifier: String = SharedSnapshotLocation.appGroupIdentifier
    var appGroupContainerPath: String?
    var snapshotFilePath: String?
    var appGroupAvailable: Bool = false
    var snapshotExists: Bool = false
    var snapshotReadable: Bool = false
    var snapshotWritable: Bool = false
    var snapshotDecodable: Bool = false
    var lastScanAt: Date?
    var lastGeneratedAt: String?
    var lastWrittenAt: String?
    var lastSharedWriteAt: Date?
    var lastReloadRequestedAt: Date?
    var lastSnapshotStoreTrigger: String?
    var lastSnapshotStoreState: SnapshotStoreState = .idle
    var lastSnapshotStoreDetail: String?
    var lastWidgetReloadState: WidgetReloadState = .idle
    var lastWidgetReloadDetail: String?
    var sharedDataReadAt: Date?
    var widgetSnapshotReadAt: Date?
    var sharedDataReadError: String?
    var sharedDataWriteError: String?
    var widgetSnapshotReadError: String?
    var validationIssues: [String] = []
    var scanRoots: [String] = []
    var scanRootWarnings: [String] = []
    var nextSteps: [String] = []
    var sharedDataSnapshot: AppGroupData?
    var widgetSnapshot: AppGroupData?

    var sharedDataReadSucceeded: Bool {
        sharedDataReadError == nil && sharedDataSnapshot != nil
    }

    var sharedDataWriteSucceeded: Bool {
        sharedDataWriteError == nil && lastSharedWriteAt != nil
    }

    var widgetSnapshotReadSucceeded: Bool {
        widgetSnapshotReadError == nil && widgetSnapshot != nil
    }
}

enum SnapshotStoreState: Equatable {
    case idle
    case restored
    case verified
    case failed
}

enum WidgetReloadState: Equatable {
    case idle
    case requested
    case skipped
}

enum DiagnosticsSeverity: Equatable {
    case normal
    case warning
    case error
}

struct DiagnosticsStatusItem: Equatable, Identifiable {
    let id: String
    let title: String
    let value: String
    let detail: String
    let nextStep: String?
    let severity: DiagnosticsSeverity
}

struct DiagnosticsSectionModel: Equatable, Identifiable {
    let id: String
    let title: String
    let summary: String
    let severity: DiagnosticsSeverity
    let items: [DiagnosticsStatusItem]
}

struct DiagnosticsOverviewModel: Equatable {
    let headline: String
    let summary: String
    let severity: DiagnosticsSeverity
    let sections: [DiagnosticsSectionModel]
}

struct WidgetDataTrustModel: Equatable {
    let headline: String
    let summary: String
    let severity: DiagnosticsSeverity
    let evidence: [DiagnosticsStatusItem]
    let nextSteps: [String]
    let primaryAction: WidgetDataTrustPrimaryAction
}

enum WidgetDataTrustPrimaryActionKind: Equatable {
    case refreshData
    case rescan
    case viewDiagnostics
}

struct WidgetDataTrustPrimaryAction: Equatable {
    let kind: WidgetDataTrustPrimaryActionKind
    let title: String
    let systemImage: String
    let helpText: String

    var requiresScanning: Bool {
        switch kind {
        case .refreshData, .rescan:
            return true
        case .viewDiagnostics:
            return false
        }
    }
}

struct WidgetDataTrustPrimaryButtonModel: Equatable {
    let title: String
    let systemImage: String
    let helpText: String
    let isDisabled: Bool
    let actionKind: WidgetDataTrustPrimaryActionKind
}

enum WidgetDataTrustPrimaryButtonBuilder {
    static func build(
        action: WidgetDataTrustPrimaryAction,
        isScanning: Bool
    ) -> WidgetDataTrustPrimaryButtonModel {
        let title: String

        switch action.kind {
        case .refreshData:
            title = isScanning ? "刷新中…" : action.title
        case .rescan:
            title = isScanning ? "扫描中…" : action.title
        case .viewDiagnostics:
            title = action.title
        }

        return WidgetDataTrustPrimaryButtonModel(
            title: title,
            systemImage: action.systemImage,
            helpText: action.helpText,
            isDisabled: action.requiresScanning && isScanning,
            actionKind: action.kind
        )
    }
}
