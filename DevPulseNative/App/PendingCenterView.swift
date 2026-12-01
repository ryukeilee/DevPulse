import SwiftUI

private enum PendingCenterPagination {
    /// Maximum items displayed per page to keep memory bounded.
    static let pageSize = 200
}

private enum PendingCenterScope: String, CaseIterable {
    case current
    case completed
    case all

    var displayName: String {
        switch self {
        case .current: return String(localized: "Current")
        case .completed: return String(localized: "Completed")
        case .all: return String(localized: "All")
        }
    }

    func apply(to items: [PendingItem]) -> [PendingItem] {
        switch self {
        case .current:
            return items.filter { $0.status != .resolved && $0.status != .permanentlyIgnored }
        case .completed:
            return items.filter { $0.status == .resolved || $0.status == .permanentlyIgnored }
        case .all:
            return items
        }
    }
}

struct PendingCenterView: View {
    @EnvironmentObject private var updates: TabUpdateScope
    private var scheduler: ScanScheduler { updates.scheduler }
    @State private var filter = PendingItemFilter()
    @State private var scope: PendingCenterScope = .current
    @State private var sortOrder: PendingItemSortOrder = .severity
    @State private var showDetailItem: PendingItem?
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(DevPulseVisualStyle.separator)
            filterBar
            Divider().overlay(DevPulseVisualStyle.separator)
            contentList
        }
        .onAppear { scheduler.ensurePendingItemsLoaded() }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $showDetailItem) {
            PendingItemDetailView(item: $0).environmentObject(scheduler)
        }
        .onChange(of: filter.searchText) { _, _ in page = 0 }
        .onChange(of: scope) { _, _ in page = 0 }
        .onChange(of: sortOrder) { _, _ in page = 0 }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.full").font(.title3).foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Wrap-up items").font(.title3.weight(.semibold))
                Text(headerSummary).font(.caption).foregroundStyle(.secondary)
                if allItemsCount > PendingCenterPagination.pageSize {
                    Text("Showing \(min(pagedItems.count, allItemsCount))/\(allItemsCount)")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }.padding(.horizontal, DevPulseVisualStyle.pageInset).padding(.vertical, 10)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search projects or items…", text: $filter.searchText).textFieldStyle(.plain)
            }.padding(6).background(DevPulseVisualStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(maxWidth: 260)

            Picker("Scope", selection: $scope) {
                ForEach(PendingCenterScope.allCases, id: \.self) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 190)

            Spacer()

            Picker("Sort", selection: $sortOrder) {
                ForEach(PendingItemSortOrder.allCases, id: \.self) { order in
                    Text(order.displayName).tag(order)
                }
            }
            .frame(width: 130)
        }.padding(.horizontal, DevPulseVisualStyle.pageInset).padding(.vertical, 6)
    }

    @ViewBuilder
    private var contentList: some View {
        if sortedItems.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "tray").font(.system(size: 36)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(emptyStateTitle).font(.headline)
                Text(emptyStateMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer()
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(pagedItems) { item in
                    PendingItemRowView(item: item)
                        .onTapGesture { showDetailItem = item }
                }
                if allItemsCount > (page + 1) * PendingCenterPagination.pageSize {
                    HStack {
                        Spacer()
                        Button("Load more…") {
                            page += 1
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
            }.listStyle(.plain)
        }
    }

    private var activeItems: [PendingItem] {
        scheduler.pendingItems.filter { $0.status != .resolved && $0.status != .permanentlyIgnored }
    }

    private var headerSummary: String {
        if activeItems.isEmpty {
            return String(localized: "Nothing needs wrapping up right now")
        }
        let repositoryCount = Set(activeItems.compactMap(\.repositoryID)).count
        return String(localized: "\(activeItems.count) items · \(repositoryCount) projects")
    }

    private var emptyStateTitle: String {
        filter.searchText.isEmpty ? String(localized: "No pending items") : String(localized: "No matching items")
    }

    private var emptyStateMessage: String {
        if !filter.searchText.isEmpty {
            return String(localized: "Try a different keyword or another scope.")
        }
        switch scope {
        case .current:
            return String(
                localized:
                    "Uncommitted changes, unpushed commits and other unfinished states appear here automatically after a scan."
            )
        case .completed:
            return String(localized: "Items that recovered automatically or were permanently ignored stay here.")
        case .all:
            return String(localized: "After a scan, every detected item is collected here.")
        }
    }

    private var allItemsCount: Int { sortedItems.count }

    private var sortedItems: [PendingItem] {
        sortOrder.sort(scope.apply(to: filter.apply(to: scheduler.pendingItems)))
    }

    /// Only show a bounded page of items, loaded on demand.
    private var pagedItems: [PendingItem] {
        let all = sortedItems
        let end = min((page + 1) * PendingCenterPagination.pageSize, all.count)
        return Array(all[all.startIndex..<end])
    }
}

private struct PendingItemRowView: View {
    let item: PendingItem
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(severityColor.opacity(0.12)).frame(width: 32, height: 32)
                Image(systemName: item.source.systemImage).font(.caption).foregroundStyle(severityColor)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.callout.weight(.medium)).lineLimit(1)
                Text(item.explanation).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    if let repositoryName = item.repositoryName {
                        Text(repositoryName)
                    } else if let workspaceName = item.workspaceName {
                        Text(workspaceName)
                    }
                    Text(item.source.displayName)
                    Text(item.status.displayName)
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            Spacer()
        }.padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
    }

    private var severityColor: Color {
        switch item.severity {
        case .tip: return .secondary
        case .low: return .blue
        case .medium: return .orange
        case .high: return .red
        case .critical: return Color(red: 0.5, green: 0.0, blue: 0.0)
        }
    }
}
