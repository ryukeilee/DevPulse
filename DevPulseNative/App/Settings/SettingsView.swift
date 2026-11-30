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
                    title: Text("Ignore \(repository.name)?"),
                    message: Text(
                        "DevPulse will stop scanning and showing this repository. You can restore it on this page."
                    ),
                    primaryButton: .destructive(Text("Ignore")) {
                        scheduler.ignoreRepository(path: repository.path)
                    },
                    secondaryButton: .cancel(Text("Cancel"))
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
}
