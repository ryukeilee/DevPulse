import SwiftUI

extension SettingsView {
    // MARK: - Repository scan scope

    var repositoryScanScopeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: String(localized: "Repository Scan Scope"),
                subtitle: String(
                    localized:
                        "Ignore repositories you do not care about from the current scan results, and restore them at any time."
                ),
                systemImage: "line.3.horizontal.decrease.circle"
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Repositories in the current scan")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if scheduler.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(String(localized: "Scanning"))
                    }
                    Text("\(scheduler.lastResult.repositories.count) items")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if scheduler.lastResult.repositories.isEmpty {
                    Text("The last scan has no repositories to manage yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(scheduler.lastResult.repositories.enumerated()), id: \.element.id) {
                            index, repository in
                            activeRepositoryScopeRow(repository)

                            if index < scheduler.lastResult.repositories.count - 1 {
                                Divider()
                                    .overlay(DevPulseVisualStyle.separator)
                                    .padding(.leading, 30)
                            }
                        }
                    }
                    .settingsInnerSurface()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Ignored repositories")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text("\(scheduler.ignoredRepositories.count) items")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if scheduler.ignoredRepositories.isEmpty {
                    Text("No ignored repositories yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(scheduler.ignoredRepositories.enumerated()), id: \.element.id) { index, ignored in
                            ignoredRepositoryScopeRow(ignored)

                            if index < scheduler.ignoredRepositories.count - 1 {
                                Divider()
                                    .overlay(DevPulseVisualStyle.separator)
                                    .padding(.leading, 30)
                            }
                        }
                    }
                    .settingsInnerSurface()
                }
            }
        }
        .settingsSectionSurface()
    }

    private func activeRepositoryScopeRow(_ repository: RepositorySnapshot) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "shippingbox")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(repository.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(RepositoryPathPresentation.compactPath(repository.path))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button("Ignore", role: .destructive) {
                pendingIgnoreRepository = repository
            }
            .buttonStyle(SettingsCompactButtonStyle(tint: .orange))
            .help("Ignore this repository")
            .accessibilityLabel(String(localized: "Ignore repository: \(repository.name)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func ignoredRepositoryScopeRow(_ ignored: IgnoredRepository) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(ignored.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(ignored.displayPath)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button("Restore") {
                scheduler.restoreIgnoredRepository(path: ignored.path)
            }
            .buttonStyle(SettingsCompactButtonStyle())
            .help("Restore and rescan this repository immediately")
            .accessibilityLabel(String(localized: "Restore repository: \(ignored.name)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}
