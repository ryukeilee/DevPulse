import SwiftUI

// MARK: - Workspace detail view

/// Detail sheet for a single workspace with full drill-down to individual repos.
struct WorkspaceDetailView: View {
    @EnvironmentObject var scheduler: ScanScheduler
    let workspace: Workspace
    @State private var searchText: String = ""
    @State private var showDeleteConfirmation = false
    @State private var showMergeSheet = false
    @State private var showSplitSheet = false
    @State private var showMoveRepoSheet = false
    @State private var selectedRepository: RepositoryDetailSelection?
    @State private var filterHealth: WorkspaceHealthFilter?

    var body: some View {
        let aggregation = scheduler.workspaceAggregations[workspace.id]
        let repos = scheduler.lastResult.repositories.filter { workspace.repositoryIDs.contains($0.id) }

        VStack(spacing: 0) {
            // Header
            headerView(aggregation: aggregation, repoCount: repos.count)

            Divider().overlay(DevPulseVisualStyle.separator)

            // Quick stats
            if let aggregation {
                quickStatsView(aggregation)
                Divider().overlay(DevPulseVisualStyle.separator)
            }

            // Search and filter
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search repositories…", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(6)
                .background(DevPulseVisualStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Picker("Filter", selection: $filterHealth) {
                    Text("All").tag(nil as WorkspaceHealthFilter?)
                    ForEach(WorkspaceHealthFilter.allCases, id: \.self) { filter in
                        Text(filter.displayName).tag(filter as WorkspaceHealthFilter?)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 100)
            }
            .padding(.horizontal, DevPulseVisualStyle.pageInset)
            .padding(.vertical, 6)

            // Risk summary
            if let aggregation, aggregation.highRiskCount > 0 || aggregation.warningCount > 0 {
                riskSummaryView(aggregation)
            }

            // Conflict alert
            if let aggregation, aggregation.conflictCount > 0 {
                conflictAlertView(aggregation)
            }

            // Stale repos
            if let aggregation, !aggregation.staleRepositories.isEmpty {
                staleReposBanner(aggregation)
            }

            // Repository list
            let filteredRepos = filterRepos(repos)
            if filteredRepos.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(repos.isEmpty ? "No repositories in this workspace yet" : "No matching repositories")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredRepos) { repo in
                            RepositoryRow(repo: repo)
                                .padding(.horizontal, DevPulseVisualStyle.pageInset)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedRepository = RepositoryDetailSelection(repository: repo)
                                }
                                .contextMenu {
                                    Button("Remove from workspace") {
                                        scheduler.moveRepositoryToWorkspace(
                                            repositoryID: repo.id,
                                            fromWorkspaceID: workspace.id,
                                            toWorkspaceID: nil
                                        )
                                    }
                                    Button("Move to another workspace…") {
                                        showMoveRepoSheet = true
                                    }
                                }

                            Divider()
                                .overlay(DevPulseVisualStyle.separator.opacity(0.5))
                                .padding(.leading, DevPulseVisualStyle.pageInset)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(width: 520, height: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $selectedRepository) { selection in
            RepositoryDetailView(selection: selection)
                .environmentObject(scheduler)
        }
        .alert("Delete workspace", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                scheduler.deleteWorkspace(id: workspace.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Delete the workspace “\(workspace.name)”? The repositories themselves are kept.")
        }
        .sheet(isPresented: $showMergeSheet) {
            mergeSheet
        }
        .sheet(isPresented: $showSplitSheet) {
            splitSheet
        }
        .sheet(isPresented: $showMoveRepoSheet) {
            moveRepoSheet
        }
    }

    // MARK: - Header

    private func headerView(aggregation: WorkspaceAggregation?, repoCount: Int) -> some View {
        HStack(spacing: 12) {
            if let aggregation {
                Image(systemName: aggregation.overallHealth.systemImage)
                    .font(.title2)
                    .foregroundStyle(healthColor(aggregation.overallHealth))
                    .accessibilityLabel(healthAccessibilityLabel(aggregation.overallHealth))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.name)
                    .font(.title2.weight(.semibold))
                HStack(spacing: 4) {
                    Text("\(repoCount) repositories")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(workspace.groupingBasis.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Menu {
                Button {
                    scheduler.toggleWorkspacePin(id: workspace.id)
                } label: {
                    Label(
                        workspace.isPinned ? "Unpin" : "Pin",
                        systemImage: workspace.isPinned ? "pin.slash" : "pin")
                }
                Button("Rename") {
                    renameWorkspace()
                }
                Button("Merge workspace…") {
                    showMergeSheet = true
                }
                Button("Split workspace…") {
                    showSplitSheet = true
                }
                Divider()
                Button("Delete", role: .destructive) {
                    showDeleteConfirmation = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .accessibilityLabel(String(localized: "Workspace actions"))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)
        }
        .padding(DevPulseVisualStyle.pageInset)
    }

    // MARK: - Quick stats

    private func quickStatsView(_ aggregation: WorkspaceAggregation) -> some View {
        LazyVGrid(columns: Array(repeating: .init(.flexible()), count: 4), spacing: 8) {
            statItem(
                value: "\(aggregation.activeRepositories)",
                label: String(localized: "Active"),
                icon: "bolt.fill",
                color: .orange
            )
            statItem(
                value: "\(aggregation.totalChangedFiles)",
                label: String(localized: "Changed files"),
                icon: "doc.text",
                color: .orange
            )
            statItem(
                value: "\(aggregation.unpushedCommitCount)",
                label: String(localized: "Unpushed commits"),
                icon: "arrow.up.doc",
                color: .blue
            )
            statItem(
                value: "\(aggregation.unpulledCommitCount)",
                label: String(localized: "Behind commits"),
                icon: "arrow.down.doc",
                color: .purple
            )
            statItem(
                value: "\(aggregation.totalConflictedFiles)",
                label: String(localized: "Conflicts"),
                icon: "exclamationmark.triangle",
                color: .red
            )
            statItem(
                value: "\(aggregation.readErrorCount)",
                label: String(localized: "Read failures"),
                icon: "xmark.octagon",
                color: .red
            )
            statItem(
                value: "\(aggregation.staleRepositoryCount)",
                label: String(localized: "Stale"),
                icon: "clock",
                color: .secondary
            )
            statItem(
                value: "\(aggregation.unavailableRepositoryCount)",
                label: String(localized: "Unavailable"),
                icon: "questionmark",
                color: .gray
            )
        }
        .padding(DevPulseVisualStyle.pageInset)
    }

    private func statItem(value: String, label: String, icon: String, color: Color) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.caption2)
                    .accessibilityHidden(true)
                Text(value)
                    .font(.title3.weight(.semibold))
            }
            .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(value) \(label)"))
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Risk summary

    private func riskSummaryView(_ aggregation: WorkspaceAggregation) -> some View {
        HStack(spacing: 8) {
            if aggregation.highRiskCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "flame.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Text("\(aggregation.highRiskCount) high risk")
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            if aggregation.warningCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Text("\(aggregation.warningCount) need attention")
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Spacer()
        }
        .padding(.horizontal, DevPulseVisualStyle.pageInset)
        .padding(.vertical, 4)
    }

    // MARK: - Conflict alert

    private func conflictAlertView(_ aggregation: WorkspaceAggregation) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("\(aggregation.conflictCount) repositories have conflicts:")
                .font(.callout.weight(.medium))
                .foregroundStyle(.red)
            Text(aggregation.conflictRepositoryNames.joined(separator: String(localized: ", ")))
                .font(.callout)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, DevPulseVisualStyle.pageInset)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.05))
    }

    // MARK: - Stale repos banner

    private func staleReposBanner(_ aggregation: WorkspaceAggregation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.caption)
                    .accessibilityHidden(true)
                Text("\(aggregation.staleRepositoryCount) repositories have had no activity for over 7 days")
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(.secondary)

            ForEach(aggregation.staleRepositories.prefix(5)) { repo in
                Text("· \(repo.name) (\(repo.branch))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, DevPulseVisualStyle.pageInset)
        .padding(.vertical, 6)
    }

    // MARK: - Merge sheet

    private var mergeSheet: some View {
        let otherWorkspaces = scheduler.workspaces.filter { $0.id != workspace.id && $0.autoSuggestConfirmed }
        return VStack(spacing: 0) {
            HStack {
                Text("Merge into another workspace")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") {
                    showMergeSheet = false
                }
            }
            .padding()

            Divider()

            if otherWorkspaces.isEmpty {
                VStack {
                    Spacer()
                    Text("No other workspace to merge into")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(otherWorkspaces) { target in
                            Button {
                                scheduler.mergeWorkspaces(fromID: workspace.id, intoID: target.id)
                                showMergeSheet = false
                            } label: {
                                HStack {
                                    Text(target.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(target.repositoryIDs.count) repositories")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
        }
        .frame(width: 360, height: 300)
    }

    // MARK: - Split sheet

    private var splitSheet: some View {
        let repos = scheduler.lastResult.repositories.filter { workspace.repositoryIDs.contains($0.id) }
        @State var splitName: String = String(localized: "\(workspace.name) (Split)")
        @State var selectedIDs: Set<String> = []

        return VStack(spacing: 0) {
            HStack {
                Text("Split workspace")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") {
                    showSplitSheet = false
                }
            }
            .padding()

            Divider()

            TextField("New workspace name", text: $splitName)
                .textFieldStyle(.roundedBorder)
                .padding()

            Divider()

            Text("Select the repositories to move out:")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.top, 4)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(repos) { repo in
                        HStack {
                            Image(
                                systemName: selectedIDs.contains(repo.id)
                                    ? "checkmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(
                                selectedIDs.contains(repo.id)
                                    ? Color.accentColor : Color.secondary)
                            Text(repo.name)
                            Spacer()
                        }
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if selectedIDs.contains(repo.id) {
                                selectedIDs.remove(repo.id)
                            } else {
                                selectedIDs.insert(repo.id)
                            }
                        }
                    }
                }
                .padding()
            }

            Divider()

            HStack {
                Text("Moving out \(selectedIDs.count) repositories")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Split") {
                    let name = splitName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, !selectedIDs.isEmpty else { return }
                    scheduler.splitWorkspace(
                        sourceID: workspace.id,
                        newName: name,
                        moveRepositoryIDs: Array(selectedIDs)
                    )
                    showSplitSheet = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(splitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedIDs.isEmpty)
            }
            .padding()
        }
        .frame(width: 380, height: 450)
    }

    // MARK: - Move repo sheet

    private var moveRepoSheet: some View {
        let otherWorkspaces = scheduler.workspaces.filter {
            $0.id != workspace.id && $0.autoSuggestConfirmed
        }
        let repos = scheduler.lastResult.repositories.filter { workspace.repositoryIDs.contains($0.id) }
        @State var selectedRepoID: String?
        @State var targetWorkspaceID: String?

        return VStack(spacing: 0) {
            HStack {
                Text("Move repository")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") {
                    showMoveRepoSheet = false
                }
            }
            .padding()

            Divider()

            VStack(spacing: 8) {
                Text("Select the repository to move:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Picker("Repository", selection: $selectedRepoID) {
                    ForEach(repos) { repo in
                        Text(repo.name).tag(repo.id as String?)
                    }
                }
                .pickerStyle(.menu)

                Text("Target workspace:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Picker("Target", selection: $targetWorkspaceID) {
                    ForEach(otherWorkspaces) { ws in
                        Text(ws.name).tag(ws.id as String?)
                    }
                }
                .pickerStyle(.menu)
            }
            .padding()

            Spacer()

            HStack {
                Spacer()
                Button("Move") {
                    if let repoID = selectedRepoID, let targetID = targetWorkspaceID {
                        scheduler.moveRepositoryToWorkspace(
                            repositoryID: repoID,
                            fromWorkspaceID: workspace.id,
                            toWorkspaceID: targetID
                        )
                        showMoveRepoSheet = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedRepoID == nil || targetWorkspaceID == nil)
            }
            .padding()
        }
        .frame(width: 340, height: 280)
    }

    // MARK: - Helpers

    private func filterRepos(_ repos: [RepositorySnapshot]) -> [RepositorySnapshot] {
        var result = repos
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { $0.name.lowercased().contains(query) || $0.branch.lowercased().contains(query) }
        }
        if let filterHealth {
            switch filterHealth {
            case .changed:
                result = result.filter { $0.status == .changed }
            case .error:
                result = result.filter { $0.resolvedDataSource != .current || $0.status == .error }
            case .pinned:
                result = result.filter { $0.isPinned }
            case .conflicted:
                result = result.filter { ($0.conflictedFileCount ?? 0) > 0 }
            case .unpushed:
                result = result.filter { ($0.aheadCount ?? 0) > 0 }
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    private func healthAccessibilityLabel(_ health: WorkspaceHealthLevel) -> String {
        switch health {
        case .healthy: return String(localized: "Healthy")
        case .warning: return String(localized: "Warning")
        case .critical: return String(localized: "Critical")
        case .unknown: return String(localized: "Unknown")
        }
    }

    private func healthColor(_ health: WorkspaceHealthLevel) -> Color {
        switch health {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .gray
        }
    }

    private func renameWorkspace() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Rename workspace")
        alert.informativeText = String(localized: "Enter a new name")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 22))
        input.stringValue = workspace.name
        alert.accessoryView = input
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            let newName = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newName.isEmpty {
                scheduler.renameWorkspace(id: workspace.id, name: newName)
            }
        }
    }
}

// MARK: - Health filter

enum WorkspaceHealthFilter: String, CaseIterable {
    case changed
    case error
    case pinned
    case conflicted
    case unpushed

    var displayName: String {
        switch self {
        case .changed: return String(localized: "Changed")
        case .error: return String(localized: "Error")
        case .pinned: return String(localized: "Pinned")
        case .conflicted: return String(localized: "Conflicted")
        case .unpushed: return String(localized: "Unpushed")
        }
    }
}

// MARK: - Repository row (reused from RepositoryListView)

// RepositoryRow is defined in RepositoryListView.swift and shared module-wide
