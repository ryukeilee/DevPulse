import Foundation
import Testing
@testable import DevPulse

struct SharedSnapshotStoreTests {
    @Test func beforePrimaryReplacementFailurePreservesPrimaryAndCleansCurrentTemporaryFile() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let baselineStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let original = fixture(label: "A", timestamp: "2026-07-18T09:00:00Z")
        try requireSuccess(baselineStore.commit(original))
        let primaryBytes = try Data(contentsOf: baselineStore.primaryURL)

        let failingStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:01:00Z") },
            failureInjector: { phase in
                if phase == .beforePrimaryReplacement {
                    throw InjectedFailure.beforePrimaryReplacement
                }
            }
        )

        switch failingStore.commit(fixture(label: "B", timestamp: "2026-07-18T10:01:00Z")) {
        case .success:
            Issue.record("Injected replacement failure unexpectedly committed a snapshot.")
        case .failure:
            break
        }

        #expect(try Data(contentsOf: baselineStore.primaryURL) == primaryBytes)
        let loaded = try requireSuccess(baselineStore.load())
        #expect(loaded.snapshot.repositories.map(\.id) == ["A"])
        #expect(temporaryFiles(in: directory, prefix: baselineStore.temporaryFilePrefix).isEmpty)
    }

    @Test func interruptedFirstCommitLeavesVerifiedBackupForRecovery() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            failureInjector: { phase in
                if phase == .beforePrimaryReplacement {
                    throw InjectedFailure.beforePrimaryReplacement
                }
            }
        )

        switch snapshotStore.commit(
            fixture(label: "recoverable", timestamp: "2026-07-18T09:00:00Z")
        ) {
        case .success:
            Issue.record("Interrupted first commit unexpectedly reached its commit point.")
        case .failure:
            break
        }

        #expect(FileManager.default.fileExists(atPath: snapshotStore.primaryURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: snapshotStore.backupURL.path))
        let recovered = try requireSuccess(snapshotStore.load())
        #expect(recovered.source == .backup)
        #expect(recovered.snapshot.repositories.first?.id == "recoverable")
        #expect(recovered.snapshot.persistenceState == .recovered)
        #expect(recovered.snapshot.repositories.first?.resolvedDataSource != .current)
        #expect(temporaryFiles(in: directory, prefix: snapshotStore.temporaryFilePrefix).isEmpty)
    }

    @Test func postCommitFailureCannotTurnPublishedSnapshotIntoReportedFailure() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            failureInjector: { phase in
                if phase == .afterPrimaryReplacement {
                    throw InjectedFailure.afterPrimaryReplacement
                }
            }
        )

        let committed = try requireSuccess(
            snapshotStore.commit(
                fixture(label: "published", timestamp: "2026-07-18T09:00:00Z")
            )
        )
        #expect(committed.repositories.first?.id == "published")

        let primary = try requireSuccess(snapshotStore.load())
        #expect(primary.source == .primary)
        #expect(primary.snapshot == committed)

        try Data("damaged primary".utf8).write(to: snapshotStore.primaryURL)
        let recovered = try requireSuccess(snapshotStore.load())
        #expect(recovered.source == .backup)
        #expect(recovered.snapshot.repositories.first?.id == "published")
    }

    @Test func concurrentSingleWriterAndReadersOnlyObserveCompleteSnapshots() async throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let initialStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(initialStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z")))

        let collector = ConcurrentReadCollector()
        let writerPayloadA = fixture(label: "A", timestamp: "2026-07-18T10:00:00Z")
        let writerPayloadB = fixture(label: "B", timestamp: "2026-07-18T10:01:00Z")

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let writer = Self.store(in: directory, now: Self.date("2026-07-18T10:02:00Z"))
                for index in 0..<80 {
                    let payload = index.isMultiple(of: 2) ? writerPayloadA : writerPayloadB
                    if case .failure(let error) = writer.commit(payload) {
                        await collector.record("writer: \(error.localizedDescription)")
                    }
                }
            }

            for readerIndex in 0..<4 {
                group.addTask {
                    let reader = Self.store(in: directory, now: Self.date("2026-07-18T10:02:00Z"))
                    for _ in 0..<160 {
                        switch reader.load() {
                        case .success(let read):
                            let repositories = read.snapshot.repositories
                            guard repositories.count == 1,
                                repositories[0].id == "A" || repositories[0].id == "B",
                                repositories[0].changedFilesPreview == ["\(repositories[0].id).swift"],
                                read.snapshot.scanSummary.totalRepositories == 1
                            else {
                                await collector.record("reader \(readerIndex): partial or unexpected snapshot")
                                continue
                            }
                        case .failure(let error):
                            await collector.record("reader \(readerIndex): \(error.localizedDescription)")
                        }
                    }
                }
            }
        }

        let errors = await collector.errors()
        #expect(errors.isEmpty)
    }

    @Test func schemaV1WithoutNewFieldsMigratesToCurrentSchemaAndMarksSnapshot() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshot = fixture(label: "legacy", timestamp: "2026-07-18T09:00:00Z")
        let legacyBytes = try legacyV1JSON(from: snapshot)
        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try legacyBytes.write(to: snapshotStore.primaryURL)

        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.persistenceState == .migrated)
        #expect(read.snapshot.repositories.first?.resolvedDataSource != .current)
    }

    @Test func currentSchemaSnapshotWithoutWorkspaceKindRemainsReadable() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshot = fixture(label: "pre-worktree-kind", timestamp: "2026-07-18T09:00:00Z")
        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let committed = try requireSuccess(snapshotStore.commit(snapshot))
        var object = try jsonObject(from: committed)
        var repositories = try #require(object["repositories"] as? [[String: Any]])
        repositories[0].removeValue(forKey: "workspaceKind")
        object["repositories"] = repositories
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try bytes.write(to: snapshotStore.primaryURL)

        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .primary)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.repositories.first?.workspaceKind == nil)
    }

    @Test func structurallyInvalidSchemaV1TriggersAutoRebuild() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshot = fixture(label: "legacy", timestamp: "2026-07-18T09:00:00Z")
        var legacy = try #require(
            JSONSerialization.jsonObject(with: legacyV1JSON(from: snapshot))
                as? [String: Any]
        )
        var repositories = try #require(legacy["repositories"] as? [[String: Any]])
        repositories[0]["lastScannedAt"] = "not-a-timestamp"
        legacy["repositories"] = repositories
        let invalidBytes = try JSONSerialization.data(
            withJSONObject: legacy,
            options: [.sortedKeys]
        )

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try invalidBytes.write(to: snapshotStore.primaryURL)

        // Auto-rebuild: corrupted data creates a minimal recovery snapshot
        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.storageRevision > 0)

        // Primary file is now the rebuilt valid snapshot, not the original
        let primaryBytes = try Data(contentsOf: snapshotStore.primaryURL)
        #expect(primaryBytes != invalidBytes)
        // Backup was created during auto-rebuild commit
        #expect(FileManager.default.fileExists(atPath: snapshotStore.backupURL.path))
    }

    @Test func schemaV1WithNegativeRepositoryCountsTriggersAutoRebuild() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshot = fixture(label: "legacy", timestamp: "2026-07-18T09:00:00Z")
        var legacy = try #require(
            JSONSerialization.jsonObject(with: legacyV1JSON(from: snapshot))
                as? [String: Any]
        )
        var repositories = try #require(legacy["repositories"] as? [[String: Any]])
        repositories[0]["stagedFileCount"] = -1
        legacy["repositories"] = repositories
        let invalidBytes = try JSONSerialization.data(
            withJSONObject: legacy,
            options: [.sortedKeys]
        )

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try invalidBytes.write(to: snapshotStore.primaryURL)

        // Auto-rebuild: corrupted legacy data creates a minimal recovery snapshot
        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.storageRevision > 0)

        let primaryBytes = try Data(contentsOf: snapshotStore.primaryURL)
        #expect(primaryBytes != invalidBytes)
        #expect(FileManager.default.fileExists(atPath: snapshotStore.backupURL.path))
    }

    @Test func schemaV1CrossRepositoryCountOverflowTriggersAutoRebuild() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let invalidBytes = try crossRepositoryOverflowJSON(
            schemaVersion: RepositorySnapshotSchema.oldestMigratableVersion
        )
        try invalidBytes.write(to: snapshotStore.primaryURL)

        // Auto-rebuild: overflow data creates a minimal recovery snapshot
        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.storageRevision > 0)

        let primaryBytes = try Data(contentsOf: snapshotStore.primaryURL)
        #expect(primaryBytes != invalidBytes)
    }

    @Test func corruptedCurrentSchemaTriggersAutoRebuild() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let invalidBytes = try crossRepositoryOverflowJSON(
            schemaVersion: RepositorySnapshotSchema.version
        )
        try invalidBytes.write(to: snapshotStore.primaryURL)

        // Auto-rebuild: corrupted current-schema data creates a minimal recovery snapshot
        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.storageRevision > 0)

        let primaryBytes = try Data(contentsOf: snapshotStore.primaryURL)
        #expect(primaryBytes != invalidBytes)
    }

    @Test func schemaV2MissingPersistenceStateCannotBeTreatedAsCommitted() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(
            snapshotStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z"))
        )
        var incomplete = try #require(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: snapshotStore.primaryURL)
            ) as? [String: Any]
        )
        incomplete.removeValue(forKey: "persistenceState")
        try JSONSerialization.data(withJSONObject: incomplete, options: [.sortedKeys])
            .write(to: snapshotStore.primaryURL)

        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .backup)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.repositories.first?.resolvedDataSource != .current)
    }

    @Test func corruptedPrimaryRecoversFromValidBackupAndMarksRepositoryNonCurrent() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(snapshotStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z")))
        try requireSuccess(snapshotStore.commit(fixture(label: "B", timestamp: "2026-07-18T09:01:00Z")))
        try Data("not json".utf8).write(to: snapshotStore.primaryURL)

        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .backup)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.repositories.first?.id == "B")
        #expect(read.snapshot.repositories.first?.resolvedDataSource != .current)
    }

    @Test func corruptedPrimaryAndBackupTriggersAutoRebuild() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(snapshotStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z")))
        try requireSuccess(snapshotStore.commit(fixture(label: "B", timestamp: "2026-07-18T09:01:00Z")))

        let damagedPrimary = Data("damaged primary".utf8)
        let damagedBackup = Data("damaged backup".utf8)
        try damagedPrimary.write(to: snapshotStore.primaryURL)
        try damagedBackup.write(to: snapshotStore.backupURL)

        // Auto-rebuild: both files corrupted creates a minimal recovery snapshot
        let read = try requireSuccess(snapshotStore.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.storageRevision > 0)

        // Primary and backup now contain the rebuilt valid snapshot
        let primaryBytes = try Data(contentsOf: snapshotStore.primaryURL)
        #expect(primaryBytes != damagedPrimary)
        // Backup exists after auto-rebuild commit
        let backupExists = FileManager.default.fileExists(atPath: snapshotStore.backupURL.path)
        #expect(backupExists)
        #expect(temporaryFiles(in: directory, prefix: snapshotStore.temporaryFilePrefix).isEmpty)
    }

    @Test func freshCommitAfterBothArtifactsAreDamagedReestablishesTwoRecoverableCopies() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try Data("damaged primary".utf8).write(to: snapshotStore.primaryURL)
        try Data("damaged backup".utf8).write(to: snapshotStore.backupURL)

        let committed = try requireSuccess(
            snapshotStore.commit(
                fixture(label: "fresh", timestamp: "2026-07-18T09:00:00Z")
            )
        )
        #expect(committed.storageRevision == 1)
        #expect(FileManager.default.fileExists(atPath: snapshotStore.primaryURL.path))
        #expect(FileManager.default.fileExists(atPath: snapshotStore.backupURL.path))

        let primary = try requireSuccess(snapshotStore.load())
        #expect(primary.source == .primary)
        #expect(primary.snapshot.repositories.first?.id == "fresh")

        try Data("damaged again".utf8).write(to: snapshotStore.primaryURL)
        let recovered = try requireSuccess(snapshotStore.load())
        #expect(recovered.source == .backup)
        #expect(recovered.snapshot.repositories.first?.id == "fresh")
        #expect(recovered.snapshot.persistenceState == .recovered)
    }

    @Test func emptyStoreReturnsSnapshotMissing() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let store = self.store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let result = store.load()

        switch result {
        case .success:
            Issue.record("Empty store should fail with snapshotMissing, not succeed.")
        case .failure(let error):
            guard case .snapshotMissing = error else {
                Issue.record("Empty store should fail with snapshotMissing, got \(error)")
                return
            }
        }
    }

    @Test func nonIdenticalRecoveryCopyRetainsPreCommitSafeguard() throws {
        let directory = try temporaryDirectory()
        let alternateDirectory = try temporaryDirectory()
        defer {
            removeTemporaryDirectory(directory)
            removeTemporaryDirectory(alternateDirectory)
        }

        let recorder = SnapshotOperationRecorder()
        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            operationObserver: { recorder.record($0) }
        )
        let alternateStore = store(in: alternateDirectory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(
            snapshotStore.commit(fixture(label: "initial", timestamp: "2026-07-18T09:00:00Z"))
        )
        try requireSuccess(
            alternateStore.commit(fixture(label: "alternate", timestamp: "2026-07-18T09:00:00Z"))
        )
        try Data(contentsOf: alternateStore.primaryURL).write(to: snapshotStore.backupURL)

        recorder.reset()
        try requireSuccess(
            snapshotStore.commit(fixture(label: "next", timestamp: "2026-07-18T10:00:00Z"))
        )

        let operations = recorder.operations()
        let writeCount = operations.filter { $0 == .fileWrite }.count
        let fullSyncCount = operations.filter {
            $0 == .fullFileSync || $0 == .fullDirectorySync
        }.count
        let jsonDecodeCount = operations.filter { $0 == .jsonDecode }.count
        let jsonEncodeCount = operations.filter { $0 == .jsonEncode }.count
        print(
            "SharedSnapshotStore non-identical recovery operations: writes=\(writeCount), F_FULLFSYNC=\(fullSyncCount), json_decodes=\(jsonDecodeCount), json_encodes=\(jsonEncodeCount)"
        )
        #expect(writeCount == 3)
        #expect(fullSyncCount == 5)
        // Each divergent copy and the staged candidate are parsed once.
        #expect(jsonDecodeCount == 3)
        #expect(jsonEncodeCount == 1)
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))
    }

    @Test func identicalRecoveryCopyAvoidsRedundantPreCommitWriteAndSync() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let recorder = SnapshotOperationRecorder()
        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            operationObserver: { recorder.record($0) }
        )
        try requireSuccess(
            snapshotStore.commit(fixture(label: "initial", timestamp: "2026-07-18T09:00:00Z"))
        )
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))

        recorder.reset()
        try requireSuccess(
            snapshotStore.commit(fixture(label: "next", timestamp: "2026-07-18T10:00:00Z"))
        )

        let operations = recorder.operations()
        let writeCount = operations.filter { $0 == .fileWrite }.count
        let fullSyncCount = operations.filter {
            $0 == .fullFileSync || $0 == .fullDirectorySync
        }.count
        let jsonDecodeCount = operations.filter { $0 == .jsonDecode }.count
        let jsonEncodeCount = operations.filter { $0 == .jsonEncode }.count
        print(
            "SharedSnapshotStore steady-state operations: writes=\(writeCount), F_FULLFSYNC=\(fullSyncCount), json_decodes=\(jsonDecodeCount), json_encodes=\(jsonEncodeCount)"
        )
        #expect(writeCount == 2)
        #expect(fullSyncCount == 3)
        // Parse the shared baseline and staged candidate once each.
        #expect(jsonDecodeCount == 2)
        #expect(jsonEncodeCount == 1)
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))
    }

    @Test func steadyStateCommitEndsWithoutASecondDirectoryBarrier() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let recorder = SnapshotOperationRecorder()
        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            operationObserver: { recorder.record($0) }
        )
        try requireSuccess(
            snapshotStore.commit(fixture(label: "initial", timestamp: "2026-07-18T09:00:00Z"))
        )

        recorder.reset()
        try requireSuccess(
            snapshotStore.commit(fixture(label: "next", timestamp: "2026-07-18T10:00:00Z"))
        )

        // The commit-point rename is followed by one directory barrier. The
        // recovery-copy advance that runs afterwards renames its verified
        // payload into place but opens no barrier of its own, so it can only
        // ever lag the primary; on a crash the previous verified recovery copy
        // survives instead of a name whose content was never synchronized.
        let operations = recorder.operations()
        let lastBarrier = operations.lastIndex { $0 == .fullDirectorySync }
        let lastWrite = operations.lastIndex { $0 == .fileWrite }
        let lastFileSync = operations.lastIndex { $0 == .fullFileSync }
        #expect(operations.filter { $0 == .fullDirectorySync }.count == 1)
        let barrier = try #require(lastBarrier)
        let write = try #require(lastWrite)
        let fileSync = try #require(lastFileSync)
        #expect(barrier < write, "the recovery-copy write must follow the last directory barrier")
        #expect(barrier < fileSync, "the recovery-copy sync must follow the last directory barrier")
        #expect(write < fileSync, "a recovery copy is synchronized before it is renamed")
        #expect(operations.last == .fullFileSync)
        #expect(
            !operations.contains(.fileSyncFallback),
            "this host must take the strong file barrier for the ordering claim to apply"
        )
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))
    }

    @Test func weakPayloadSyncKeepsTheRecoveryBarrier() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let gate = InjectionGate()
        let recorder = SnapshotOperationRecorder()
        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            failureInjector: { phase in
                if phase == .fullSyncUnavailable, gate.isEnabled {
                    throw InjectedFailure.fullSyncUnavailable
                }
            },
            operationObserver: { recorder.record($0) }
        )
        try requireSuccess(
            snapshotStore.commit(fixture(label: "initial", timestamp: "2026-07-18T09:00:00Z"))
        )

        // On a filesystem where F_FULLFSYNC is unavailable, `synchronizeFile`
        // degrades to `fsync`, which is not a device flush. The recovery payload
        // is then only durable once something after its rename flushes the
        // device; the commit-point barrier ran before that payload existed, so
        // the recovery advance must re-open its own barrier instead of riding on
        // the next commit's. Dropping it here would let a power loss leave a
        // recovery name pointing at unwritten payload data.
        gate.isEnabled = true
        recorder.reset()
        let committed = try requireSuccess(
            snapshotStore.commit(fixture(label: "weak-sync", timestamp: "2026-07-18T10:00:00Z"))
        )

        var operations = recorder.operations()
        #expect(
            operations.contains(.fileSyncFallback),
            "the injected weak path must actually be taken"
        )
        #expect(
            operations.filter { $0 == .fullDirectorySync }.count == 2,
            "a weak payload sync must add the recovery barrier back"
        )
        #expect(
            operations.last == .fullDirectorySync,
            "the recovery barrier must be issued after the weak recovery rename"
        )
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))
        let primary = try requireSuccess(snapshotStore.load())
        #expect(primary.source == .primary)
        #expect(primary.snapshot == committed)

        // The strong path is restored as soon as the barrier is available
        // again, so the merge's saving is not traded away permanently.
        gate.isEnabled = false
        recorder.reset()
        try requireSuccess(
            snapshotStore.commit(fixture(label: "strong-again", timestamp: "2026-07-18T10:30:00Z"))
        )
        operations = recorder.operations()
        #expect(!operations.contains(.fileSyncFallback))
        #expect(operations.filter { $0 == .fullDirectorySync }.count == 1)
        #expect(operations.last == .fullFileSync)
    }

    @Test func failedCommitPointBarrierKeepsASecondDurabilityChance() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let gate = InjectionGate()
        let recorder = SnapshotOperationRecorder()
        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            failureInjector: { phase in
                if phase == .beforePrimaryBarrier, gate.isEnabled {
                    throw InjectedFailure.beforePrimaryBarrier
                }
            },
            operationObserver: { recorder.record($0) }
        )
        try requireSuccess(
            snapshotStore.commit(fixture(label: "initial", timestamp: "2026-07-18T09:00:00Z"))
        )

        // A failed commit-point barrier must not turn the commit into a
        // reported failure, and the recovery-copy advance has to re-open the
        // barrier so the commit point still gets a second chance to become
        // durable. The circuit is conditional, which both halves below pin: the
        // failure path ends on a directory barrier, the success path ends on the
        // recovery payload's own synchronization with no barrier after it.
        // `steadyStateCommitEndsWithoutASecondDirectoryBarrier()` pins the same
        // success-path ordering on a store without an injector.
        gate.isEnabled = true
        recorder.reset()
        let committed = try requireSuccess(
            snapshotStore.commit(fixture(label: "published", timestamp: "2026-07-18T10:00:00Z"))
        )

        #expect(committed.repositories.first?.id == "published")
        var operations = recorder.operations()
        #expect(operations.filter { $0 == .fullDirectorySync }.count == 1)
        #expect(operations.filter { $0 == .fullFileSync || $0 == .fullDirectorySync }.count == 3)
        #expect(
            operations.last == .fullDirectorySync,
            "a failed commit-point barrier must be re-established by the recovery barrier"
        )
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))
        let primary = try requireSuccess(snapshotStore.load())
        #expect(primary.source == .primary)
        #expect(primary.snapshot == committed)

        gate.isEnabled = false
        recorder.reset()
        try requireSuccess(
            snapshotStore.commit(fixture(label: "settled", timestamp: "2026-07-18T10:30:00Z"))
        )
        operations = recorder.operations()
        #expect(operations.filter { $0 == .fullDirectorySync }.count == 1)
        #expect(
            operations.last == .fullFileSync,
            "a successful commit-point barrier leaves the recovery rename unbarriered"
        )
    }

    @Test func byteIdenticalPrimaryAndBackupShareOneDecodeOnLoad() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let recorder = SnapshotOperationRecorder()
        let snapshotStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:00:00Z") },
            operationObserver: { recorder.record($0) }
        )
        try requireSuccess(
            snapshotStore.commit(fixture(label: "load-shared", timestamp: "2026-07-18T09:00:00Z"))
        )
        #expect(
            try Data(contentsOf: snapshotStore.primaryURL)
                == Data(contentsOf: snapshotStore.backupURL))

        recorder.reset()
        let loaded = try requireSuccess(snapshotStore.load())

        let operations = recorder.operations()
        let jsonDecodeCount = operations.filter { $0 == .jsonDecode }.count
        let jsonEncodeCount = operations.filter { $0 == .jsonEncode }.count
        let writeCount = operations.filter { $0 == .fileWrite }.count
        print(
            "SharedSnapshotStore identical-copy load operations: json_decodes=\(jsonDecodeCount), json_encodes=\(jsonEncodeCount), writes=\(writeCount)"
        )
        #expect(loaded.source == .primary)
        #expect(loaded.snapshot.repositories.first?.id == "load-shared")
        #expect(jsonDecodeCount == 1)
        #expect(jsonEncodeCount == 0)
        #expect(writeCount == 0)
    }

    @Test func freshlyCommittedSnapshotLoadsWithPrimarySource() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let store = self.store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let payload = fixture(label: "widget-ready", timestamp: "2026-07-18T09:00:00Z")
        try requireSuccess(store.commit(payload))

        let loaded = try requireSuccess(store.load())
        #expect(loaded.source == .primary)
        #expect(loaded.snapshot.repositories.first?.id == "widget-ready")
        #expect(loaded.snapshot.repositories.first?.resolvedDataSource == .current)
        #expect(loaded.snapshot.persistenceState == .committed)
    }

    @Test func prettyPrintedBaselineAndCompactCommitShareTheSameStorageContract() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let previous = try requireSuccess(
            snapshotStore.commit(
                fixture(label: "previous", timestamp: "2026-07-18T09:00:00Z")
            ))
        let previousEncoder = JSONEncoder()
        previousEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let previousBytes = try previousEncoder.encode(previous)
        try previousBytes.write(to: snapshotStore.primaryURL)
        try previousBytes.write(to: snapshotStore.backupURL)
        #expect(try requireSuccess(snapshotStore.load()).snapshot == previous)

        let committed = try requireSuccess(
            snapshotStore.commit(
                previous,
                observedStorageRevision: previous.storageRevision
            ))
        let compactBytes = try Data(contentsOf: snapshotStore.primaryURL)
        #expect(committed.storageRevision == previous.storageRevision + 1)
        #expect(committed.schemaVersion == previous.schemaVersion)
        #expect(committed.storageFormatVersion == previous.storageFormatVersion)
        #expect(compactBytes.count < previousBytes.count)
        #expect(try JSONDecoder().decode(AppGroupData.self, from: compactBytes) == committed)
        #expect(try Data(contentsOf: snapshotStore.backupURL) == compactBytes)
    }

    @Test func corruptedJsonPrimaryFallsBackToValidBackup() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let store = self.store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(store.commit(fixture(label: "backup-safe", timestamp: "2026-07-18T09:00:00Z")))

        try "invalid json garbage".data(using: .utf8)!.write(to: store.primaryURL)

        let loaded = try requireSuccess(store.load())
        #expect(loaded.source == .backup)
        #expect(loaded.snapshot.repositories.first?.id == "backup-safe")
        #expect(loaded.snapshot.persistenceState == .recovered)
        #expect(loaded.snapshot.repositories.first?.resolvedDataSource != .current)
    }

    @Test func recoveredSnapshotCanCommitFreshDataWithoutMovingWatermarksOrRevisionBackward() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let initialStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(initialStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z")))
        try requireSuccess(initialStore.commit(fixture(label: "stale", timestamp: "2026-07-18T09:01:00Z")))
        try Data("bad primary".utf8).write(to: initialStore.primaryURL)

        let recoveryStore = store(in: directory, now: date("2026-07-18T10:02:00Z"))
        let recovered = try requireSuccess(recoveryStore.load()).snapshot
        #expect(recovered.persistenceState == .recovered)

        let freshStore = store(in: directory, now: date("2026-07-18T10:03:00Z"))
        let committed = try requireSuccess(
            freshStore.commit(fixture(label: "B", timestamp: "2026-07-18T10:03:00Z"))
        )
        let reread = try requireSuccess(freshStore.load())

        #expect(reread.source == .primary)
        #expect(reread.snapshot.persistenceState == .committed)
        #expect(reread.snapshot.repositories.first?.id == "B")
        #expect(reread.snapshot.repositories.first?.resolvedDataSource == .current)
        #expect(committed.generatedAt >= recovered.generatedAt)
        #expect((committed.lastSuccessfulRefreshAt ?? "") >= (recovered.lastSuccessfulRefreshAt ?? ""))
        #expect((committed.writtenAt ?? "") >= (recovered.writtenAt ?? ""))
        #expect(committed.storageRevision >= recovered.storageRevision)
    }

    @Test func clockRollbackCannotMovePersistedWatermarksBackward() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let firstStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let first = try requireSuccess(
            firstStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z"))
        )

        let rolledBackClockStore = store(
            in: directory,
            now: date("2026-07-18T08:00:00Z")
        )
        let second = try requireSuccess(
            rolledBackClockStore.commit(
                fixture(label: "B", timestamp: "2026-07-18T08:00:00Z")
            )
        )

        #expect(second.repositories.first?.id == "B")
        #expect(DateFormatting.date(from: second.generatedAt)! >= DateFormatting.date(from: first.generatedAt)!)
        #expect(DateFormatting.date(from: second.writtenAt!)! >= DateFormatting.date(from: first.writtenAt!)!)
        #expect(
            DateFormatting.date(from: second.lastSuccessfulRefreshAt!)!
                >= DateFormatting.date(from: first.lastSuccessfulRefreshAt!)!
        )
        #expect(second.storageRevision == first.storageRevision + 1)
    }

    @Test func newerBackupSurvivesInterruptedCommitAndControlsNextRevision() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let initialStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let first = try requireSuccess(
            initialStore.commit(fixture(label: "A", timestamp: "2026-07-18T09:00:00Z"))
        )
        let firstBytes = try Data(contentsOf: initialStore.primaryURL)
        let second = try requireSuccess(
            initialStore.commit(fixture(label: "B", timestamp: "2026-07-18T09:01:00Z"))
        )
        let newerBackupBytes = try Data(contentsOf: initialStore.backupURL)
        #expect(second.storageRevision == first.storageRevision + 1)

        // Recreate the crash window where primary is still generation N while
        // a fully verified backup already carries generation N+1.
        try firstBytes.write(to: initialStore.primaryURL)
        let failingStore = SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { Self.date("2026-07-18T10:02:00Z") },
            failureInjector: { phase in
                if phase == .beforePrimaryReplacement {
                    throw InjectedFailure.beforePrimaryReplacement
                }
            }
        )
        switch failingStore.commit(
            fixture(label: "C", timestamp: "2026-07-18T10:02:00Z")
        ) {
        case .success:
            Issue.record("Interrupted commit unexpectedly published generation N+2.")
        case .failure:
            break
        }
        #expect(try Data(contentsOf: initialStore.backupURL) == newerBackupBytes)
        let preservedBackup = try JSONDecoder().decode(
            AppGroupData.self,
            from: Data(contentsOf: initialStore.backupURL)
        )
        #expect(preservedBackup.storageRevision == second.storageRevision)

        let succeedingStore = store(in: directory, now: date("2026-07-18T10:03:00Z"))
        let next = try requireSuccess(
            succeedingStore.commit(
                fixture(label: "D", timestamp: "2026-07-18T10:03:00Z")
            )
        )
        #expect(next.storageRevision == second.storageRevision + 1)
    }

    @Test(arguments: [true, false])
    func futureEnvelopePrimaryRefusesBackupFallback(futureSchema: Bool) throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(snapshotStore.commit(fixture(label: "backup", timestamp: "2026-07-18T09:00:00Z")))
        try requireSuccess(snapshotStore.commit(fixture(label: "current", timestamp: "2026-07-18T09:01:00Z")))

        var future = try jsonObject(from: fixture(label: "future", timestamp: "2026-07-18T10:00:00Z"))
        if futureSchema {
            future["schemaVersion"] = RepositorySnapshotSchema.version + 1
        } else {
            future["storageFormatVersion"] = RepositorySnapshotSchema.storageFormatVersion + 1
        }
        future["persistenceState"] = "archived"
        future["repositories"] = ["incompatible": true]
        let futureBytes = try JSONSerialization.data(withJSONObject: future, options: [.sortedKeys])
        try futureBytes.write(to: snapshotStore.primaryURL)
        let abandoned = directory.appendingPathComponent(
            "\(snapshotStore.temporaryFilePrefix)future-primary"
        )
        try Data("keep".utf8).write(to: abandoned)

        switch snapshotStore.load() {
        case .success:
            Issue.record("Future-schema primary incorrectly fell back to an older backup.")
        case .failure:
            break
        }
        switch snapshotStore.commit(
            fixture(label: "older-writer", timestamp: "2026-07-18T10:01:00Z")
        ) {
        case .success:
            Issue.record("Current writer incorrectly replaced a future-schema primary.")
        case .failure:
            break
        }
        switch snapshotStore.cleanupTemporaryFiles() {
        case .success:
            Issue.record("Cleanup ignored a future-schema primary.")
        case .failure:
            break
        }
        #expect(try Data(contentsOf: snapshotStore.primaryURL) == futureBytes)
        #expect(FileManager.default.fileExists(atPath: abandoned.path))
    }

    @Test func futureSchemaBackupMakesPairUnreadableAndCannotBeOverwritten() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try requireSuccess(
            snapshotStore.commit(fixture(label: "current", timestamp: "2026-07-18T09:00:00Z"))
        )
        let primaryBytes = try Data(contentsOf: snapshotStore.primaryURL)

        var future = try jsonObject(
            from: fixture(label: "future-backup", timestamp: "2026-07-18T10:00:00Z")
        )
        future["schemaVersion"] = RepositorySnapshotSchema.version + 1
        future["persistenceState"] = "archived"
        let futureBytes = try JSONSerialization.data(withJSONObject: future, options: [.sortedKeys])
        try futureBytes.write(to: snapshotStore.backupURL)
        let abandoned = directory.appendingPathComponent(
            "\(snapshotStore.temporaryFilePrefix)future-backup"
        )
        try Data("keep".utf8).write(to: abandoned)

        switch snapshotStore.load() {
        case .success:
            Issue.record("A pair containing a future-schema backup was incorrectly read.")
        case .failure:
            break
        }
        switch snapshotStore.commit(
            fixture(label: "older-writer", timestamp: "2026-07-18T10:01:00Z")
        ) {
        case .success:
            Issue.record("Current writer incorrectly replaced a future-schema backup.")
        case .failure:
            break
        }
        switch snapshotStore.cleanupTemporaryFiles() {
        case .success:
            Issue.record("Cleanup ignored a future-schema backup.")
        case .failure:
            break
        }
        #expect(try Data(contentsOf: snapshotStore.primaryURL) == primaryBytes)
        #expect(try Data(contentsOf: snapshotStore.backupURL) == futureBytes)
        #expect(FileManager.default.fileExists(atPath: abandoned.path))
    }

    @Test func cleanupTemporaryFilesRemovesOnlyAbandonedSnapshotStagingFiles() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let snapshotStore = store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let abandoned = directory.appendingPathComponent("\(snapshotStore.temporaryFilePrefix)abandoned.tmp")
        let unrelated = directory.appendingPathComponent("unrelated.txt")
        try Data("stale".utf8).write(to: abandoned)
        try Data("keep".utf8).write(to: unrelated)

        snapshotStore.cleanupTemporaryFiles()

        #expect(FileManager.default.fileExists(atPath: abandoned.path) == false)
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    private static func store(in directory: URL, now: Date) -> SharedSnapshotStore {
        SharedSnapshotStore(
            directoryURL: directory,
            fileName: "repositories.json",
            now: { now }
        )
    }

    private func store(in directory: URL, now: Date) -> SharedSnapshotStore {
        Self.store(in: directory, now: now)
    }

    private func fixture(label: String, timestamp: String) -> AppGroupData {
        let repository = RepositorySnapshot(
            id: label,
            name: "Repository \(label)",
            path: "/tmp/SharedSnapshotStoreTests/\(label)",
            branch: "main",
            status: .changed,
            modifiedFileCount: 1,
            addedFileCount: 0,
            deletedFileCount: 0,
            untrackedFileCount: 0,
            stagedFileCount: 1,
            unstagedFileCount: 0,
            conflictedFileCount: 0,
            aheadCount: 0,
            behindCount: 0,
            hasUpstream: true,
            changedFileCount: 1,
            changedFilesPreview: ["\(label).swift"],
            risk: .low,
            lastScannedAt: timestamp,
            dataSource: .current,
            lastSuccessfulScanAt: timestamp,
            lastChangedAt: timestamp,
            lastCommitID: "commit-\(label)",
            lastCommitSummary: "Commit \(label)",
            lastCommitMetadataAvailable: true,
            lastActivityAt: timestamp,
            unavailableSince: nil,
            errorMessage: nil,
            isPinned: false
        )
        return AppGroupData(
            schemaVersion: RepositorySnapshotSchema.version,
            generatedAt: timestamp,
            writtenAt: timestamp,
            lastSuccessfulRefreshAt: timestamp,
            scanSummary: ScanSummary.build(from: [repository]),
            repositories: [repository],
            recentActivityEvents: nil,
            repositoryUnavailableSinceByPath: nil,
            storageRevision: 0,
            persistenceState: .committed
        )
    }

    private func legacyV1JSON(from snapshot: AppGroupData) throws -> Data {
        var object = try jsonObject(from: snapshot)
        object["schemaVersion"] = RepositorySnapshotSchema.oldestMigratableVersion
        object.removeValue(forKey: "writtenAt")
        object.removeValue(forKey: "storageRevision")
        object.removeValue(forKey: "persistenceState")
        var repositories = try #require(object["repositories"] as? [[String: Any]])
        repositories[0].removeValue(forKey: "dataSource")
        object["repositories"] = repositories
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func crossRepositoryOverflowJSON(schemaVersion: Int) throws -> Data {
        var object = try jsonObject(
            from: fixture(label: "overflow-A", timestamp: "2026-07-18T09:00:00Z")
        )
        object["schemaVersion"] = schemaVersion
        object["storageRevision"] = 1

        var repositories = try #require(object["repositories"] as? [[String: Any]])
        var first = try #require(repositories.first)
        first["modifiedFileCount"] = Int.max
        first["changedFileCount"] = Int.max

        var second = first
        second["id"] = "overflow-B"
        second["name"] = "Repository overflow-B"
        second["path"] = "/tmp/SharedSnapshotStoreTests/overflow-B"
        second["changedFilesPreview"] = ["overflow-B.swift"]
        repositories = [first, second]
        object["repositories"] = repositories
        object["scanSummary"] = [
            "totalRepositories": 2,
            "changedRepositories": 2,
            "totalChangedFiles": Int.max,
            "errorRepositories": 0,
        ]

        if schemaVersion == RepositorySnapshotSchema.oldestMigratableVersion {
            object.removeValue(forKey: "writtenAt")
            object.removeValue(forKey: "storageRevision")
            object.removeValue(forKey: "persistenceState")
            object["repositories"] = repositories.map { repository in
                var legacy = repository
                legacy.removeValue(forKey: "dataSource")
                return legacy
            }
        }

        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func jsonObject(from snapshot: AppGroupData) throws -> [String: Any] {
        let data = try JSONEncoder().encode(snapshot)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func requireSuccess<T>(_ result: Result<T, AppGroupStoreError>) throws -> T {
        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw SnapshotTestFailure.unexpectedStoreError(error.localizedDescription)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("devpulse-shared-snapshot-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func removeTemporaryDirectory(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func temporaryFiles(in directory: URL, prefix: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ))?.filter { $0.lastPathComponent.hasPrefix(prefix) } ?? []
    }

    private static func date(_ iso8601: String) -> Date {
        ISO8601DateFormatter().date(from: iso8601)!
    }

    private func date(_ iso8601: String) -> Date {
        Self.date(iso8601)
    }

    // ────────────────────────────────────────────────────────────────
    // MARK: - Auto-rebuild regression tests
    // ────────────────────────────────────────────────────────────────

    @Test func autoRebuildSnapshotHasValidMetadata() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let store = self.store(in: directory, now: date("2026-07-18T10:00:00Z"))
        try "not valid json".data(using: .utf8)!.write(to: store.primaryURL)

        let read = try requireSuccess(store.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.schemaVersion == RepositorySnapshotSchema.version)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.storageRevision > 0)
        #expect(read.snapshot.generatedAt != nil)
        #expect(read.snapshot.writtenAt != nil)
        #expect(read.snapshot.scanSummary.totalRepositories == 0)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.appVersion != nil)
        #expect(read.snapshot.storageFormatVersion == RepositorySnapshotSchema.storageFormatVersion)
    }

    @Test func autoRebuildDoesNotCorruptExistingValidValidSnapshot() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let store = self.store(in: directory, now: date("2026-07-18T10:00:00Z"))
        let payload = fixture(label: "valid", timestamp: "2026-07-18T09:00:00Z")
        try requireSuccess(store.commit(payload))

        let originalPrimaryBytes = try Data(contentsOf: store.primaryURL)
        #expect(try Data(contentsOf: store.backupURL) == originalPrimaryBytes)

        // Load should return primary data, not trigger auto-rebuild
        let read = try requireSuccess(store.load())
        #expect(read.source == .primary)
        #expect(read.snapshot.repositories.first?.id == "valid")
        #expect(read.snapshot.persistenceState == .committed)

        // Files remain unchanged
        #expect(try Data(contentsOf: store.primaryURL) == originalPrimaryBytes)
        #expect(try Data(contentsOf: store.backupURL) == originalPrimaryBytes)
    }

    @Test func autoRebuildWithOnlyLegacyBackupSucceeds() throws {
        let directory = try temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let store = self.store(in: directory, now: date("2026-07-18T10:00:00Z"))

        // Write an old v1 schema backup with invalid data
        let snapshot = fixture(label: "old-backup", timestamp: "2026-07-18T09:00:00Z")
        var legacy = try #require(
            JSONSerialization.jsonObject(with: legacyV1JSON(from: snapshot))
                as? [String: Any]
        )
        var repositories = try #require(legacy["repositories"] as? [[String: Any]])
        repositories[0]["lastScannedAt"] = "corrupted"
        legacy["repositories"] = repositories
        let invalidBytes = try JSONSerialization.data(
            withJSONObject: legacy,
            options: [.sortedKeys]
        )
        try invalidBytes.write(to: store.backupURL)

        // Primary missing, backup invalid → auto-rebuild
        let read = try requireSuccess(store.load())
        #expect(read.source == .migratedPrimary)
        #expect(read.snapshot.persistenceState == .recovered)
        #expect(read.snapshot.repositories.isEmpty)
        #expect(read.snapshot.storageRevision > 0)
    }
}

private final class SnapshotOperationRecorder: @unchecked Sendable {
    private var recordedOperations: [SharedSnapshotStoreOperation] = []

    func record(_ operation: SharedSnapshotStoreOperation) {
        recordedOperations.append(operation)
    }

    func reset() {
        recordedOperations.removeAll()
    }

    func operations() -> [SharedSnapshotStoreOperation] {
        recordedOperations
    }
}

private actor ConcurrentReadCollector {
    private var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }

    func errors() -> [String] {
        values
    }
}

private final class InjectionGate: @unchecked Sendable {
    var isEnabled = false
}

private enum InjectedFailure: Error {
    case beforePrimaryReplacement
    case beforePrimaryBarrier
    case fullSyncUnavailable
    case afterPrimaryReplacement
}

private enum SnapshotTestFailure: Error {
    case unexpectedStoreError(String)
}
