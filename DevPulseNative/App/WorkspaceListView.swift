import SwiftUI

// MARK: - Workspace list view

/// Main workspace overview tab. Displays all workspaces with aggregated
/// health metrics, search/filter/sort capabilities, and suggestion cards.
struct WorkspaceListView: View {
    @EnvironmentObject private var updates: TabUpdateScope
    private var scheduler: ScanScheduler { updates.scheduler }
    @State private var searchText: String = ""
    @State private var sortOrder: WorkspaceSortOrder = .manual
    @State private var selectedWorkspace: Workspace?
    @State private var showCreateSheet = false
    @State private var showSuggestionSheet = false
    @State private var selectedSuggestion: WorkspaceAutoSuggestCandidate?

    var body: some View {
        let workspaces = filteredAndSortedWorkspaces

        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Workspaces")
                    .font(.title2.weight(.semibold))
                Spacer()
                if !scheduler.workspaceSuggestionCandidates.isEmpty {
                    Button {
                        showSuggestionSheet = true
                    } label: {
                        Label(
                            "Suggestions (\(scheduler.workspaceSuggestionCandidates.count))",
                            systemImage: "lightbulb"
                        )
                        .font(.callout)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button {
                    showCreateSheet = true
                } label: {
                    Label("New", systemImage: "plus")
                        .font(.callout)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, DevPulseVisualStyle.pageInset)
            .padding(.vertical, 8)

            // Search & sort
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search workspaces or repositories…", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(8)
                .background(DevPulseVisualStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Picker("Sort", selection: $sortOrder) {
                    ForEach(WorkspaceSortOrder.allCases, id: \.self) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 120)
            }
            .padding(.horizontal, DevPulseVisualStyle.pageInset)
            .padding(.bottom, 8)

            Divider().overlay(DevPulseVisualStyle.separator)

            if workspaces.isEmpty && scheduler.workspaceSuggestionCandidates.isEmpty {
                emptyView
            } else if workspaces.isEmpty {
                suggestionsOnlyView
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        // Pinned workspaces
                        let pinned = workspaces.filter { $0.isPinned }
                        if !pinned.isEmpty {
                            sectionHeader(String(localized: "Pinned (\(pinned.count))"))
                            ForEach(pinned) { workspace in
                                workspaceCard(workspace)
                            }
                        }

                        // Regular workspaces
                        let regular = workspaces.filter { !$0.isPinned }
                        if !regular.isEmpty {
                            sectionHeader(String(localized: "Workspaces (\(regular.count))"))
                            ForEach(regular) { workspace in
                                workspaceCard(workspace)
                            }
                        }

                        // Pending suggestions
                        let unconfirmed = scheduler.workspaces.filter { !$0.autoSuggestConfirmed }
                        if !unconfirmed.isEmpty {
                            sectionHeader(String(localized: "Unconfirmed suggestions (\(unconfirmed.count))"))
                            ForEach(unconfirmed) { workspace in
                                workspaceSuggestionCard(workspace)
                            }
                        }

                        // New auto-suggest candidates
                        if !scheduler.workspaceSuggestionCandidates.isEmpty {
                            sectionHeader(String(localized: "Automatic grouping suggestions"))
                            ForEach(scheduler.workspaceSuggestionCandidates) { candidate in
                                suggestionCard(candidate)
                            }
                        }
                    }
                    .padding(DevPulseVisualStyle.pageInset)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showCreateSheet) {
            WorkspaceCreateSheet { name, repoIDs in
                scheduler.createWorkspace(
                    name: name,
                    repositoryIDs: repoIDs,
                    groupingBasis: .manual
                )
            }
        }
        .sheet(isPresented: $showSuggestionSheet) {
            suggestionSheet
        }
        .sheet(item: $selectedWorkspace) { workspace in
            WorkspaceDetailView(workspace: workspace)
        }
        .onAppear {
            scheduler.loadWorkspaces()
            scheduler.refreshWorkspaceSuggestions()
        }
    }

    // MARK: - Empty state

    private var emptyView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "rectangle.3.group")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No workspaces yet")
                .font(.title3.weight(.medium))
            Text(
                "Organize related repositories into workspaces to review project status in one place.\nStart from an automatic suggestion, or create one manually."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            Button {
                showCreateSheet = true
            } label: {
                Label("Create your first workspace", systemImage: "plus.circle")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var suggestionsOnlyView: some View {
        ScrollView {
            VStack(spacing: 8) {
                sectionHeader(String(localized: "Automatic grouping suggestions"))
                ForEach(scheduler.workspaceSuggestionCandidates) { candidate in
                    suggestionCard(candidate)
                }
            }
            .padding(DevPulseVisualStyle.pageInset)
        }
    }

    // MARK: - Cards

    private func workspaceCard(_ workspace: Workspace) -> some View {
        let aggregation = scheduler.workspaceAggregations[workspace.id]

        return VStack(spacing: 0) {
            Button {
                selectedWorkspace = workspace
            } label: {
                HStack(spacing: 12) {
                    // Health indicator
                    healthBadge(aggregation?.overallHealth ?? .unknown)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(workspace.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !workspace.repositoryIDs.isEmpty {
                            HStack(spacing: 4) {
                                Text("\(workspace.repositoryIDs.count) repositories")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let aggregation {
                                    if aggregation.activeRepositories > 0 {
                                        Text("·")
                                            .foregroundStyle(.tertiary)
                                        Text("\(aggregation.activeRepositories) with changes")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    }
                                    if aggregation.conflictCount > 0 {
                                        Text("·")
                                            .foregroundStyle(.tertiary)
                                        Text("\(aggregation.conflictCount) conflicts")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.red)
                                    }
                                    if aggregation.highRiskCount > 0 {
                                        Text("·")
                                            .foregroundStyle(.tertiary)
                                        Text("\(aggregation.highRiskCount) high risk")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }
                                }
                            }
                        }
                    }

                    Spacer()

                    if workspace.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }

                    if let aggregation {
                        compactMetrics(aggregation)
                            .accessibilityHidden(true)
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(12)
                .background(DevPulseVisualStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(workspaceCardAccessibilityLabel(workspace, aggregation: aggregation))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    scheduler.toggleWorkspacePin(id: workspace.id)
                } label: {
                    Label(
                        workspace.isPinned ? "Unpin" : "Pin",
                        systemImage: workspace.isPinned ? "pin.slash" : "pin")
                }
                .accessibilityLabel(
                    workspace.isPinned
                        ? String(localized: "Unpin this workspace")
                        : String(localized: "Pin this workspace"))
                Button {
                    renameWorkspace(workspace)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .accessibilityLabel(String(localized: "Rename workspace"))
                Button {
                    scheduler.deleteWorkspace(id: workspace.id)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .accessibilityLabel(String(localized: "Delete this workspace"))
                Divider()
                if aggregation?.conflictCount ?? 0 > 0 {
                    Text("\(aggregation?.conflictCount ?? 0) conflicted repositories")
                }
                Text("\(workspace.groupingBasis.displayName) · \(workspace.repositoryIDs.count) repositories")
            }
        }
    }

    private func workspaceSuggestionCard(_ workspace: Workspace) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.name)
                    .font(.body.weight(.semibold))
                Text("\(workspace.repositoryIDs.count) repositories · \(workspace.groupingBasis.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Confirm") {
                if let ws = scheduler.workspaces.first(where: { $0.id == workspace.id }) {
                    scheduler.confirmUnconfirmedWorkspace(ws)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button("Ignore") {
                if scheduler.workspaces.contains(where: { $0.id == workspace.id }) {
                    scheduler.deleteWorkspace(id: workspace.id)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(12)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func suggestionCard(_ candidate: WorkspaceAutoSuggestCandidate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.name)
                        .font(.body.weight(.semibold))
                    Text("\(candidate.repositoryIDs.count) repositories · \(candidate.groupingBasis.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Confirm") {
                    scheduler.confirmWorkspaceSuggestion(candidate)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Ignore") {
                    scheduler.dismissWorkspaceSuggestion(candidate)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Ignore permanently") {
                    scheduler.permanentlyIgnoreWorkspaceSuggestion(candidate)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }

            if !candidate.evidence.isEmpty {
                Text(candidate.evidence)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(DevPulseVisualStyle.surface.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 4)
    }

    private func healthBadge(_ health: WorkspaceHealthLevel) -> some View {
        ZStack {
            Circle()
                .fill(healthColor(health).opacity(0.15))
                .frame(width: 32, height: 32)
            Image(systemName: health.systemImage)
                .font(.caption)
                .foregroundStyle(healthColor(health))
        }
    }

    private func workspaceCardAccessibilityLabel(_ workspace: Workspace, aggregation: WorkspaceAggregation?) -> String {
        let healthText: String
        switch aggregation?.overallHealth ?? .unknown {
        case .healthy: healthText = String(localized: "Healthy")
        case .warning: healthText = String(localized: "Warning")
        case .critical: healthText = String(localized: "Critical")
        case .unknown: healthText = String(localized: "Unknown")
        }
        var parts: [String] = []
        parts.append(String(localized: "\(healthText) workspace: \(workspace.name)"))
        parts.append(String(localized: "\(workspace.repositoryIDs.count) repositories"))
        if let aggregation {
            if aggregation.activeRepositories > 0 {
                parts.append(String(localized: "\(aggregation.activeRepositories) with changes"))
            }
            if aggregation.conflictCount > 0 {
                parts.append(String(localized: "\(aggregation.conflictCount) conflicts"))
            }
            if aggregation.highRiskCount > 0 {
                parts.append(String(localized: "\(aggregation.highRiskCount) high risk"))
            }
            if aggregation.totalChangedFiles > 0 {
                parts.append(String(localized: "\(aggregation.totalChangedFiles) changed files"))
            }
            if aggregation.unpushedCommitCount > 0 {
                parts.append(String(localized: "\(aggregation.unpushedCommitCount) unpushed commits"))
            }
        }
        if workspace.isPinned {
            parts.append(String(localized: "Pinned"))
        }
        return parts.joined(separator: String(localized: ", "))
    }

    private func healthColor(_ health: WorkspaceHealthLevel) -> Color {
        switch health {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .gray
        }
    }

    private func compactMetrics(_ aggregation: WorkspaceAggregation) -> some View {
        HStack(spacing: 8) {
            if aggregation.totalChangedFiles > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "doc.text")
                        .font(.caption2)
                    Text("\(aggregation.totalChangedFiles)")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.orange)
            }
            if aggregation.unpushedCommitCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.up.doc")
                        .font(.caption2)
                    Text("\(aggregation.unpushedCommitCount)")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.blue)
            }
        }
        .padding(.horizontal, 6)
    }

    private var suggestionSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Automatic grouping suggestions")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Close") {
                    showSuggestionSheet = false
                }
            }
            .padding()

            Divider()

            if scheduler.workspaceSuggestionCandidates.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 32))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("No new grouping suggestions right now")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(scheduler.workspaceSuggestionCandidates) { candidate in
                            suggestionCard(candidate)
                        }
                    }
                    .padding()
                }
            }
        }
        .frame(width: 480, height: 400)
    }

    private func renameWorkspace(_ workspace: Workspace) {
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

    private var filteredAndSortedWorkspaces: [Workspace] {
        var result = scheduler.workspaces.filter { $0.autoSuggestConfirmed }

        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { ws in
                if ws.name.lowercased().contains(query) { return true }
                let repos = scheduler.lastResult.repositories.filter { ws.repositoryIDs.contains($0.id) }
                return repos.contains { $0.name.lowercased().contains(query) || $0.branch.lowercased().contains(query) }
            }
        }

        switch sortOrder {
        case .manual:
            break
        case .name:
            result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .health:
            result.sort { lhs, rhs in
                let lHealth = scheduler.workspaceAggregations[lhs.id]?.overallHealth ?? .unknown
                let rHealth = scheduler.workspaceAggregations[rhs.id]?.overallHealth ?? .unknown
                let lOrder = healthOrder(lHealth)
                let rOrder = healthOrder(rHealth)
                if lOrder != rOrder { return lOrder < rOrder }
                return lhs.name < rhs.name
            }
        case .activity:
            result.sort { lhs, rhs in
                let lChanged = scheduler.workspaceAggregations[lhs.id]?.totalChangedFiles ?? 0
                let rChanged = scheduler.workspaceAggregations[rhs.id]?.totalChangedFiles ?? 0
                if lChanged != rChanged { return lChanged > rChanged }
                return lhs.name < rhs.name
            }
        }

        return result
    }

    private func healthOrder(_ health: WorkspaceHealthLevel) -> Int {
        switch health {
        case .critical: return 0
        case .warning: return 1
        case .unknown: return 2
        case .healthy: return 3
        }
    }
}

// MARK: - Sort options

enum WorkspaceSortOrder: String, CaseIterable {
    case manual
    case name
    case health
    case activity

    var displayName: String {
        switch self {
        case .manual: return String(localized: "Manual")
        case .name: return String(localized: "Name")
        case .health: return String(localized: "Health")
        case .activity: return String(localized: "Activity")
        }
    }
}

// MARK: - Create sheet

struct WorkspaceCreateSheet: View {
    @EnvironmentObject var scheduler: ScanScheduler
    @State private var name: String = ""
    @State private var selectedRepoIDs: Set<String> = []
    @State private var searchText: String = ""
    @State private var createFromSuggestion: Bool = false
    let onCreate: (String, [String]) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Create workspace")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") {
                    if let window = NSApp.keyWindow {
                        window.close()
                    }
                }
            }
            .padding()

            Divider()

            VStack(spacing: 12) {
                TextField("Workspace name", text: $name)
                    .textFieldStyle(.roundedBorder)

                TextField("Search repositories…", text: $searchText)
                    .textFieldStyle(.plain)
                    .padding(8)
                    .background(DevPulseVisualStyle.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding()

            Divider()

            let repos = filteredRepos
            if repos.isEmpty {
                VStack(spacing: 4) {
                    Spacer()
                    Text("No repositories available")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(repos) { repo in
                            HStack {
                                Image(
                                    systemName: selectedRepoIDs.contains(repo.id)
                                        ? "checkmark.circle.fill"
                                        : "circle"
                                )
                                .foregroundStyle(
                                    selectedRepoIDs.contains(repo.id)
                                        ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(repo.name)
                                        .font(.callout)
                                    Text(repo.branch)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if selectedRepoIDs.contains(repo.id) {
                                    selectedRepoIDs.remove(repo.id)
                                } else {
                                    selectedRepoIDs.insert(repo.id)
                                }
                            }
                        }
                    }
                    .padding()
                }
            }

            Divider()

            HStack {
                Text("Selected \(selectedRepoIDs.count) repositories")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Create") {
                    let validName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !validName.isEmpty, !selectedRepoIDs.isEmpty else { return }
                    onCreate(validName, Array(selectedRepoIDs))
                    if let window = NSApp.keyWindow {
                        window.close()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedRepoIDs.isEmpty)
            }
            .padding()
        }
        .frame(width: 420, height: 500)
    }

    private var filteredRepos: [RepositorySnapshot] {
        let ungroupedIDs = Set(scheduler.workspaces.flatMap(\.repositoryIDs))
        var repos = scheduler.lastResult.repositories.filter { !ungroupedIDs.contains($0.id) }
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            repos = repos.filter { $0.name.lowercased().contains(query) || $0.branch.lowercased().contains(query) }
        }
        return repos.sorted { $0.name < $1.name }
    }
}
