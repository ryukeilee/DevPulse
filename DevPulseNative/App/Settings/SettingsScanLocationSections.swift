import AppKit
import SwiftUI

extension SettingsView {
    // MARK: - Default scan locations

    var defaultScanLocationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: String(localized: "Default Scan Locations"),
                subtitle: String(
                    localized:
                        "Enable common folders by group. Missing folders are called out directly with an action you can take."
                ),
                systemImage: "house"
            )

            ForEach(defaultScanGroups) { group in
                defaultScanGroupSection(group)
            }
        }
        .settingsSectionSurface()
    }

    // MARK: - Custom scan directories

    var customScanDirectoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: String(localized: "Custom Scan Directories"),
                subtitle: String(localized: "Add local repository root folders to keep scanning."),
                systemImage: "folder.badge.plus"
            )

            if !scheduler.scanDirectories.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(scheduler.scanDirectories.enumerated()), id: \.element.id) { index, directory in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(directory.path)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if !directoryExists(directory.path) {
                                Text("Not available")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.red)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.red.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            Spacer()
                            Button(role: .destructive) {
                                scheduler.removeCustomPath(directory.path)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .accessibilityHidden(true)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Remove scan directory")
                            .accessibilityLabel(String(localized: "Remove scan directory"))
                        }
                        .frame(minHeight: 36)
                        .padding(.horizontal, 10)

                        if index < scheduler.scanDirectories.count - 1 {
                            Divider()
                                .overlay(DevPulseVisualStyle.separator)
                                .padding(.leading, 32)
                        }
                    }
                }
                .settingsInnerSurface()
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    TextField("Enter a repository root path", text: $newCustomPath)
                        .font(.caption)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DevPulseVisualStyle.strongerSurface)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(DevPulseVisualStyle.separator, lineWidth: 0.5)
                        }
                    Button("Add") {
                        addCustomDirectory(newCustomPath.trimmingCharacters(in: .whitespaces))
                    }
                    .buttonStyle(SettingsCompactButtonStyle())
                    .disabled(newCustomPath.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button("Choose…") {
                        chooseDirectory()
                    }
                    .buttonStyle(SettingsCompactButtonStyle())
                }

                if let customPathError {
                    Label(customPathError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onChange(of: newCustomPath) { _, _ in customPathError = nil }
        }
        .settingsSectionSurface()
    }

    // MARK: - Scan directory actions

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Choose")

        if panel.runModal() == .OK, let url = panel.url {
            addCustomDirectory(url.path)
        }
    }

    private func chooseDirectoryAndRefresh() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Choose")

        if panel.runModal() == .OK, let url = panel.url {
            addCustomDirectory(url.path)
        }
    }

    private func setBuiltInDirectoryEnabled(_ path: String, enabled: Bool) {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)
        let wasEnabled = scheduler.isBuiltInEnabled(path: normalized)
        guard wasEnabled != enabled else {
            return
        }

        scheduler.toggleBuiltIn(path: normalized, enabled: enabled)
    }

    private func addCustomDirectory(_ path: String) {
        if scheduler.addCustomPath(path) {
            newCustomPath = ""
            customPathError = nil
        } else {
            customPathError =
                scheduler.scanRootAccessWarning
                ?? String(localized: "Cannot add this scan directory. Choose a folder you can access.")
        }
    }

    private func createBuiltInDirectoryAndEnable(_ path: String) {
        let normalized = ScanLocationProvider.normalizePersistedPath(path)

        do {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: normalized),
                withIntermediateDirectories: true
            )
            addCustomDirectory(normalized)
        } catch {
            scheduler.scanRootAccessWarning = String(
                localized: "Cannot create directory: \(compactHomeRelativePath(normalized))."
            )
        }
    }

    private var defaultScanGroups: [DefaultScanGroup] {
        [
            DefaultScanGroup(
                title: String(localized: "Development Workspaces"),
                subtitle: String(localized: "Covers common code folders first"),
                layout: .standard,
                paths: [
                    ScanLocationProvider.expandTilde("~/Developer"),
                    ScanLocationProvider.expandTilde("~/Projects"),
                    ScanLocationProvider.expandTilde("~/Code"),
                    ScanLocationProvider.expandTilde("~/Workspace"),
                    ScanLocationProvider.expandTilde("~/GitHub"),
                ]
            ),
            DefaultScanGroup(
                title: String(localized: "Common Locations"),
                subtitle: String(localized: "Adds common entry points such as Desktop and Documents"),
                layout: .compactDisclosure,
                paths: [
                    ScanLocationProvider.expandTilde("~/Desktop"),
                    ScanLocationProvider.expandTilde("~/Documents"),
                ]
            ),
        ]
    }

    @ViewBuilder
    private func defaultScanGroupSection(_ group: DefaultScanGroup) -> some View {
        switch group.layout {
        case .standard:
            let visiblePaths = group.paths.filter { path in
                return directoryExists(path) || scheduler.isBuiltInEnabled(path: path)
            }
            let missingPaths = group.paths.filter { path in
                return !directoryExists(path) && !scheduler.isBuiltInEnabled(path: path)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(group.title)
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(group.subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                ForEach(visiblePaths, id: \.self) { path in
                    defaultScanToggleRow(for: path)
                }

                if !missingPaths.isEmpty {
                    DisclosureGroup("Missing preset folders (\(missingPaths.count))") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(missingPaths, id: \.self) { path in
                                missingDefaultScanRow(for: path)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption)
                }
            }
            .padding(10)
            .settingsInnerSurface()

        case .compactDisclosure:
            compactDefaultScanGroupSection(group)
        }
    }

    private func compactDefaultScanGroupSection(_ group: DefaultScanGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(group.title)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.horizontal, 10)

            Divider()
                .overlay(DevPulseVisualStyle.separator)

            ForEach(Array(group.paths.enumerated()), id: \.element) { index, path in
                compactDefaultScanRow(for: path)

                if index < group.paths.count - 1 {
                    Divider()
                        .overlay(DevPulseVisualStyle.separator)
                        .padding(.leading, 10)
                }
            }
        }
        .settingsInnerSurface()
    }

    private func compactDefaultScanRow(for path: String) -> some View {
        let metadata = builtInDirectoryMetadata(for: path)
        let exists = directoryExists(path)
        let isExpanded = expandedDefaultScanPaths.contains(path)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    toggleDefaultScanDetails(for: path)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                            .accessibilityHidden(true)

                        Text(metadata.title)
                            .font(.caption.weight(.semibold))

                        defaultScanStatusBadge(exists: exists)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isExpanded
                        ? String(localized: "Collapse \(metadata.title) details")
                        : String(localized: "Expand \(metadata.title) details")
                )

                Spacer(minLength: 8)

                Toggle(
                    "Enable \(metadata.title) scanning",
                    isOn: Binding(
                        get: { scheduler.isBuiltInEnabled(path: path) },
                        set: { setBuiltInDirectoryEnabled(path, enabled: $0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!exists && !scheduler.isBuiltInEnabled(path: path))
            }
            .frame(minHeight: 38)
            .padding(.horizontal, 10)

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text(metadata.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(compactHomeRelativePath(path))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !exists {
                        Text("Path does not exist")
                            .font(.caption2)
                            .foregroundStyle(.red)

                        HStack(spacing: 8) {
                            Button("Create and enable") {
                                createBuiltInDirectoryAndEnable(path)
                            }
                            .buttonStyle(SettingsCompactButtonStyle())

                            Menu {
                                Button("Choose another location") {
                                    chooseDirectoryAndRefresh()
                                }
                            } label: {
                                settingsMoreMenuLabel
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.leading, 26)
                .padding(.trailing, 10)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func toggleDefaultScanDetails(for path: String) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if expandedDefaultScanPaths.contains(path) {
                expandedDefaultScanPaths.remove(path)
            } else {
                expandedDefaultScanPaths.insert(path)
            }
        }
    }

    @ViewBuilder
    private func defaultScanToggleRow(for path: String) -> some View {
        let metadata = builtInDirectoryMetadata(for: path)
        let exists = directoryExists(path)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                defaultScanDirectoryDetails(
                    title: metadata.title,
                    subtitle: metadata.subtitle,
                    path: path,
                    exists: exists
                )

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 8) {
                    if exists {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { scheduler.isBuiltInEnabled(path: path) },
                                set: { setBuiltInDirectoryEnabled(path, enabled: $0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                    } else {
                        Button("Create and enable") {
                            createBuiltInDirectoryAndEnable(path)
                        }
                        .buttonStyle(SettingsCompactButtonStyle())

                        Menu {
                            Button("Choose another location") {
                                chooseDirectoryAndRefresh()
                            }
                        } label: {
                            settingsMoreMenuLabel
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            }
        }
    }

    private func missingDefaultScanRow(for path: String) -> some View {
        let metadata = builtInDirectoryMetadata(for: path)

        return HStack(alignment: .top, spacing: 12) {
            defaultScanDirectoryDetails(
                title: metadata.title,
                subtitle: metadata.subtitle,
                path: path,
                exists: false
            )

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 8) {
                Button("Create and enable") {
                    createBuiltInDirectoryAndEnable(path)
                }
                .buttonStyle(SettingsCompactButtonStyle())

                Menu {
                    Button("Choose another location") {
                        chooseDirectoryAndRefresh()
                    }
                } label: {
                    settingsMoreMenuLabel
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private var settingsMoreMenuLabel: some View {
        Label("More", systemImage: "ellipsis")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(DevPulseVisualStyle.strongerSurface)
            )
    }

    private func defaultScanDirectoryDetails(
        title: String,
        subtitle: String,
        path: String,
        exists: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                defaultScanStatusBadge(exists: exists)
            }
            Text(subtitle)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(compactHomeRelativePath(path))
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if !exists {
                Text("Path does not exist")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func defaultScanStatusBadge(exists: Bool) -> some View {
        Text(exists ? String(localized: "Available") : String(localized: "Not found"))
            .font(.caption2)
            .foregroundColor(exists ? .secondary : .red)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(exists ? Color.secondary.opacity(0.08) : Color.red.opacity(0.08))
            .cornerRadius(6)
    }

    private func builtInDirectoryMetadata(for path: String) -> (title: String, subtitle: String) {
        switch URL(fileURLWithPath: path).lastPathComponent {
        case "Developer":
            return (
                String(localized: "Development"),
                String(localized: "Common Xcode and local development folder")
            )
        case "Projects":
            return (String(localized: "Projects"), String(localized: "General project root folder"))
        case "Code":
            return (String(localized: "Code"), String(localized: "Lightweight code folder"))
        case "Workspace":
            return (String(localized: "Workspace"), String(localized: "Multi-project workspace folder"))
        case "GitHub":
            return ("GitHub", String(localized: "Common location for cloned repositories"))
        case "Desktop":
            return (String(localized: "Desktop"), String(localized: "Folder for repositories kept on the desktop"))
        case "Documents":
            return (String(localized: "Documents"), String(localized: "Project folders inside Documents"))
        default:
            return (URL(fileURLWithPath: path).lastPathComponent, compactHomeRelativePath(path))
        }
    }

    private func compactHomeRelativePath(_ path: String) -> String {
        let home = ScanLocationProvider.resolvedUserHomeDirectory()
        guard path.hasPrefix(home) else { return path }

        let suffix = path.dropFirst(home.count)
        return suffix.isEmpty ? "~" : "~\(suffix)"
    }

    private func directoryExists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
