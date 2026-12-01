import AppKit
import SwiftUI

struct RepositoryDetailChangeItem: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case modified
        case added
        case deleted
        case untracked
        case staged
        case unstaged
        case conflicted
    }

    let kind: Kind
    let count: Int?

    var id: Kind { kind }

    var title: String {
        switch kind {
        case .modified: return String(localized: "Modified")
        case .added: return String(localized: "Added")
        case .deleted: return String(localized: "Deleted")
        case .untracked: return String(localized: "Untracked")
        case .staged: return String(localized: "Staged")
        case .unstaged: return String(localized: "Unstaged")
        case .conflicted: return String(localized: "Conflicts")
        }
    }
}

struct RepositoryDetailPresentation: Equatable {
    let dataSource: RepositoryDataSourcePresentation
    let branch: String
    let latestCommit: String
    let localSummary: String
    let synchronization: String
    let changeItems: [RepositoryDetailChangeItem]
    let changedFileNames: [String]
    let remainingChangedFileCount: Int
    let nextAction: String
    let diagnosticMessage: String?

    var isCurrent: Bool {
        dataSource.source == .current
    }
}

enum RepositoryDetailPresentationBuilder {
    static func build(snapshot: RepositorySnapshot, now: Date = Date()) -> RepositoryDetailPresentation {
        let listPresentation = RepositoryListItemPresentationBuilder.build(snapshot: snapshot, now: now)
        let decision = snapshot.decision
        let countsAreAvailable =
            snapshot.resolvedDataSource == .lastSuccessful
            || (snapshot.resolvedDataSource == .current && snapshot.status != .error)
        let fileNames =
            countsAreAvailable
            ? privacySafeBasenames(snapshot.changedFilesPreview)
            : []

        return RepositoryDetailPresentation(
            dataSource: listPresentation.dataSource,
            branch: snapshot.branchDisplayLabel,
            latestCommit: listPresentation.latestCommit,
            localSummary: decision.summary,
            synchronization: listPresentation.synchronization,
            changeItems: changeItems(snapshot: snapshot, countsAreAvailable: countsAreAvailable),
            changedFileNames: fileNames,
            remainingChangedFileCount: countsAreAvailable
                ? max(snapshot.changedFileCount - fileNames.count, 0)
                : 0,
            nextAction: decision.explanation,
            diagnosticMessage: diagnosticMessage(snapshot.errorMessage)
        )
    }

    private static func diagnosticMessage(_ message: String?) -> String? {
        guard let message else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func changeItems(
        snapshot: RepositorySnapshot,
        countsAreAvailable: Bool
    ) -> [RepositoryDetailChangeItem] {
        let counts = snapshot.changeCounts
        let values: [RepositoryDetailChangeItem.Kind: Int] = [
            .modified: counts.modified,
            .added: counts.added,
            .deleted: counts.deleted,
            .untracked: counts.untracked,
            .staged: counts.staged,
            .unstaged: counts.unstaged,
            .conflicted: counts.conflicted,
        ]

        return RepositoryDetailChangeItem.Kind.allCases.map { kind in
            RepositoryDetailChangeItem(
                kind: kind,
                count: countsAreAvailable ? values[kind] : nil
            )
        }
    }

    /// The shared snapshot may contain relative Git paths. The UI contract is
    /// basename-only: no parent directory is disclosed and no file is opened.
    static func privacySafeBasenames(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.compactMap { rawPath in
            let normalized = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { return nil }
            let basename = (normalized as NSString).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !basename.isEmpty, basename != ".", seen.insert(basename).inserted else {
                return nil
            }
            return basename
        }
    }
}

enum RepositoryExternalOpenAction: String, CaseIterable, Hashable {
    case finder
    case terminal

    var title: String {
        switch self {
        case .finder: return String(localized: "Open in Finder")
        case .terminal: return String(localized: "Open in Terminal")
        }
    }

    var systemImage: String {
        switch self {
        case .finder: return "folder"
        case .terminal: return "terminal"
        }
    }
}

struct RepositoryExternalOpenRequest: Equatable {
    let action: RepositoryExternalOpenAction
    let repositoryURL: URL
    let applicationURL: URL?
}

enum RepositoryExternalOpenRequestBuilder {
    static let terminalApplicationURL = URL(
        fileURLWithPath: "/System/Applications/Utilities/Terminal.app",
        isDirectory: true
    )

    static func build(
        action: RepositoryExternalOpenAction,
        repositoryPath: String
    ) -> RepositoryExternalOpenRequest? {
        guard repositoryPath.hasPrefix("/"), !repositoryPath.contains("\0") else {
            return nil
        }
        let canonicalPath = RepositoryIdentity.canonicalPath(repositoryPath)
        guard canonicalPath.hasPrefix("/") else {
            return nil
        }
        let repositoryURL = URL(fileURLWithPath: canonicalPath, isDirectory: true)
            .standardizedFileURL
        return RepositoryExternalOpenRequest(
            action: action,
            repositoryURL: repositoryURL,
            applicationURL: action == .terminal ? terminalApplicationURL : nil
        )
    }
}

enum RepositoryExternalOpener {
    @discardableResult
    static func open(
        action: RepositoryExternalOpenAction,
        repositoryPath: String,
        workspace: NSWorkspace = .shared
    ) -> Bool {
        guard
            let request = RepositoryExternalOpenRequestBuilder.build(
                action: action,
                repositoryPath: repositoryPath
            )
        else { return false }

        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: request.repositoryURL.path,
                isDirectory: &isDirectory
            ), isDirectory.boolValue
        else { return false }

        switch request.action {
        case .finder:
            return workspace.open(request.repositoryURL)
        case .terminal:
            guard let applicationURL = request.applicationURL,
                FileManager.default.fileExists(atPath: applicationURL.path)
            else {
                return false
            }
            workspace.open(
                [request.repositoryURL],
                withApplicationAt: applicationURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
            return true
        }
    }
}

struct RepositoryDetailView: View {
    let selection: RepositoryDetailSelection
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var scheduler: ScanScheduler
    @State private var isConfirmingIgnore = false

    private var repository: RepositorySnapshot? {
        RepositoryDetailSnapshotResolver.resolve(
            selection: selection,
            repositories: scheduler.lastResult.repositories
        )
    }

    private var activeRepository: RepositorySnapshot {
        guard let repository else {
            preconditionFailure("Repository detail rendered without a trusted snapshot.")
        }
        return repository
    }

    private var presentation: RepositoryDetailPresentation {
        RepositoryDetailPresentationBuilder.build(snapshot: activeRepository)
    }

    var body: some View {
        if repository != nil {
            detailContent
        } else {
            unavailableDetail
        }
    }

    private var detailContent: some View {
        VStack(spacing: 0) {
            header

            Divider()
                .overlay(DevPulseVisualStyle.separator)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    trustNotice
                    overviewSection
                    recentActivitySection
                    healthSection
                    localChangesSection
                    changedFilesSection
                    nextActionSection
                }
                .padding(20)
            }

            Divider()
                .overlay(DevPulseVisualStyle.separator)

            footer
        }
        .frame(minWidth: 540, idealWidth: 580, minHeight: 560, idealHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Ignore \(activeRepository.name)?", isPresented: $isConfirmingIgnore) {
            Button("Ignore", role: .destructive) {
                scheduler.ignoreRepository(path: activeRepository.path)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "DevPulse will stop scanning and showing this repository. You can restore it in Settings."
            )
        }
    }

    private var unavailableDetail: some View {
        VStack(spacing: 14) {
            Image(systemName: "questionmark.folder")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("This repository is no longer in the trusted snapshot")
                .font(.headline)
            Text(
                "Details will not keep showing stale state; go back to the list and select the repository again."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 340)
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 280, idealHeight: 300)
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(activeRepository.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text("Read-only repository details")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            dataSourceBadge

            Button("Ignore", role: .destructive) {
                isConfirmingIgnore = true
            }
            .help("Ignore this repository in the scan results")
            .accessibilityHint(String(localized: "You can restore it in Settings after confirming"))

            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var trustNotice: some View {
        if !presentation.isCurrent || presentation.diagnosticMessage != nil {
            VStack(alignment: .leading, spacing: 5) {
                Label(presentation.dataSource.label, systemImage: trustSystemImage)
                    .font(.callout.weight(.semibold))
                Text(presentation.dataSource.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let diagnosticMessage = presentation.diagnosticMessage {
                    Text("Scan info: \(diagnosticMessage)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(trustTint.opacity(0.1))
            )
        }
    }

    private var overviewSection: some View {
        detailCard(title: String(localized: "Repository status")) {
            if let workspaceKind = activeRepository.workspaceKind {
                detailRow(
                    title: String(localized: "Workspace"),
                    value: workspaceKind.displayName,
                    systemImage: workspaceKind.systemImage
                )
            }
            detailRow(
                title: String(localized: "Current branch"),
                value: presentation.branch,
                systemImage: "arrow.triangle.branch"
            )
            detailRow(
                title: String(localized: "Latest commit"),
                value: presentation.latestCommit,
                systemImage: "clock"
            )
            detailRow(
                title: String(localized: "Sync status"),
                value: presentation.synchronization,
                systemImage: "arrow.up.arrow.down"
            )
        }
    }

    private var localChangesSection: some View {
        detailCard(title: String(localized: "Local changes")) {
            Text(presentation.localSummary)
                .font(.callout)
                .foregroundStyle(.secondary)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                spacing: 8
            ) {
                ForEach(presentation.changeItems) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.count.map(String.init) ?? "—")
                            .font(.headline.monospacedDigit())
                        Text(item.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(DevPulseVisualStyle.strongerSurface)
                    )
                }
            }
        }
    }

    private var healthSection: some View {
        detailCard(title: String(localized: "Health trend")) {
            if let assessment = healthAssessment {
                if assessment.hasSufficientHistory {
                    HStack(spacing: 8) {
                        Image(systemName: healthIcon(for: assessment.overallRisk))
                            .foregroundStyle(healthTint(for: assessment.overallRisk))
                            .accessibilityHidden(true)
                        Text(assessment.summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(assessment.signals.count) signals")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)

                    if !assessment.signals.isEmpty {
                        ForEach(Array(assessment.signals.prefix(3))) { signal in
                            HStack(spacing: 6) {
                                Image(systemName: signal.systemImage)
                                    .font(.caption)
                                    .foregroundStyle(healthTint(for: signal.level))
                                    .accessibilityHidden(true)
                                Text(signal.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Text(signal.currentValue)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "chart.bar.xaxis")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text(assessment.primaryExplanation)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }

                Button(action: { showTrendSheet = true }) {
                    Label("View full trend", systemImage: "chart.xyaxis.line")
                        .font(.caption)
                }
                .buttonStyle(.link)
                .sheet(isPresented: $showTrendSheet) {
                    if let historyStore = scheduler.historyStore {
                        RepositoryTrendSheet(
                            repositoryID: activeRepository.id,
                            repositoryName: activeRepository.name,
                            historyStore: historyStore
                        )
                    }
                }
            } else if isHealthLoading {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading trend data…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "chart.bar.xaxis")
                        .foregroundStyle(.tertiary)
                    Text("The trend appears automatically as scans accumulate")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .onAppear(perform: loadHealthAssessment)
    }

    private func loadHealthAssessment() {
        guard scheduler.historyStore != nil else { return }
        isHealthLoading = true
        Task {
            let assessment = await scheduler.healthAssessment(
                for: activeRepository.id,
                repositoryName: activeRepository.name
            )
            await MainActor.run {
                self.healthAssessment = assessment
                self.isHealthLoading = false
            }
        }
    }

    private func healthIcon(for risk: RiskLevel) -> String {
        switch risk {
        case .high: return "exclamationmark.triangle.fill"
        case .medium: return "exclamationmark.circle"
        case .low: return "checkmark.circle"
        }
    }

    private func healthTint(for risk: RiskLevel) -> Color {
        switch risk {
        case .high: return .red
        case .medium: return .orange
        case .low: return .green
        }
    }

    private var recentActivitySection: some View {
        detailCard(title: String(localized: "Recent activity")) {
            if recentEvents.isEmpty {
                Text("No incremental activity recorded for this repository yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(recentEvents.prefix(12))) { event in
                    ActivityEventRow(event: event)
                    if event.id != recentEvents.prefix(12).last?.id {
                        Divider().overlay(DevPulseVisualStyle.separator)
                    }
                }
            }
        }
    }

    @State private var healthAssessment: RepositoryHealthAssessment?
    @State private var isHealthLoading = false
    @State private var showTrendSheet = false

    private var recentEvents: [ActivityEvent] {
        scheduler.activityEvents.filter { $0.repositoryID == activeRepository.id }
    }

    private var changedFilesSection: some View {
        detailCard(title: String(localized: "Changed file name preview")) {
            if presentation.changedFileNames.isEmpty {
                Text(changedFilesEmptyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(presentation.changedFileNames, id: \.self) { fileName in
                    Label(fileName, systemImage: "doc")
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if presentation.remainingChangedFileCount > 0 {
                    Text("and \(presentation.remainingChangedFileCount) more files are not shown in the preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Label(
                "Only file names from Git metadata are shown; file contents are never read",
                systemImage: "lock.shield"
            )
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
    }

    private var nextActionSection: some View {
        detailCard(title: String(localized: "Next step")) {
            Label(presentation.nextAction, systemImage: "lightbulb")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(
                "DevPulse only offers suggestions; it never commits, pulls, pushes or modifies the repository."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            ForEach(RepositoryExternalOpenAction.allCases, id: \.self) { action in
                Button {
                    RepositoryExternalOpener.open(
                        action: action,
                        repositoryPath: activeRepository.path
                    )
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
                .help(action.title)
            }

            Spacer()

            Text("No Git commands are run")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var dataSourceBadge: some View {
        Label(presentation.dataSource.label, systemImage: trustSystemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(trustTint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(trustTint.opacity(0.11)))
            .help(presentation.dataSource.detail)
            .accessibilityLabel(
                String(localized: "Data source: \(presentation.dataSource.label). \(presentation.dataSource.detail)"))
    }

    private var trustSystemImage: String {
        switch presentation.dataSource.source {
        case .current: return "checkmark.circle"
        case .lastSuccessful: return "clock.arrow.circlepath"
        case .unknown: return "questionmark.circle"
        }
    }

    private var trustTint: Color {
        switch presentation.dataSource.source {
        case .current: return .secondary
        case .lastSuccessful: return .orange
        case .unknown: return .red
        }
    }

    private var changedFilesEmptyText: String {
        switch presentation.dataSource.source {
        case .unknown: return String(localized: "No trustworthy file name preview right now")
        case .current:
            return activeRepository.changedFileCount == 0
                ? String(localized: "No locally changed files")
                : String(localized: "File name preview unavailable")
        case .lastSuccessful:
            return activeRepository.changedFileCount == 0
                ? String(localized: "No locally changed files at the last success")
                : String(localized: "The last successful file name preview is unavailable")
        }
    }

    private func detailCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius, style: .continuous)
                .fill(DevPulseVisualStyle.surface)
        )
    }

    private func detailRow(title: String, value: String, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .leading)
            Text(value)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
