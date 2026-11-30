import SwiftUI

extension SettingsView {
    // MARK: - Launch At Login

    var launchAtLoginSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: "登录后启动",
                subtitle: "控制 DevPulse 是否在登录 macOS 后自动运行。",
                systemImage: "power.circle"
            )

            HStack(alignment: .center, spacing: 12) {
                Toggle(
                    isOn: Binding(
                        get: { launchAtLoginController.isEnabled },
                        set: { launchAtLoginController.setEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("自动启动 DevPulse")
                            .font(.caption.weight(.semibold))
                        Text(launchAtLoginStatusDetail)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
                .disabled(launchAtLoginController.isUpdating)
                .layoutPriority(1)

                Spacer(minLength: 8)

                Label(launchAtLoginStatusLabel, systemImage: severitySymbol(launchAtLoginSeverity))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(severityColor(launchAtLoginSeverity))
                    .fixedSize()

                if launchAtLoginController.status == .requiresApproval || launchAtLoginController.status == .notFound {
                    Button("打开系统设置") {
                        launchAtLoginController.openSystemSettings()
                    }
                    .buttonStyle(SettingsCompactButtonStyle(tint: severityColor(launchAtLoginSeverity)))
                    .fixedSize()
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(severityBackground(launchAtLoginSeverity))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .settingsSectionSurface()
    }

    // MARK: - Backup settings

    var backupSettingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: "数据备份",
                subtitle: "管理本地备份、恢复与自动备份策略。所有数据仅保存在本机。",
                systemImage: "externaldrive.badge.checkmark"
            )

            HStack {
                Text("自动备份")
                    .font(.caption)
                Spacer()
                Toggle("", isOn: .constant(true))
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Text("备份模式")
                    .font(.caption)
                Spacer()
                Picker("", selection: .constant(BackupPrivacyMode.standard)) {
                    Text("标准（脱敏）").tag(BackupPrivacyMode.standard)
                    Text("完整").tag(BackupPrivacyMode.full)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Text("保留数量")
                    .font(.caption)
                Spacer()
                Text("最多 10 个")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Text("自动备份间隔")
                    .font(.caption)
                Spacer()
                Text("每天")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Text("备份存储在本地 App 支持目录，不会离开本机。转到「备份」标签页管理备份文件。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .settingsSectionSurface()
    }

    // MARK: - Launch At Login status

    private var launchAtLoginSeverity: DiagnosticsSeverity {
        switch launchAtLoginController.diagnostics.severity {
        case .normal:
            return .normal
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }

    private var launchAtLoginStatusLabel: String {
        switch launchAtLoginController.status {
        case .enabled:
            return "已启用"
        case .requiresApproval:
            return "等待批准"
        case .notRegistered:
            return "未启用"
        case .notFound:
            return "未找到应用"
        case .unknown:
            return "状态未知"
        }
    }

    private var launchAtLoginStatusDetail: String {
        if launchAtLoginController.isUpdating {
            return "正在更新系统登录项状态。"
        }
        return launchAtLoginController.diagnostics.detail
    }
}
