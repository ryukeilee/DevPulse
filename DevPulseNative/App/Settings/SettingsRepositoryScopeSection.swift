import SwiftUI

extension SettingsView {
    // MARK: - Repository scan scope

    var repositoryScanScopeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: "仓库扫描范围",
                subtitle: "从当前扫描结果中忽略不需要关注的仓库，也可随时恢复。",
                systemImage: "line.3.horizontal.decrease.circle"
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("当前扫描中的仓库")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if scheduler.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("正在扫描")
                    }
                    Text("\(scheduler.lastResult.repositories.count) 个")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if scheduler.lastResult.repositories.isEmpty {
                    Text("最近一次扫描还没有可管理的仓库。")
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
                    Text("已忽略仓库")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text("\(scheduler.ignoredRepositories.count) 个")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if scheduler.ignoredRepositories.isEmpty {
                    Text("还没有忽略的仓库。")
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

            Button("忽略", role: .destructive) {
                pendingIgnoreRepository = repository
            }
            .buttonStyle(SettingsCompactButtonStyle(tint: .orange))
            .help("忽略此仓库")
            .accessibilityLabel("忽略仓库：\(repository.name)")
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

            Button("恢复") {
                scheduler.restoreIgnoredRepository(path: ignored.path)
            }
            .buttonStyle(SettingsCompactButtonStyle())
            .help("恢复并立即重新扫描此仓库")
            .accessibilityLabel("恢复仓库：\(ignored.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}
