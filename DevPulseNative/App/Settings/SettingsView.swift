import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var updates: TabUpdateScope
    var scheduler: ScanScheduler { updates.scheduler }
    @EnvironmentObject var launchAtLoginController: LaunchAtLoginController
    @Binding var scrollTarget: SettingsScrollTarget?
    @State var newCustomPath: String = ""
    @State var customPathError: String?
    @State var expandedDefaultScanPaths: Set<String> = []
    @State var pendingIgnoreRepository: RepositorySnapshot?
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    defaultScanLocationsSection
                    customScanDirectoriesSection
                    repositoryScanScopeSection
                    launchAtLoginSection
                    backupSettingsSection
                    diagnosticsSection
                        .id(SettingsScrollTarget.diagnostics)
                }
                .padding(DevPulseVisualStyle.pageInset)
                .onAppear {
                    launchAtLoginController.refreshStatus()
                    scrollToTargetIfNeeded(using: proxy)
                }
                .onChange(of: scrollTarget) { _, _ in
                    scrollToTargetIfNeeded(using: proxy)
                }
            }
            .alert(item: $pendingIgnoreRepository) { repository in
                Alert(
                    title: Text("忽略 \(repository.name)？"),
                    message: Text("确认后，DevPulse 将不再扫描或显示此仓库；可在本页恢复。"),
                    primaryButton: .destructive(Text("忽略")) {
                        scheduler.ignoreRepository(path: repository.path)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
    }
    private func scrollToTargetIfNeeded(using proxy: ScrollViewProxy) {
        guard let scrollTarget else { return }

        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(scrollTarget, anchor: .top)
        }
        self.scrollTarget = nil
    }

    // MARK: - Default scan locations
}
