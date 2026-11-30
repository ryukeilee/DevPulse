import SwiftUI

extension SettingsView {
    // MARK: - Launch At Login

    var launchAtLoginSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsSectionHeader(
                title: String(localized: "Launch at Login"),
                subtitle: String(
                    localized:
                        "Control whether DevPulse starts automatically after you log in to macOS."
                ),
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
                        Text("Start DevPulse automatically")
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
                    Button("Open System Settings") {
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
                title: String(localized: "Data Backup"),
                subtitle: String(
                    localized:
                        "Manage local backups, restores and automatic backup policies. All data stays on this Mac."
                ),
                systemImage: "externaldrive.badge.checkmark"
            )

            HStack {
                Text("Automatic backups")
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
                Text("Backup mode")
                    .font(.caption)
                Spacer()
                Picker("", selection: .constant(BackupPrivacyMode.standard)) {
                    Text("Standard (redacted)").tag(BackupPrivacyMode.standard)
                    Text("Full").tag(BackupPrivacyMode.full)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Text("Retention count")
                    .font(.caption)
                Spacer()
                Text("Up to 10")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Text("Backup interval")
                    .font(.caption)
                Spacer()
                Text("Daily")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(DevPulseVisualStyle.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Text(
                "Backups are stored in the local Application Support folder and never leave this Mac. Open the Backup tab to manage backup files."
            )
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
            return String(localized: "Enabled")
        case .requiresApproval:
            return String(localized: "Awaiting approval")
        case .notRegistered:
            return String(localized: "Not enabled")
        case .notFound:
            return String(localized: "App not found")
        case .unknown:
            return String(localized: "Unknown status")
        }
    }

    private var launchAtLoginStatusDetail: String {
        if launchAtLoginController.isUpdating {
            return String(localized: "Updating the system login item status.")
        }
        return launchAtLoginController.diagnostics.detail
    }
}
