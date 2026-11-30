import AppKit
import SwiftUI

extension SettingsView {
    // MARK: - Default scan locations

    var defaultScanLocationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: "默认扫描目录",
                subtitle: "按分组启用常见目录；未找到的目录会直接提示，并提供可执行操作。",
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
                title: "自定义扫描目录",
                subtitle: "添加需要持续扫描的本地仓库根目录。",
                systemImage: "folder.badge.plus"
            )

            if !scheduler.scanDirectories.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(scheduler.scanDirectories.enumerated()), id: \.element.id) { index, directory in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(directory.path)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if !directoryExists(directory.path) {
                                Text("当前不存在")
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
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("移除扫描目录")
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
                    TextField("输入仓库根目录路径", text: $newCustomPath)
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
                    Button("添加") {
                        addCustomDirectory(newCustomPath.trimmingCharacters(in: .whitespaces))
                    }
                    .buttonStyle(SettingsCompactButtonStyle())
                    .disabled(newCustomPath.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button("选择…") {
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
        panel.prompt = "选择"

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
        panel.prompt = "选择"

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
                ?? "无法添加该扫描目录，请选择可访问的文件夹。"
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
            scheduler.scanRootAccessWarning = "无法创建目录：\(compactHomeRelativePath(normalized))。"
        }
    }

    private var defaultScanGroups: [DefaultScanGroup] {
        [
            DefaultScanGroup(
                title: "开发工作区",
                subtitle: "优先覆盖常见代码目录",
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
                title: "常用位置",
                subtitle: "补充桌面和文稿等常见入口",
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
                    DisclosureGroup("未找到的预设目录（\(missingPaths.count)）") {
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

                        Text(metadata.title)
                            .font(.caption.weight(.semibold))

                        defaultScanStatusBadge(exists: exists)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(isExpanded ? "收起" : "展开")\(metadata.title)详情")

                Spacer(minLength: 8)

                Toggle(
                    "启用\(metadata.title)扫描",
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
                        Text("路径不存在")
                            .font(.caption2)
                            .foregroundStyle(.red)

                        HStack(spacing: 8) {
                            Button("创建并启用") {
                                createBuiltInDirectoryAndEnable(path)
                            }
                            .buttonStyle(SettingsCompactButtonStyle())

                            Menu {
                                Button("选择其他位置") {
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
                        Button("创建并启用") {
                            createBuiltInDirectoryAndEnable(path)
                        }
                        .buttonStyle(SettingsCompactButtonStyle())

                        Menu {
                            Button("选择其他位置") {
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
                Button("创建并启用") {
                    createBuiltInDirectoryAndEnable(path)
                }
                .buttonStyle(SettingsCompactButtonStyle())

                Menu {
                    Button("选择其他位置") {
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
        Label("更多", systemImage: "ellipsis")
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
                Text("路径不存在")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func defaultScanStatusBadge(exists: Bool) -> some View {
        Text(exists ? "可用" : "未找到")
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
            return ("开发", "常见 Xcode 与本地开发目录")
        case "Projects":
            return ("项目", "通用项目根目录")
        case "Code":
            return ("代码", "轻量代码目录")
        case "Workspace":
            return ("工作区", "多项目工作区目录")
        case "GitHub":
            return ("GitHub", "克隆仓库常用位置")
        case "Desktop":
            return ("桌面", "临时放置的仓库目录")
        case "Documents":
            return ("文稿", "文稿中的项目目录")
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
