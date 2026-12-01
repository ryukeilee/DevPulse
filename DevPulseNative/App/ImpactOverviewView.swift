import SwiftUI

// MARK: - Impact overview view

/// Top-level view showing change impact analysis across all repositories.
struct ImpactOverviewView: View {
    @EnvironmentObject private var updates: TabUpdateScope
    private var scheduler: ScanScheduler { updates.scheduler }
    @State private var selectedFilter: ImpactFilter = .all
    @State private var searchText = ""

    enum ImpactFilter: String, CaseIterable {
        case all
        case blocked
        case attention
        case changed
        case ready

        var displayName: String {
            switch self {
            case .all: return String(localized: "All")
            case .blocked: return String(localized: "Release blocked")
            case .attention: return String(localized: "Needs attention")
            case .changed: return String(localized: "Has changes")
            case .ready: return String(localized: "Ready")
            }
        }
    }

    var body: some View {
        let repos = scheduler.lastResult.repositories
        let impactAnalyses = retrieveAnalyses(from: repos)
        let readinessMap = buildReadinessMap(repos: repos, analyses: impactAnalyses)
        let filteredRepos = filterResults(repos, readinessMap: readinessMap)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Summary cards
                summaryCards(readinessMap: readinessMap, totalRepos: repos.count)
                    .padding(.horizontal, DevPulseVisualStyle.pageInset)

                // Filter bar
                filterBar

                // Affected repositories
                if filteredRepos.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 32))
                            .foregroundStyle(.green)
                        Text("No matching results")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredRepos, id: \.id) { repo in
                            impactRepoRow(repo: repo, analyses: impactAnalyses, readinessMap: readinessMap)
                        }
                    }
                    .padding(.horizontal, DevPulseVisualStyle.pageInset)
                    .padding(.bottom, 16)
                }
            }
            .padding(.vertical, DevPulseVisualStyle.pageInset)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Summary cards

    private func summaryCards(readinessMap: [String: ReleaseReadinessLevel], totalRepos: Int) -> some View {
        let blocked = readinessMap.values.filter { $0 == .blocked }.count
        let attention = readinessMap.values.filter { $0 == .attention }.count
        let ready = readinessMap.values.filter { $0 == .ready }.count

        return LazyVGrid(
            columns: [
                GridItem(.flexible()),
                GridItem(.flexible()),
                GridItem(.flexible()),
                GridItem(.flexible()),
            ], spacing: 8
        ) {
            summaryCard(
                title: String(localized: "All repositories"),
                value: "\(totalRepos)",
                systemImage: "shippingbox",
                color: .primary
            )
            summaryCard(
                title: String(localized: "Release blocked"),
                value: "\(blocked)",
                systemImage: "xmark.octagon.fill",
                color: .red
            )
            summaryCard(
                title: String(localized: "Needs attention"),
                value: "\(attention)",
                systemImage: "exclamationmark.triangle.fill",
                color: .orange
            )
            summaryCard(
                title: String(localized: "Release ready"),
                value: "\(ready)",
                systemImage: "checkmark.circle.fill",
                color: .green
            )
        }
    }

    private func summaryCard(title: String, value: String, systemImage: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(value) \(title)"))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius))
    }

    // MARK: - Filter bar

    private var filterBar: some View {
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
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Picker("Filter", selection: $selectedFilter) {
                ForEach(ImpactFilter.allCases, id: \.self) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 120)
        }
        .padding(.horizontal, DevPulseVisualStyle.pageInset)
    }

    // MARK: - Repository row

    private func impactRepoRow(
        repo: RepositorySnapshot, analyses: [String: ChangeImpactSnapshot],
        readinessMap: [String: ReleaseReadinessLevel]
    ) -> some View {
        let level = readinessMap[repo.id] ?? .unknown
        let analysis = analyses[repo.id]
        let categoryBreakdown = analysis?.categoryBreakdown ?? [:]
        let moduleCount = analysis?.affectedModuleCount ?? 0

        return NavigationLink(destination: RepositoryImpactView(repository: repo, analysis: analysis)) {
            HStack(spacing: 10) {
                // Readiness indicator
                Image(systemName: level.systemImage)
                    .font(.title3)
                    .foregroundStyle(readinessColor(level))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(repo.name)
                        .fontWeight(.medium)
                    HStack(spacing: 4) {
                        Text(level.displayName)
                            .font(.caption)
                            .foregroundStyle(readinessColor(level))
                        if !categoryBreakdown.isEmpty {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            impactCategoryLabels(categoryBreakdown)
                        }
                        if moduleCount > 0 {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text("\(moduleCount) modules")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                if let analysis {
                    Text("\(analysis.changedFileCount) files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(impactRepoAccessibilityLabel(repo: repo, level: level, analysis: analysis))
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius))
        }
        .buttonStyle(.plain)
    }

    private func impactCategoryLabels(_ breakdown: [ChangeCategory: Int]) -> some View {
        let sorted = breakdown.sorted { $0.key.sortOrder < $1.key.sortOrder }
        let labels = sorted.prefix(3).map { "\($0.key.displayName):\($0.value)" }
        return Text(labels.joined(separator: " "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    // MARK: - Helpers

    private func retrieveAnalyses(from repos: [RepositorySnapshot]) -> [String: ChangeImpactSnapshot] {
        // In a real setup, this would come from ChangeImpactEngine
        // For now, return empty — the view gracefully shows no data
        [:]
    }

    private func buildReadinessMap(repos: [RepositorySnapshot], analyses: [String: ChangeImpactSnapshot]) -> [String:
        ReleaseReadinessLevel]
    {
        var map: [String: ReleaseReadinessLevel] = [:]
        for repo in repos {
            if let analysis = analyses[repo.id], let readiness = analysis.releaseReadiness {
                map[repo.id] = readiness.level
            } else {
                // Infer basic readiness from snapshot
                if repo.status == .error {
                    map[repo.id] = .blocked
                } else if repo.conflictedFileCount ?? 0 > 0 {
                    map[repo.id] = .blocked
                } else if repo.changedFileCount > 0 {
                    map[repo.id] = .attention
                } else if repo.resolvedDataSource == .unknown {
                    map[repo.id] = .unknown
                } else {
                    map[repo.id] = .ready
                }
            }
        }
        return map
    }

    private func filterResults(_ repos: [RepositorySnapshot], readinessMap: [String: ReleaseReadinessLevel])
        -> [RepositorySnapshot]
    {
        repos.filter { repo in
            // Text search
            if !searchText.isEmpty {
                let query = searchText.lowercased()
                guard repo.name.lowercased().contains(query) || repo.path.lowercased().contains(query) else {
                    return false
                }
            }
            // Filter
            guard selectedFilter != .all else { return true }
            guard let level = readinessMap[repo.id] else { return false }

            switch selectedFilter {
            case .all: return true
            case .blocked: return level == .blocked
            case .attention: return level == .attention
            case .changed: return repo.changedFileCount > 0
            case .ready: return level == .ready
            }
        }
    }

    private func impactRepoAccessibilityLabel(
        repo: RepositorySnapshot, level: ReleaseReadinessLevel, analysis: ChangeImpactSnapshot?
    ) -> String {
        let levelText: String
        switch level {
        case .ready: levelText = String(localized: "Release ready")
        case .attention: levelText = String(localized: "Needs attention")
        case .blocked: levelText = String(localized: "Release blocked")
        case .unknown: levelText = String(localized: "Unknown")
        }
        var parts: [String] = [repo.name, levelText]
        if let analysis {
            parts.append(String(localized: "\(analysis.changedFileCount) files"))
            if analysis.affectedModuleCount > 0 {
                parts.append(String(localized: "\(analysis.affectedModuleCount) modules"))
            }
        } else if repo.changedFileCount > 0 {
            parts.append(String(localized: "\(repo.changedFileCount) files"))
        }
        return parts.joined(separator: String(localized: ", "))
    }

    private func readinessColor(_ level: ReleaseReadinessLevel) -> Color {
        switch level {
        case .ready: return .green
        case .attention: return .orange
        case .blocked: return .red
        case .unknown: return .gray
        }
    }
}

// MARK: - Repository impact view

struct RepositoryImpactView: View {
    let repository: RepositorySnapshot
    let analysis: ChangeImpactSnapshot?

    @State private var selectedTab: RepoImpactTab = .overview

    enum RepoImpactTab: String, CaseIterable {
        case overview
        case modules
        case evidence
        case readiness

        var displayName: String {
            switch self {
            case .overview: return String(localized: "Overview")
            case .modules: return String(localized: "Affected modules")
            case .evidence: return String(localized: "Evidence trail")
            case .readiness: return String(localized: "Release readiness")
            }
        }

        var systemImage: String {
            switch self {
            case .overview: return "square.grid.2x2"
            case .modules: return "square.3.layers.3d"
            case .evidence: return "doc.text.magnifyingglass"
            case .readiness: return "checklist"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView

            Divider().overlay(DevPulseVisualStyle.separator)

            // Tab bar
            HStack(spacing: 2) {
                ForEach(RepoImpactTab.allCases, id: \.self) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Label(tab.displayName, systemImage: tab.systemImage)
                            .font(.callout)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                selectedTab == tab
                                    ? Color.accentColor.opacity(0.14)
                                    : Color.clear
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, DevPulseVisualStyle.pageInset)

            Divider().overlay(DevPulseVisualStyle.separator)

            // Content
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch selectedTab {
                    case .overview:
                        impactOverviewContent
                    case .modules:
                        impactModulesContent
                    case .evidence:
                        impactEvidenceContent
                    case .readiness:
                        readinessContent
                    }
                }
                .padding(DevPulseVisualStyle.pageInset)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "chart.bar.doc.horizontal")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Change impact analysis")
                    .font(.headline)
            }

            Text(repository.name)
                .font(.title2.weight(.semibold))

            if let analysis {
                HStack(spacing: 8) {
                    Label(analysis.scope.displayName, systemImage: "arrow.triangle.branch")
                    if let readiness = analysis.releaseReadiness {
                        Label(readiness.level.displayName, systemImage: readiness.level.systemImage)
                            .foregroundStyle(readinessColor(readiness.level))
                    }
                    Text("\(analysis.changedFileCount) files · \(analysis.affectedModuleCount) modules")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(DevPulseVisualStyle.pageInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var impactOverviewContent: some View {
        Group {
            if let analysis {
                // Category breakdown
                categoryBreakdownSection(analysis.categoryBreakdown)

                // Scope and risk
                HStack(spacing: 8) {
                    infoCard(
                        title: String(localized: "Change scope"),
                        value: analysis.scope.displayName,
                        detail: String(localized: "Affects \(analysis.affectedModuleCount) modules")
                    )
                    infoCard(
                        title: String(localized: "Baseline status"),
                        value: analysis.baselineState.stateLabel,
                        detail: analysis.baselineState.baselineBranch ?? String(localized: "Not set")
                    )
                }

                // Verification scope
                if !analysis.verificationScope.isEmpty {
                    verificationScopeSection(analysis.verificationScope)
                }

                // Direct changes
                if !analysis.changes.isEmpty {
                    directChangesSection(analysis.changes)
                }
            } else {
                noAnalysisView
            }
        }
    }

    private var impactModulesContent: some View {
        Group {
            if let analysis, !analysis.modules.isEmpty {
                let sorted = analysis.modules.sorted {
                    $0.confidence.sortOrder < $1.confidence.sortOrder
                }
                ForEach(sorted, id: \.id) { module in
                    moduleRow(module)
                }
            } else {
                Text("No affected modules found yet")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }

    private var impactEvidenceContent: some View {
        Group {
            if let analysis {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Evidence trail")
                        .font(.headline)

                    Text("The following evidence supports the current change impact conclusion:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    // Baseline evidence
                    evidenceCard(
                        title: String(localized: "Baseline branch"),
                        items: [
                            String(
                                localized:
                                    "Baseline: \(analysis.baselineState.baselineBranch ?? String(localized: "Not set"))"
                            ),
                            String(localized: "Status: \(analysis.baselineState.stateLabel)"),
                            String(
                                localized:
                                    "Degraded: \(analysis.baselineState.isDegraded ? String(localized: "Yes") : String(localized: "No"))"
                            ),
                        ]
                    )

                    // Change evidence
                    evidenceCard(
                        title: String(localized: "Change evidence"),
                        items: analysis.changes.prefix(10).map { change in
                            let status = change.changeKind.displayName
                            let category = change.category.displayName
                            let file = (change.filePath as NSString).lastPathComponent
                            return "\(status) [\(category)] \(file)"
                        }
                            + (analysis.changes.count > 10
                                ? [String(localized: "and \(analysis.changes.count - 10) other files")] : [])
                    )

                    // Module evidence
                    let evidenceModules = analysis.modules.filter { !$0.evidence.isEmpty }
                    if !evidenceModules.isEmpty {
                        evidenceCard(
                            title: String(localized: "Module evidence"),
                            items: evidenceModules.flatMap { module in
                                ["\(module.name) (\(module.confidence.displayName)):"]
                                    + module.evidence.map { "  \($0)" }
                            }
                        )
                    }

                    // Propagation evidence
                    let propEdges = analysis.impactEdges
                    if !propEdges.isEmpty {
                        evidenceCard(
                            title: String(localized: "Dependency propagation path"),
                            items: propEdges.prefix(10).map { edge in
                                "\(edge.kind.displayName): ... → \(edge.toModuleID) (\(String(format: "%.1f", edge.weight)))"
                            }
                                + (propEdges.count > 10
                                    ? [String(localized: "and \(propEdges.count - 10) other dependencies")] : [])
                        )
                    }
                }
            } else {
                noAnalysisView
            }
        }
    }

    private var readinessContent: some View {
        Group {
            if let analysis, let readiness = analysis.releaseReadiness {
                VStack(alignment: .leading, spacing: 12) {
                    // Summary
                    HStack(spacing: 8) {
                        Image(systemName: readiness.level.systemImage)
                            .font(.title)
                            .foregroundStyle(readinessColor(readiness.level))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(readiness.summary)
                                .font(.headline)
                            Text(readiness.primaryExplanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DevPulseVisualStyle.surface)
                    .clipShape(RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius))

                    // Blocking signals
                    if !readiness.blockingSignals.isEmpty {
                        Text("Blocking items")
                            .font(.headline)
                        ForEach(readiness.blockingSignals) { signal in
                            signalRow(signal)
                        }
                    }

                    // Attention signals
                    if !readiness.attentionSignals.isEmpty {
                        Text("Attention")
                            .font(.headline)
                        ForEach(readiness.attentionSignals) { signal in
                            signalRow(signal)
                        }
                    }

                    // All clear
                    if readiness.signals.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.green)
                            Text("All checks passed")
                                .font(.headline)
                            Text("This repository is ready for release")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    }
                }
            } else {
                noAnalysisView
            }
        }
    }

    private func categoryBreakdownSection(_ breakdown: [ChangeCategory: Int]) -> some View {
        let sorted = breakdown.sorted { $0.key.sortOrder < $1.key.sortOrder }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Change categories")
                .font(.headline)
            HStack(spacing: 6) {
                ForEach(sorted, id: \.key) { category, count in
                    HStack(spacing: 4) {
                        Image(systemName: category.systemImage)
                            .font(.caption)
                        Text("\(category.displayName) \(count)")
                            .font(.caption)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(DevPulseVisualStyle.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func infoCard(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius))
    }

    private func verificationScopeSection(_ scope: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Verification scope")
                .font(.headline)
            ForEach(scope, id: \.self) { item in
                Label(item, systemImage: "target")
                    .font(.caption)
            }
        }
        .padding()
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius))
    }

    private func directChangesSection(_ changes: [ChangeEntry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Direct changes (\(changes.count))")
                .font(.headline)
            ForEach(changes.prefix(20)) { change in
                HStack(spacing: 6) {
                    changeKindBadge(change.changeKind)
                    Text("(\(change.category.displayName))", comment: "Change category label")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .hidden()
                    Image(systemName: change.category.systemImage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text((change.filePath as NSString).lastPathComponent)
                        .font(.caption)
                    if let commitSummary = change.commitSummary {
                        Text("· \(commitSummary)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            if changes.count > 20 {
                Text(String(localized: "and \(changes.count - 20) other files"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func changeKindBadge(_ kind: ChangeKind) -> some View {
        Text(kind.displayName)
            .font(.caption2)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(changeKindColor(kind).opacity(0.15))
            .foregroundStyle(changeKindColor(kind))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private func changeKindColor(_ kind: ChangeKind) -> Color {
        switch kind {
        case .added: return .green
        case .modified: return .blue
        case .deleted: return .red
        case .renamed: return .orange
        case .copied: return .teal
        case .untracked: return .gray
        case .conflicted: return .purple
        }
    }

    private func moduleRow(_ module: AffectedModule) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Image(systemName: self.systemImage(for: module.kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(module.name)
                        .fontWeight(.medium)
                    Text(module.kind.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text("Confidence: \(module.confidence.displayName)")
                    Text("·")
                    Text("Changes: \(module.changeCount) files")
                    if !module.propagatedFrom.isEmpty {
                        Text("·")
                        Text("Propagated from: \(module.propagatedFrom.joined(separator: ", "))")
                            .lineLimit(1)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            Spacer()
        }
        .padding(8)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func signalRow(_ signal: ReadinessSignal) -> some View {
        HStack(spacing: 8) {
            Image(systemName: signal.systemImage)
                .foregroundStyle(readinessColor(signal.level))
            VStack(alignment: .leading, spacing: 2) {
                Text(signal.title)
                    .fontWeight(.medium)
                Text(signal.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !signal.evidence.isEmpty {
                    ForEach(signal.evidence, id: \.self) { item in
                        Text(item)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer()
        }
        .padding(8)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func evidenceCard(title: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var noAnalysisView: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No change impact analysis data yet")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("Analysis is generated automatically after a repository scan")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    private func readinessColor(_ level: ReleaseReadinessLevel) -> Color {
        switch level {
        case .ready: return .green
        case .attention: return .orange
        case .blocked: return .red
        case .unknown: return .gray
        }
    }

    private func systemImage(for kind: ModuleKind) -> String {
        switch kind {
        case .app: return "app"
        case .framework: return "square.stack.3d.up"
        case .library: return "books.vertical"
        case .testTarget: return "checklist"
        case .widgetExtension: return "square.grid.2x2"
        case .package: return "shippingbox"
        case .workspace: return "rectangle.3.group"
        case .unknown: return "questionmark"
        }
    }
}

// MARK: - Workspace impact view

struct WorkspaceImpactView: View {
    let workspace: Workspace
    let analyses: [String: ChangeImpactSnapshot]

    @State private var showDetail = false

    var body: some View {
        let overallLevel = aggregateReadinessLevel()
        let totalChanges = analyses.values.reduce(0) { $0 + $1.changedFileCount }
        let totalModules = analyses.values.reduce(0) { $0 + $1.affectedModuleCount }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: overallLevel.systemImage)
                    .font(.title3)
                    .foregroundStyle(readinessColor(overallLevel))
                    .accessibilityLabel(workspaceImpactLevelLabel(overallLevel))
                Text("Workspace impact analysis")
                    .font(.headline)
                Spacer()
                Text("\(analyses.count) repositories · \(totalChanges) changes · \(totalModules) modules")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Category aggregation
            let aggregateCategories = aggregateCategories()
            if !aggregateCategories.isEmpty {
                HStack(spacing: 4) {
                    ForEach(aggregateCategories.prefix(5), id: \.0) { cat, count in
                        Label("\(cat.displayName):\(count)", systemImage: cat.systemImage)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DevPulseVisualStyle.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
            }

            // Cross-repo edges
            let crossEdges = analyses.values.flatMap(\.impactEdges)
            if !crossEdges.isEmpty {
                Text("Cross-repository dependencies: \(crossEdges.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .accessibilityElement(children: .combine)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius))
    }

    private func workspaceImpactLevelLabel(_ level: ReleaseReadinessLevel) -> String {
        switch level {
        case .ready: return String(localized: "Release ready")
        case .attention: return String(localized: "Needs attention")
        case .blocked: return String(localized: "Release blocked")
        case .unknown: return String(localized: "Unknown")
        }
    }

    private func aggregateReadinessLevel() -> ReleaseReadinessLevel {
        let levels = analyses.values.compactMap { $0.releaseReadiness?.level }
        if levels.contains(.blocked) { return .blocked }
        if levels.contains(.attention) { return .attention }
        if levels.contains(.ready) { return .ready }
        return .unknown
    }

    private func aggregateCategories() -> [(ChangeCategory, Int)] {
        var combined: [ChangeCategory: Int] = [:]
        for analysis in analyses.values {
            for (cat, count) in analysis.categoryBreakdown {
                combined[cat, default: 0] += count
            }
        }
        return combined.sorted { $0.key.sortOrder < $1.key.sortOrder }
    }

    private func readinessColor(_ level: ReleaseReadinessLevel) -> Color {
        switch level {
        case .ready: return .green
        case .attention: return .orange
        case .blocked: return .red
        case .unknown: return .gray
        }
    }
}
