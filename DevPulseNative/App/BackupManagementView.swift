import SwiftUI

// MARK: - Backup management view

struct BackupManagementView: View {
    @StateObject private var viewModel = BackupViewModel()
    @State private var selectedBackup: BackupSummary?
    @State private var showDeleteConfirmation = false
    @State private var showRestorePrecheck = false
    @State private var showCreateBackupSheet = false
    @State private var showImportPicker = false

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            Divider()
                .overlay(DevPulseVisualStyle.separator)

            if viewModel.isLoading {
                Spacer()
                ProgressView("Loading backups…")
                    .controlSize(.large)
                Spacer()
            } else if viewModel.backups.isEmpty {
                emptyStateView
            } else {
                backupListView
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showCreateBackupSheet) {
            CreateBackupView(viewModel: viewModel)
        }
        .sheet(isPresented: $showRestorePrecheck) {
            if let backup = selectedBackup {
                RestorePreviewView(
                    backup: backup,
                    viewModel: viewModel
                )
            }
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: [.archive],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.importBackup(from: url)
            }
        }
        .alert(item: $viewModel.alertItem) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .confirmationDialog(
            "Delete this backup?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let backup = selectedBackup {
                    viewModel.deleteBackup(backup)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone. The backup file will be permanently removed.")
        }
        .onAppear {
            viewModel.refresh()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack {
            Image(systemName: "externaldrive.badge.checkmark")
                .font(.title3)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Data Backup")
                .font(.headline)
            Spacer()

            backupCountLabel

            Button {
                showCreateBackupSheet = true
            } label: {
                Label("New backup", systemImage: "plus.circle")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help("Create a full data backup")

            Button {
                showImportPicker = true
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Import a backup file")

            Button {
                viewModel.refresh()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(DevPulseVisualStyle.pageInset)
    }

    private var backupCountLabel: some View {
        Text("\(viewModel.backups.count) backups")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(DevPulseVisualStyle.surface)
            .clipShape(Capsule())
    }

    // MARK: - Empty state

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "externaldrive")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text("No backups yet")
                .font(.title3.weight(.medium))

            Text(
                "Create a backup to protect your repository settings, workspaces and preferences.\nBackups are stored locally and never uploaded to any network service."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(4)

            Button {
                showCreateBackupSheet = true
            } label: {
                Label("Create your first backup", systemImage: "externaldrive.badge.plus")
                    .font(.callout)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)

            Spacer()
        }
        .padding()
    }

    // MARK: - Backup list

    private var backupListView: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(viewModel.backups) { backup in
                    BackupRowView(
                        backup: backup,
                        isSelected: selectedBackup?.id == backup.id,
                        onSelect: { selectedBackup = backup },
                        onVerify: { viewModel.verifyBackup(backup) },
                        onDelete: {
                            selectedBackup = backup
                            showDeleteConfirmation = true
                        },
                        onExport: { viewModel.exportBackup(backup) },
                        onRestore: {
                            selectedBackup = backup
                            showRestorePrecheck = true
                        }
                    )
                    .padding(.horizontal, DevPulseVisualStyle.pageInset)
                }
            }
            .padding(.vertical, 8)
        }
    }
}

// MARK: - Backup row

struct BackupRowView: View {
    let backup: BackupSummary
    let isSelected: Bool
    let onSelect: () -> Void
    let onVerify: () -> Void
    let onDelete: () -> Void
    let onExport: () -> Void
    let onRestore: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Status icon
                Image(systemName: statusIcon)
                    .font(.title3)
                    .foregroundStyle(statusColor)
                    .frame(width: 28)
                    .accessibilityHidden(true)

                // Info
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(formattedDate)
                            .font(.callout.weight(.medium))
                        if backup.isIncremental {
                            Text("Incremental")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.1))
                                .clipShape(Capsule())
                        }
                    }
                    HStack(spacing: 12) {
                        Label("\(backup.entryCount) entries", systemImage: "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Label(formattedSize, systemImage: "arrow.down.circle.dotted")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if !backup.isCompatible {
                            Text("Incompatible")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.red)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(backupRowAccessibilityLabel)

                Spacer()

                // Actions
                HStack(spacing: 4) {
                    Button(action: onRestore) {
                        Image(systemName: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.plain)
                    .help("Restore")
                    .accessibilityLabel(String(localized: "Restore this backup"))
                    .disabled(!backup.isCompatible)

                    Button(action: onVerify) {
                        Image(systemName: "checkmark.shield")
                    }
                    .buttonStyle(.plain)
                    .help("Verify integrity")
                    .accessibilityLabel(String(localized: "Verify backup integrity"))

                    Button(action: onExport) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.plain)
                    .help("Export")
                    .accessibilityLabel(String(localized: "Export this backup"))

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .help("Delete")
                    .accessibilityLabel(String(localized: "Delete this backup"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(DevPulseVisualStyle.separator, lineWidth: 0.5)
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
    }

    private var statusIcon: String {
        if !backup.integrityVerified { return "externaldrive" }
        return backup.integrityError == nil ? "externaldrive.badge.checkmark" : "externaldrive.badge.exclamationmark"
    }

    private var statusColor: Color {
        if !backup.integrityVerified { return .secondary }
        return backup.integrityError == nil ? .green : .red
    }

    private var backupStatusAccessibilityLabel: String {
        if !backup.integrityVerified { return String(localized: "Not verified") }
        return backup.integrityError == nil
            ? String(localized: "Verified")
            : String(localized: "Verification failed")
    }

    private var backupRowAccessibilityLabel: String {
        var parts: [String] = [backupStatusAccessibilityLabel, formattedDate]
        parts.append(String(localized: "\(backup.entryCount) entries"))
        parts.append(formattedSize)
        if backup.isIncremental {
            parts.append(String(localized: "Incremental"))
        }
        if !backup.isCompatible {
            parts.append(String(localized: "Incompatible"))
        }
        return parts.joined(separator: String(localized: ", "))
    }

    private var formattedDate: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: backup.createdAt)
    }

    private var formattedSize: String {
        let bytes = backup.totalSizeBytes
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1_048_576 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}

// MARK: - Create backup sheet

struct CreateBackupView: View {
    @ObservedObject var viewModel: BackupViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var notes: String = ""
    @State private var isCreating = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "externaldrive.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(.tint)

            Text("New backup")
                .font(.title2.weight(.semibold))

            Text(
                "The backup includes all repository data, workspace configuration,\npending items and preferences. It is stored locally."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            TextField("Add a note (optional)", text: $notes)
                .textFieldStyle(.plain)
                .padding(10)
                .background(DevPulseVisualStyle.strongerSurface)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.escape)

                Button {
                    createBackup()
                } label: {
                    if isCreating {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(String(localized: "Creating backup"))
                    } else {
                        Text("Start backup")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isCreating)
            }
        }
        .padding(24)
        .frame(width: 380)
    }

    private func createBackup() {
        isCreating = true
        viewModel.createBackup(notes: notes.isEmpty ? nil : notes) {
            isCreating = false
            dismiss()
        }
    }
}

// MARK: - Restore preview

struct RestorePreviewView: View {
    let backup: BackupSummary
    @ObservedObject var viewModel: BackupViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var precheckResult: RestorePrecheckResult?
    @State private var isPrechecking = true
    @State private var confirmRestore = false

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Image(systemName: "arrow.uturn.backward.circle")
                    .font(.title3)
                    .accessibilityHidden(true)
                Text("Restore from backup")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding()

            Divider()

            if isPrechecking {
                Spacer()
                ProgressView("Checking backup compatibility…")
                    .controlSize(.large)
                Spacer()
            } else if let result = precheckResult {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Compatibility
                        compatibilitySection(result)

                        // Diff summary
                        diffSummarySection(result)

                        // Conflict list
                        if !result.entriesInConflict.isEmpty {
                            conflictSection(result)
                        }

                        // Action buttons
                        HStack(spacing: 12) {
                            Spacer()
                            Button("Cancel") { dismiss() }
                                .buttonStyle(.bordered)

                            Button(role: .destructive) {
                                confirmRestore = true
                            } label: {
                                Text("Start restore")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!result.isCompatible)
                            .tint(result.isCompatible ? .accentColor : .gray)
                        }
                    }
                    .padding()
                }
            }

            Divider()
            Text("Current data is backed up automatically before restoring, so a failure can be rolled back.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(8)
        }
        .frame(width: 500, height: 450)
        .onAppear {
            viewModel.precheckRestore(backup: backup) { result in
                precheckResult = result
                isPrechecking = false
            }
        }
        .confirmationDialog(
            "Restore now?",
            isPresented: $confirmRestore,
            titleVisibility: .visible
        ) {
            Button("Confirm restore") {
                viewModel.executeRestore(backup: backup)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let result = precheckResult {
                Text(
                    "Restore \(result.entriesToCreate.count + result.entriesToOverwrite.count + result.entriesToMerge.count) entries and skip \(result.entriesToSkip.count). Current data will be overwritten."
                )
            }
        }
    }

    private func compatibilitySection(_ result: RestorePrecheckResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Compatibility check", systemImage: "checkmark.shield")
                .font(.callout.weight(.semibold))

            HStack {
                Image(systemName: result.isCompatible ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(result.isCompatible ? .green : .red)
                    .accessibilityHidden(true)
                Text(
                    result.isCompatible
                        ? String(localized: "Backup is compatible with the current app version")
                        : (result.incompatibleReason ?? String(localized: "Incompatible"))
                )
                .font(.caption)
            }

            if let source = result.sourceDeviceName, let target = result.targetDeviceName {
                Text("Source device: \(source) → current device: \(target)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if result.requiresMigration, let desc = result.migrationDescription {
                Label(desc, systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func diffSummarySection(_ result: RestorePrecheckResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Change preview", systemImage: "doc.text.magnifyingglass")
                .font(.callout.weight(.semibold))

            HStack(spacing: 16) {
                DiffBadge(count: result.entriesToCreate.count, label: String(localized: "Added"), color: .green)
                DiffBadge(
                    count: result.entriesToOverwrite.count, label: String(localized: "Overwritten"), color: .orange)
                DiffBadge(count: result.entriesToMerge.count, label: String(localized: "Merged"), color: .blue)
                DiffBadge(count: result.entriesToSkip.count, label: String(localized: "Skipped"), color: .secondary)
            }
        }
        .padding(12)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func conflictSection(_ result: RestorePrecheckResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Conflicts to review", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)

            ForEach(Array(result.entriesInConflict.values).flatMap { $0 }) { conflict in
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(conflict.displayDescription)
                        .font(.caption)
                    Spacer()
                    Text(conflict.resolution?.displayName ?? String(localized: "Pending decision"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .background(Color.orange.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(DevPulseVisualStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct DiffBadge: View {
    let count: Int
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text("\(count)")
                .font(.title3.weight(.semibold))
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(count) \(label)"))
        .frame(minWidth: 48)
        .padding(8)
        .background(color.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Alert item

struct BackupAlertItem: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// MARK: - ViewModel

@MainActor
final class BackupViewModel: ObservableObject {
    @Published var backups: [BackupSummary] = []
    @Published var isLoading = true
    @Published var alertItem: BackupAlertItem?

    private let backupManager = BackupManager()
    private let restoreManager: RestoreManager
    private let config: BackupIntegrationConfiguration = .default

    init() {
        self.restoreManager = RestoreManager(backupManager: backupManager)
    }

    func refresh() {
        isLoading = true
        let manager = backupManager
        let config = config
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else { return }
            let backups = manager.listBackups(config: config).backups
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backups = backups
                self.isLoading = false
            }
        }
    }

    func createBackup(notes: String?, completion: @escaping @MainActor @Sendable () -> Void) {
        let manager = backupManager
        let config = config
        let stores = gatherCurrentStores()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else {
                Task { @MainActor in completion() }
                return
            }
            do {
                let summary = try manager.createBackup(
                    config: config,
                    stores: stores,
                    notes: notes,
                    isIncremental: false
                )
                Task { @MainActor [weak self] in
                    if let self {
                        self.backups.insert(summary, at: 0)
                    }
                    completion()
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.alertItem = BackupAlertItem(title: String(localized: "Backup failed"), message: message)
                    completion()
                }
            }
        }
    }

    func verifyBackup(_ backup: BackupSummary) {
        let manager = backupManager
        let config = config
        let backupID = backup.id
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else { return }
            let result = manager.verifyIntegrity(backupID: backupID, config: config)
            let title =
                result.overallIntegrity
                ? String(localized: "Integrity check passed")
                : String(localized: "Integrity check failed")
            let message =
                result.overallIntegrity
                ? String(localized: "All files in backup \(backupID) are intact and their checksums match.")
                : result.errors.joined(separator: "\n")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.alertItem = BackupAlertItem(title: title, message: message)
            }
        }
    }

    func deleteBackup(_ backup: BackupSummary) {
        let manager = backupManager
        let config = config
        let backupID = backup.id
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else { return }
            try? manager.deleteBackup(backupID: backupID, config: config)
            Task { @MainActor [weak self] in
                self?.backups.removeAll { $0.id == backupID }
            }
        }
    }

    func exportBackup(_ backup: BackupSummary) {
        let bm = backupManager
        let backupID = backup.id
        let cfg = config
        DispatchQueue.main.async {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(backupID).zip"
            panel.allowedContentTypes = [.archive]
            panel.canCreateDirectories = true

            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try bm.exportBackup(backupID: backupID, to: url, config: cfg)
                        DispatchQueue.main.async {
                            print("Exported \(url.lastPathComponent)")
                        }
                    } catch {
                        DispatchQueue.main.async {
                            print("Export failed: \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
    }

    func importBackup(from url: URL) {
        let manager = backupManager
        let config = config
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else { return }
            do {
                let backupID = try manager.importBackup(from: url, config: config).id
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refresh()
                    self.alertItem = BackupAlertItem(
                        title: String(localized: "Import succeeded"),
                        message: String(localized: "Backup “\(backupID)” has been imported.")
                    )
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.alertItem = BackupAlertItem(title: String(localized: "Import failed"), message: message)
                }
            }
        }
    }

    func precheckRestore(
        backup: BackupSummary,
        completion: @escaping @MainActor @Sendable (RestorePrecheckResult) -> Void
    ) {
        let manager = restoreManager
        let config = config
        let backupID = backup.id
        let currentStores = gatherCurrentStores()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else { return }
            let result = manager.precheck(
                backupID: backupID,
                config: config,
                currentStores: currentStores
            )
            Task { @MainActor in
                completion(result)
            }
        }
    }

    func executeRestore(backup: BackupSummary) {
        let manager = restoreManager
        let config = config
        let backupID = backup.id
        let currentStores = gatherCurrentStores()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard self != nil else { return }
            let storeWriters: [BackupStoreType: (Data) throws -> Void] = [:]
            do {
                let result = try manager.executeRestore(
                    backupID: backupID, config: config,
                    currentStores: currentStores, storeWriters: storeWriters,
                    resolveConflicts: [:]
                )
                let restoredCount = result.restoredEntries.count
                let totalCount = result.totalEntries
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.alertItem = BackupAlertItem(
                        title: String(localized: "Restore complete"),
                        message: String(localized: "Restored \(restoredCount)/\(totalCount) entries.")
                    )
                    self.refresh()
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.alertItem = BackupAlertItem(title: String(localized: "Restore failed"), message: message)
                }
            }
        }
    }

    private func gatherCurrentStores() -> [BackupStoreType: (data: Data, schemaVersion: Int)] {
        [:]  // Will be wired with actual store data
    }
}
