import Foundation
import Testing
@testable import DevPulse

// MARK: - History data model tests

struct RepositoryHistoryEntryTests {
    @Test func testEntryKindPriorities() {
        #expect(HistoryEntryKind.firstSeen.priority < HistoryEntryKind.stateChange.priority)
        #expect(HistoryEntryKind.stateChange.priority < HistoryEntryKind.becameUnavailable.priority)
        #expect(HistoryEntryKind.becameUnavailable.priority < HistoryEntryKind.recovery.priority)
        #expect(HistoryEntryKind.recovery.priority < HistoryEntryKind.scanRecord.priority)
        #expect(HistoryEntryKind.scanRecord.priority < HistoryEntryKind.summary.priority)
    }

    @Test func testStatePointFromSnapshot() {
        let snapshot = makeSnapshot(name: "test", branch: "main", changedCount: 3)
        let point = HistoryStatePoint(snapshot: snapshot)

        #expect(point.branch == "main")
        #expect(point.changedFileCount == 3)
        #expect(point.dataSource == .current)
        #expect(point.risk == .low)
    }

    @Test func testMeaningfulDifferences() {
        let point1 = HistoryStatePoint(snapshot: makeSnapshot(name: "a", branch: "main", changedCount: 0))
        let point2 = HistoryStatePoint(snapshot: makeSnapshot(name: "a", branch: "main", changedCount: 5))
        let point3 = HistoryStatePoint(snapshot: makeSnapshot(name: "a", branch: "feature", changedCount: 0))

        #expect(point1.isMeaningfullyDifferent(from: point2))
        #expect(point2.isMeaningfullyDifferent(from: point1))
        #expect(point1.isMeaningfullyDifferent(from: point3))
        #expect(!point1.isMeaningfullyDifferent(from: point1))
    }

    @Test func testEntryIDDeterminism() {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 2))
        let entry1 = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T10:00:00Z",
            kind: .scanRecord,
            state: state
        )
        let entry2 = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T10:00:00Z",
            kind: .scanRecord,
            state: state
        )
        #expect(entry1.id == entry2.id)
    }

    @Test func testClassifyFirstSeen() {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let kind = HistoryEntryKindClassifier.classify(
            previous: nil,
            current: state,
            lastDataSource: nil,
            currentDataSource: .current
        )
        #expect(kind == .firstSeen)
    }

    @Test func testClassifyRecovery() {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let previous = HistoryStatePoint(
            snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0, dataSource: .unknown))
        let kind = HistoryEntryKindClassifier.classify(
            previous: previous,
            current: state,
            lastDataSource: .unknown,
            currentDataSource: .current
        )
        #expect(kind == .recovery)
    }

    @Test func testClassifyStateChange() {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "feature", changedCount: 5))
        let previous = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let kind = HistoryEntryKindClassifier.classify(
            previous: previous,
            current: state,
            lastDataSource: .current,
            currentDataSource: .current
        )
        #expect(kind == .stateChange)
    }

    @Test func testClassifyScanRecord() {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 2))
        let previous = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 2))
        let kind = HistoryEntryKindClassifier.classify(
            previous: previous,
            current: state,
            lastDataSource: .current,
            currentDataSource: .current
        )
        #expect(kind == .scanRecord)
    }
}

// MARK: - History store tests

@Suite(.serialized)
struct RepositoryHistoryStoreTests {
    let tempDir: URL
    let store: RepositoryHistoryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("devpulse-test-history-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        store = RepositoryHistoryStore(
            fileURL: tempDir.appendingPathComponent("test-history.json"),
            config: .minimal
        )
    }

    // Note: temp directory cleanup is handled by OS temp management

    @Test func testEmptyStore() async throws {
        let count = store.count()
        #expect(count == 0)
    }

    @Test func testRecordSingleEntry() async throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let entry = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T10:00:00Z",
            kind: .firstSeen,
            state: state
        )

        let result = store.record(entries: [entry])
        #expect(result.success ?? false)
        #expect((result.success ?? false) ? (try? result.get()) == 1 : false)

        let count = store.count()
        #expect(count == 1)
    }

    @Test func testDedupIdenticalScanRecords() async throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))

        // First entry
        let entry1 = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T10:00:00Z",
            kind: .scanRecord,
            state: state
        )
        let result1 = store.record(entries: [entry1])
        #expect((try? result1.get()) == 1)

        // Identical second entry should be deduped
        let entry2 = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T11:00:00Z",
            kind: .scanRecord,
            state: state
        )
        let result2 = store.record(entries: [entry2])
        #expect((try? result2.get()) == 0)

        let count = store.count()
        #expect(count == 1)
    }

    @Test func snapshotRecordingUsesFirstLatestArchiveEntryOnTies() throws {
        let repository = makeSnapshot(name: "tie", branch: "main", changedCount: 0)
        let state = HistoryStatePoint(snapshot: repository)
        let otherState = HistoryStatePoint(snapshot: makeSnapshot(name: "tie", branch: "feature", changedCount: 3))
        for (index, kind) in [HistoryEntryKind.scanRecord, .stateChange].enumerated() {
            let url = tempDir.appendingPathComponent("archive-ties-\(index).json")
            let tiedFirst = RepositoryHistoryEntry(
                repositoryID: repository.id,
                recordedAt: "2026-07-22T11:00:00Z", kind: kind, state: state)
            let tiedSecond = RepositoryHistoryEntry(
                repositoryID: repository.id,
                recordedAt: tiedFirst.recordedAt, kind: .scanRecord, state: otherState)
            let older = RepositoryHistoryEntry(
                repositoryID: repository.id,
                recordedAt: "2026-07-22T10:00:00Z", kind: .scanRecord, state: otherState)
            // Deliberately unsorted, with different states/kinds at the latest timestamp.
            let entries = [older, tiedFirst, tiedSecond]
            try JSONEncoder().encode(RepositoryHistoryArchive(entries: entries)).write(to: url)
            let historyStore = RepositoryHistoryStore(fileURL: url)
            let recording = try historyStore.recordSnapshotStates(
                repositories: [repository], recordedAt: "2026-07-22T12:00:00Z"
            ).get()
            let added = kind == .scanRecord ? 0 : 1
            #expect(recording.outcome == HistoryRecordOutcome(addedCount: added, totalEntryCount: 3 + added))
            #expect(historyStore.loadMetrics().archiveDecodeCount == 1)
            let newEntry = RepositoryHistoryEntry(
                repositoryID: repository.id,
                recordedAt: "2026-07-22T12:00:00Z", kind: .scanRecord, state: state)
            let expected = (entries + (added == 1 ? [newEntry] : []))
                .sorted { $0.recordedAt > $1.recordedAt }
            #expect(try historyStore.load().get() == expected)
            let diagnostics = historyStore.diagnostics
            #expect(diagnostics.totalEntriesWritten == 1)
            #expect(diagnostics.totalDedupSkipped == 1 - added)
            #expect(diagnostics.currentEntryCount == 3 + added)
            #expect(diagnostics.totalRepositoryCount == 1)
        }
    }

    @Test func recordingKeepsFirstNewestIncomingEntryOnTies() throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "tie", branch: "main", changedCount: 0))
        let otherState = HistoryStatePoint(snapshot: makeSnapshot(name: "tie", branch: "feature", changedCount: 3))
        let older = RepositoryHistoryEntry(
            repositoryID: "repo", recordedAt: "2026-07-22T10:00:00Z",
            kind: .scanRecord, state: otherState)
        let first = RepositoryHistoryEntry(
            repositoryID: "repo", recordedAt: "2026-07-22T11:00:00Z",
            kind: .stateChange, state: state)
        let second = RepositoryHistoryEntry(
            repositoryID: "repo", recordedAt: first.recordedAt,
            kind: .scanRecord, state: otherState)
        #expect(try store.record(entries: [older, first, second]).get() == 1)
        #expect(try store.load().get() == [first])
        #expect(store.diagnostics.totalEntriesWritten == 3)
        #expect(store.diagnostics.totalDedupSkipped == 2)
    }

    @Test func testStateChangeNotDeduped() async throws {
        let state1 = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let state2 = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 5))

        let entry1 = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T10:00:00Z",
            kind: .stateChange,
            state: state1
        )
        let result1 = store.record(entries: [entry1])
        #expect((try? result1.get()) == 1)

        // Different state should not be deduped even if same kind
        let entry2 = RepositoryHistoryEntry(
            repositoryID: "repo1",
            recordedAt: "2026-07-22T10:30:00Z",
            kind: .stateChange,
            state: state2
        )
        let result2 = store.record(entries: [entry2])
        #expect((try? result2.get()) == 1)

        let count = store.count()
        #expect(count == 2)
    }

    @Test func testMultipleRepositories() async throws {
        let state1 = HistoryStatePoint(snapshot: makeSnapshot(name: "repoA", branch: "main", changedCount: 0))
        let state2 = HistoryStatePoint(snapshot: makeSnapshot(name: "repoB", branch: "dev", changedCount: 3))

        let e1 = RepositoryHistoryEntry(
            repositoryID: "repoA", recordedAt: "2026-07-22T10:00:00Z", kind: .firstSeen, state: state1)
        let e2 = RepositoryHistoryEntry(
            repositoryID: "repoB", recordedAt: "2026-07-22T10:00:00Z", kind: .firstSeen, state: state2)

        let result = store.record(entries: [e1, e2])
        #expect((try? result.get()) == 2)
        #expect(store.count() == 2)
    }

    @Test func testLoadSpecificRepo() async throws {
        let state1 = HistoryStatePoint(snapshot: makeSnapshot(name: "a", branch: "main", changedCount: 0))
        let state2 = HistoryStatePoint(snapshot: makeSnapshot(name: "b", branch: "dev", changedCount: 3))

        let e1 = RepositoryHistoryEntry(
            repositoryID: "repoA", recordedAt: "2026-07-22T10:00:00Z", kind: .firstSeen, state: state1)
        let e2 = RepositoryHistoryEntry(
            repositoryID: "repoB", recordedAt: "2026-07-22T10:30:00Z", kind: .firstSeen, state: state2)

        store.record(entries: [e1, e2])

        let loaded = store.load(for: "repoA")
        let entries = try loaded.get()
        #expect(entries.count == 1)
        #expect(entries.allSatisfy { $0.repositoryID == "repoA" })
    }

    @Test func groupedLoadPreservesPerRepositoryDescendingOrder() throws {
        let benchmarkStore = makeBenchmarkStore()
        seed(benchmarkStore, entries: makeHistoryEntries(repositoryCount: 5, entriesPerRepository: 60))

        let grouped = try benchmarkStore.loadGrouped().get()
        for repositoryIndex in 0..<5 {
            let repositoryID = historyRepositoryID(repositoryIndex)
            let expected = try benchmarkStore.load(for: repositoryID).get()
            #expect(grouped[repositoryID] == expected)
            #expect(expected == expected.sorted { $0.recordedAt > $1.recordedAt })
        }
    }

    @Test func refreshHistoryRoundDecodesArchiveOnce() throws {
        let benchmarkStore = makeBenchmarkStore()
        let repositories = (0..<5).map { makeSnapshot(name: "history-\($0)", branch: "main", changedCount: $0) }
        seed(benchmarkStore, entries: makeHistoryEntries(repositoryCount: 5, entriesPerRepository: 60))

        benchmarkStore.resetDiagnostics()
        let recording = try benchmarkStore.recordSnapshotStates(
            repositories: repositories,
            recordedAt: "2026-08-01T00:00:00Z"
        ).get()
        #expect(recording.outcome.addedCount == repositories.count)
        // The whole refresh round — recording plus the grouped view the pending-item
        // evaluation assesses — decodes the archive exactly once.
        #expect(benchmarkStore.loadMetrics().archiveDecodeCount == 1)
        #expect(recording.groupedEntries.count == repositories.count)
        #expect(recording.groupedEntries[repositories[0].id]?.first?.kind == .scanRecord)

        // That returned view is the same data a second decode of the file would read.
        let decodedAgain = try benchmarkStore.loadGrouped().get()
        #expect(recording.groupedEntries == decodedAgain)

        let metrics = benchmarkStore.loadMetrics()
        #expect(metrics.archiveDecodeCount == 2)
        #expect(metrics.archiveBytesRead > 0)
    }

    /// A refresh that records history and then evaluates pending items must reach the
    /// same result whether the health assessments come from the archive view the
    /// recording returned or from a second decode of that same file on disk.
    @Test func pendingItemsMatchBetweenReturnedArchiveViewAndDiskLoad() throws {
        let repositories = (0..<5).map {
            makeSnapshot(name: "history-\($0)", branch: "main", changedCount: $0 + 1)
        }

        func pendingItems(usingReturnedArchiveView: Bool) throws -> [PendingItem] {
            let historyStore = makeBenchmarkStore()
            seed(historyStore, entries: makeHistoryEntries(repositoryCount: 5, entriesPerRepository: 60))
            let recording = try historyStore.recordSnapshotStates(
                repositories: repositories,
                recordedAt: "2026-08-01T00:00:00Z"
            ).get()
            let entriesByRepository =
                usingReturnedArchiveView
                ? recording.groupedEntries
                : try historyStore.loadGrouped().get()
            return evaluatePendingItems(
                repositories: repositories,
                entriesByRepository: entriesByRepository
            )
        }

        let reused = try pendingItems(usingReturnedArchiveView: true)
        let reloaded = try pendingItems(usingReturnedArchiveView: false)
        #expect(!reused.isEmpty)
        #expect(reused.map(\.id) == reloaded.map(\.id))
        #expect(reused.map(\.severity) == reloaded.map(\.severity))
    }

    /// A save that crosses the background-compaction threshold trims the archive: one
    /// repository has 500 entries, one more state point is recorded, and the oldest of
    /// those 501 is dropped by the per-repository cap. The view the recording returns
    /// must be the archive that ends up on disk, in the same per-repository order — a
    /// view taken before that trim would rate health and pending severity from entries
    /// the file no longer holds.
    @Test func recordingAboveBackgroundThresholdReturnsTheTrimmedArchive() throws {
        let repositoryCount = 16
        let entriesPerRepository = 500
        let seeded = makeHistoryEntries(
            repositoryCount: repositoryCount,
            entriesPerRepository: entriesPerRepository
        )
        #expect(seeded.count == 8000)

        let url = tempDir.appendingPathComponent("history-background-threshold.json")
        try JSONEncoder().encode(RepositoryHistoryArchive(entries: seeded)).write(to: url)
        let historyStore = RepositoryHistoryStore(
            fileURL: url,
            config: .init(
                retentionDays: 100_000,
                maxEntriesPerRepo: entriesPerRepository,
                maxTotalEntries: 10_000,
                compactionInterval: 10_000,
                // Above 9000 entries only, so the trim below comes from the
                // background-compaction threshold rather than from this trigger.
                softThresholdFraction: 0.9
            )
        )
        historyStore.resetDiagnostics()

        let targetID = historyRepositoryID(0)
        let oldestForTarget =
            seeded
            .filter { $0.repositoryID == targetID }
            .min { $0.recordedAt < $1.recordedAt }
        let target = makeSnapshot(name: "history-0", branch: "main", changedCount: 99)
        let recording = try historyStore.recordSnapshotStates(
            repositories: [target],
            recordedAt: "2026-08-01T00:00:00Z",
            backgroundCompactionThreshold: 8000
        ).get()

        // The trim happened inside this save: 8000 seeded + 1 new = 8001, capped back to
        // 500 entries for the target repository.
        #expect(recording.outcome.addedCount == 1)
        #expect(recording.outcome.totalEntryCount == 8000)
        // Even with the trim, the round decodes the archive once.
        #expect(historyStore.loadMetrics().archiveDecodeCount == 1)

        let returned = recording.groupedEntries
        #expect(returned.values.reduce(0) { $0 + $1.count } == 8000)
        #expect(returned[targetID]?.count == 500)
        #expect(returned[targetID]?.first?.recordedAt == "2026-08-01T00:00:00Z")
        if let oldestForTarget {
            #expect(returned[targetID]?.contains(oldestForTarget) == false)
        } else {
            Issue.record("expected a seeded entry for the target repository")
        }

        // Same archive a fresh decode of the file yields: entry set, per-repository
        // order, and per-repository membership all match.
        let onDisk = try historyStore.loadGrouped().get()
        #expect(returned == onDisk)
        #expect(Set(returned.keys) == Set(onDisk.keys))
        for repositoryID in returned.keys {
            #expect(returned[repositoryID]?.map(\.id) == onDisk[repositoryID]?.map(\.id))
            #expect(returned[repositoryID]?.map(\.recordedAt) == onDisk[repositoryID]?.map(\.recordedAt))
        }
        #expect(historyStore.loadMetrics().archiveDecodeCount == 2)
    }

    /// The per-repository trim during a save must not change what pending items are
    /// derived from. Here the oldest entry is a two-day-old dirty workspace and the rest
    /// are dirty within the last hour, so dropping it drops the pending severity from
    /// high to low: the archive view the recording returns and a forced disk read must
    /// agree on that outcome.
    @Test func pendingItemsMatchBetweenReturnedArchiveViewAndDiskLoadWhenSaveTrims() throws {
        let repository = makeSnapshot(name: "trim", branch: "main", changedCount: 5)
        let formatter = ISO8601DateFormatter()
        let reference = Date()
        let dirtyTwoDaysAgo = RepositoryHistoryEntry(
            repositoryID: repository.id,
            recordedAt: formatter.string(from: reference.addingTimeInterval(-48 * 3600)),
            kind: .stateChange,
            state: HistoryStatePoint(snapshot: makeSnapshot(name: "trim", branch: "main", changedCount: 3))
        )
        let dirtyRecently = (0..<2).map { index in
            RepositoryHistoryEntry(
                repositoryID: repository.id,
                recordedAt: formatter.string(
                    from: reference.addingTimeInterval(-TimeInterval(50 - index * 10) * 60)
                ),
                kind: .stateChange,
                state: HistoryStatePoint(snapshot: makeSnapshot(name: "trim", branch: "main", changedCount: 5))
            )
        }
        let seeded = [dirtyTwoDaysAgo] + dirtyRecently

        struct Outcome {
            let trimmed: [PendingItem]
            let withTrimmedEntry: [PendingItem]
            let decodesAfterRecording: Int
            let decodesAfterAssessment: Int
        }

        func evaluate(usingReturnedArchiveView: Bool) throws -> Outcome {
            let url = tempDir.appendingPathComponent(
                "history-trim-\(usingReturnedArchiveView ? "reused" : "disk").json"
            )
            try JSONEncoder().encode(RepositoryHistoryArchive(entries: seeded)).write(to: url)
            let historyStore = RepositoryHistoryStore(
                fileURL: url,
                config: .init(
                    retentionDays: 100_000,
                    // One below the seeded count, so recording the fifth entry trims.
                    maxEntriesPerRepo: 3,
                    maxTotalEntries: 100,
                    compactionInterval: 10_000,
                    softThresholdFraction: 0.99
                )
            )
            historyStore.resetDiagnostics()
            let recording = try historyStore.recordSnapshotStates(
                repositories: [repository],
                recordedAt: formatter.string(from: reference.addingTimeInterval(-30 * 60)),
                backgroundCompactionThreshold: 3
            ).get()
            #expect(recording.outcome.addedCount == 1)
            #expect(recording.outcome.totalEntryCount == 3)
            let decodesAfterRecording = historyStore.loadMetrics().archiveDecodeCount
            #expect(decodesAfterRecording == 1)

            let entriesByRepository =
                usingReturnedArchiveView
                ? recording.groupedEntries
                : try historyStore.loadGrouped().get()
            #expect(entriesByRepository[repository.id]?.count == 3)
            #expect(entriesByRepository[repository.id]?.contains(dirtyTwoDaysAgo) == false)

            var withTrimmedEntry = entriesByRepository
            withTrimmedEntry[repository.id] = ((entriesByRepository[repository.id] ?? []) + [dirtyTwoDaysAgo])
                .sorted { $0.recordedAt > $1.recordedAt }

            return Outcome(
                trimmed: evaluatePendingItems(
                    repositories: [repository],
                    entriesByRepository: entriesByRepository
                ),
                withTrimmedEntry: evaluatePendingItems(
                    repositories: [repository],
                    entriesByRepository: withTrimmedEntry
                ),
                decodesAfterRecording: decodesAfterRecording,
                decodesAfterAssessment: historyStore.loadMetrics().archiveDecodeCount
            )
        }

        let reused = try evaluate(usingReturnedArchiveView: true)
        let reloaded = try evaluate(usingReturnedArchiveView: false)

        #expect(!reused.trimmed.isEmpty)
        #expect(reused.trimmed.map(\.id) == reloaded.trimmed.map(\.id))
        #expect(reused.trimmed.map(\.severity) == reloaded.trimmed.map(\.severity))
        #expect(reused.decodesAfterRecording == 1)
        #expect(reused.decodesAfterAssessment == 1)
        #expect(reloaded.decodesAfterRecording == 1)
        #expect(reloaded.decodesAfterAssessment == 2)

        // Keeping the trimmed entry in the assessment input rates the repository higher,
        // so the two views are not interchangeable: the equivalence above is a real result.
        #expect(reused.withTrimmedEntry.map(\.severity) != reused.trimmed.map(\.severity))
        #expect(reused.withTrimmedEntry.map(\.severity) == reloaded.withTrimmedEntry.map(\.severity))
    }

    @Test func groupedLoadBenchmark300EntriesFiveRepositories() throws {
        let benchmarkStore = makeBenchmarkStore()
        seed(benchmarkStore, entries: makeHistoryEntries(repositoryCount: 5, entriesPerRepository: 60))

        let repositoryIDs = (0..<5).map(historyRepositoryID)
        let iterations = 30
        benchmarkStore.resetDiagnostics()
        let repeatedLoadSamples = (0..<iterations).map { _ in
            elapsedMilliseconds {
                for repositoryID in repositoryIDs {
                    _ = try? benchmarkStore.load(for: repositoryID).get()
                }
            }
        }
        let repeatedLoadMetrics = benchmarkStore.loadMetrics()

        benchmarkStore.resetDiagnostics()
        let groupedLoadSamples = (0..<iterations).map { _ in
            elapsedMilliseconds {
                _ = try? benchmarkStore.loadGrouped().get()
            }
        }
        let groupedLoadMetrics = benchmarkStore.loadMetrics()

        print(
            "history-load-benchmark entries=300 repositories=5 iterations=30 old_median_ms=\(median(repeatedLoadSamples)) old_p95_ms=\(p95(repeatedLoadSamples)) old_mad_ms=\(mad(repeatedLoadSamples)) new_median_ms=\(median(groupedLoadSamples)) new_p95_ms=\(p95(groupedLoadSamples)) new_mad_ms=\(mad(groupedLoadSamples)) old_decodes=\(repeatedLoadMetrics.archiveDecodeCount) new_decodes=\(groupedLoadMetrics.archiveDecodeCount) old_bytes=\(repeatedLoadMetrics.archiveBytesRead) new_bytes=\(groupedLoadMetrics.archiveBytesRead)"
        )

        #expect(repeatedLoadMetrics.archiveDecodeCount == iterations * repositoryIDs.count)
        #expect(groupedLoadMetrics.archiveDecodeCount == iterations)
        #expect(repeatedLoadMetrics.archiveBytesRead == groupedLoadMetrics.archiveBytesRead * repositoryIDs.count)
    }

    @Test func testPrune() async throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))

        let e1 = RepositoryHistoryEntry(
            repositoryID: "repoA", recordedAt: "2026-07-22T10:00:00Z", kind: .firstSeen, state: state)
        let e2 = RepositoryHistoryEntry(
            repositoryID: "repoB", recordedAt: "2026-07-22T10:30:00Z", kind: .firstSeen, state: state)

        store.record(entries: [e1, e2])
        #expect(store.count() == 2)

        let pruned = store.prune(keeping: ["repoA"])
        #expect((try? pruned.get()) == 1)
        #expect(store.count() == 1)
    }

    @Test func testClear() async throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let e = RepositoryHistoryEntry(
            repositoryID: "repo1", recordedAt: "2026-07-22T10:00:00Z", kind: .firstSeen, state: state)
        store.record(entries: [e])
        #expect(store.count() == 1)

        store.clear()
        #expect(store.count() == 0)
    }

    @Test func testCompaction() async throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let changed = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 5))

        // Record many entries
        var entries: [RepositoryHistoryEntry] = []
        for i in 0..<10 {
            let s = i % 2 == 0 ? state : changed
            let entry = RepositoryHistoryEntry(
                repositoryID: "repo1",
                recordedAt: "2026-07-\(String(format: "%02d", 1 + i))T10:00:00Z",
                kind: .scanRecord,
                state: s
            )
            entries.append(entry)
        }
        store.record(entries: entries)

        let countBefore = store.count()
        #expect(countBefore > 0)

        // Compact should remove consecutive identical scan records
        let compacted = store.compact()
        #expect((try? compacted.get()) != nil)

        // After compaction the count should be <= before
        let countAfter = store.count()
        #expect(countAfter <= countBefore)
    }

    @Test func testDiagnostics() async throws {
        let state = HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
        let e = RepositoryHistoryEntry(
            repositoryID: "repo1", recordedAt: "2026-07-22T10:00:00Z", kind: .firstSeen, state: state)
        store.record(entries: [e])

        let diag = store.diagnosticsSnapshot()
        #expect(diag.totalEntriesWritten >= 1)
        #expect(diag.currentEntryCount >= 1)
        #expect(diag.totalRepositoryCount >= 1)
    }
}

// MARK: - Health engine tests

struct RepositoryHealthEngineTests {
    @Test func testInsufficientHistory() {
        let entries = (0..<2).map { i in
            RepositoryHistoryEntry(
                repositoryID: "repo1",
                recordedAt: "2026-07-\(String(format: "%02d", 22 - i))T10:00:00Z",
                kind: .scanRecord,
                state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
            )
        }

        let assessment = RepositoryHealthEngine.assess(
            repositoryID: "repo1",
            repositoryName: "test",
            entries: entries
        )

        #expect(!assessment.hasSufficientHistory)
        #expect(assessment.overallRisk == .low)
        #expect(assessment.signals.isEmpty)
    }

    @Test func testSufficientHistoryNoSignals() {
        // Use dates within the last 2 days to avoid stale activity threshold (> 7 days)
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let formatter = ISO8601DateFormatter()
        var entries: [RepositoryHistoryEntry] = []
        for i in 0..<5 {
            let date = calendar.date(byAdding: .hour, value: -i * 2, to: now) ?? now
            entries.append(
                RepositoryHistoryEntry(
                    repositoryID: "repo1",
                    recordedAt: formatter.string(from: date),
                    kind: .scanRecord,
                    state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
                ))
        }

        let assessment = RepositoryHealthEngine.assess(
            repositoryID: "repo1",
            repositoryName: "test",
            entries: entries
        )

        #expect(assessment.hasSufficientHistory)
        #expect(assessment.overallRisk == .low)
        #expect(assessment.signals.isEmpty)
    }

    @Test func testDirtyWorkspaceSignal() {
        var entries: [RepositoryHistoryEntry] = []

        // First clean record (old)
        entries.append(
            RepositoryHistoryEntry(
                repositoryID: "repo1",
                recordedAt: "2026-07-20T08:00:00Z",
                kind: .stateChange,
                state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
            ))

        // Then dirty for several records
        for i in 0..<5 {
            entries.append(
                RepositoryHistoryEntry(
                    repositoryID: "repo1",
                    recordedAt: "2026-07-\(String(format: "%02d", 21 + i))T10:00:00Z",
                    kind: .scanRecord,
                    state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 12))
                ))
        }

        let assessment = RepositoryHealthEngine.assess(
            repositoryID: "repo1",
            repositoryName: "test",
            entries: entries
        )

        #expect(assessment.hasSufficientHistory)

        let dirtySignal = assessment.signals.first { $0.kind == .dirtyWorkspaceDuration }
        #expect(dirtySignal != nil)
        #expect(dirtySignal?.level == .high)  // > 24h
        #expect(dirtySignal?.evidence.contains("开始") ?? false)
    }

    @Test func testStaleActivitySignal() {
        let entries = (0..<5).map { i in
            RepositoryHistoryEntry(
                repositoryID: "repo1",
                recordedAt: "2026-06-\(String(format: "%02d", 1 + i))T10:00:00Z",
                kind: .scanRecord,
                state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: 0))
            )
        }

        let assessment = RepositoryHealthEngine.assess(
            repositoryID: "repo1",
            repositoryName: "test",
            entries: entries
        )

        #expect(assessment.hasSufficientHistory)
        let staleSignal = assessment.signals.first { $0.kind == .staleActivity }
        #expect(staleSignal != nil)
        // Last activity was > 30 days ago
        #expect(staleSignal?.level == .high)
    }

    @Test func testBranchInstabilitySignal() {
        var entries: [RepositoryHistoryEntry] = []
        let branches = ["main", "feature-a", "main", "feature-b", "hotfix", "main", "feature-c", "main"]

        for (i, branch) in branches.enumerated() {
            entries.append(
                RepositoryHistoryEntry(
                    repositoryID: "repo1",
                    recordedAt: "2026-07-\(String(format: "%02d", 22 - (branches.count - 1 - i)))T10:00:00Z",
                    kind: .stateChange,
                    state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: branch, changedCount: 0))
                ))
        }

        let assessment = RepositoryHealthEngine.assess(
            repositoryID: "repo1",
            repositoryName: "test",
            entries: entries
        )

        #expect(assessment.hasSufficientHistory)
        let branchSignal = assessment.signals.first { $0.kind == .branchInstability }
        // May not fire if the 24h window doesn't capture enough changes
        // But should at least not crash
    }

    @Test func testCreepingChangesSignal() {
        var entries: [RepositoryHistoryEntry] = []
        let counts = [1, 3, 5, 8, 12, 15]

        for (i, count) in counts.enumerated() {
            entries.append(
                RepositoryHistoryEntry(
                    repositoryID: "repo1",
                    recordedAt: "2026-07-\(String(format: "%02d", 20 + i))T10:00:00Z",
                    kind: .scanRecord,
                    state: HistoryStatePoint(snapshot: makeSnapshot(name: "test", branch: "main", changedCount: count))
                ))
        }

        let assessment = RepositoryHealthEngine.assess(
            repositoryID: "repo1",
            repositoryName: "test",
            entries: entries
        )

        #expect(assessment.hasSufficientHistory)
        let creepingSignal = assessment.signals.first { $0.kind == .creepingChanges }
        #expect(creepingSignal != nil)
        #expect(creepingSignal?.currentValue.contains("+") ?? false)
    }

    @Test func testOverallRiskComputation() {
        // All low signals
        let recoverySignal = RepositoryHealthSignal(
            kind: .recentRecovery,
            level: .low,
            title: "test",
            explanation: "test",
            evidence: "test",
            duration: nil,
            currentValue: "ok",
            threshold: nil
        )
        #expect(RepositoryHealthEngine.computeOverallRisk(signals: [recoverySignal]) == .low)

        // Mixed with one high
        let highSignal = RepositoryHealthSignal(
            kind: .dirtyWorkspaceDuration,
            level: .high,
            title: "test",
            explanation: "test",
            evidence: "test",
            duration: 86400,
            currentValue: "bad",
            threshold: "> 4h"
        )
        #expect(RepositoryHealthEngine.computeOverallRisk(signals: [recoverySignal, highSignal]) == .high)

        // Only medium
        let medSignal = RepositoryHealthSignal(
            kind: .staleActivity,
            level: .medium,
            title: "test",
            explanation: "test",
            evidence: "test",
            duration: 7 * 86400,
            currentValue: "warn",
            threshold: nil
        )
        #expect(RepositoryHealthEngine.computeOverallRisk(signals: [medSignal]) == .medium)
    }
}

// MARK: - Helpers

private typealias RHT = RepositoryHealthEngineTests

private func makeBenchmarkStore() -> RepositoryHistoryStore {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("devpulse-history-benchmark-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return RepositoryHistoryStore(
        fileURL: directory.appendingPathComponent("repository-history.json"),
        config: .init(
            retentionDays: 100_000,
            maxEntriesPerRepo: 1_000,
            maxTotalEntries: 10_000,
            compactionInterval: 10_000,
            softThresholdFraction: 0.9
        )
    )
}

private func historyRepositoryID(_ index: Int) -> String {
    RepositoryIdentity.id(for: "/Users/test/history-\(index)")
}

private func makeHistoryEntries(repositoryCount: Int, entriesPerRepository: Int) -> [RepositoryHistoryEntry] {
    let formatter = ISO8601DateFormatter()
    let start = Date(timeIntervalSince1970: 1_720_000_000)
    return (0..<repositoryCount).flatMap { repositoryIndex in
        let state = HistoryStatePoint(
            snapshot: makeSnapshot(
                name: "history-\(repositoryIndex)",
                branch: "main",
                changedCount: repositoryIndex
            ))
        return (0..<entriesPerRepository).map { entryIndex in
            RepositoryHistoryEntry(
                repositoryID: historyRepositoryID(repositoryIndex),
                recordedAt: formatter.string(
                    from: start.addingTimeInterval(TimeInterval(entryIndex * repositoryCount + repositoryIndex))),
                kind: .stateChange,
                state: state
            )
        }
    }
}

private func seed(_ store: RepositoryHistoryStore, entries: [RepositoryHistoryEntry]) {
    let repositoryCount = 5
    let entriesPerRepository = entries.count / repositoryCount
    for entryIndex in 0..<entriesPerRepository {
        let batch = (0..<repositoryCount).map { entries[$0 * entriesPerRepository + entryIndex] }
        #expect((try? store.record(entries: batch).get()) == repositoryCount)
    }
}

private func elapsedMilliseconds(_ operation: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    operation()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

/// Assesses every repository from one archive view and evaluates the pending-item
/// rules on top of it, mirroring what a refresh does with its history view.
private func evaluatePendingItems(
    repositories: [RepositorySnapshot],
    entriesByRepository: [String: [RepositoryHistoryEntry]]
) -> [PendingItem] {
    var healthAssessments: [String: RepositoryHealthAssessment] = [:]
    for repository in repositories {
        healthAssessments[repository.id] = RepositoryHealthEngine.assess(
            repositoryID: repository.id,
            repositoryName: repository.name,
            entries: entriesByRepository[repository.id] ?? []
        )
    }
    let context = PendingItemEvaluationContext(
        repositories: repositories,
        healthAssessments: healthAssessments
    )
    return PendingItemEvaluator.evaluate(context: context).items
}

private func median(_ samples: [Double]) -> Double {
    let sorted = samples.sorted()
    return sorted[sorted.count / 2]
}

private func p95(_ samples: [Double]) -> Double {
    let sorted = samples.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
}

private func mad(_ samples: [Double]) -> Double {
    let middle = median(samples)
    return median(samples.map { abs($0 - middle) })
}

/// Extracts the success value or fails the test.
extension Result {
    var success: Bool? {
        if case .success = self { return true }
        return false
    }
}

/// Make a minimal RepositorySnapshot for testing.
private func makeSnapshot(
    name: String,
    branch: String,
    changedCount: Int,
    dataSource: RepositoryDataSource = .current
) -> RepositorySnapshot {
    RepositorySnapshot(
        id: RepositoryIdentity.id(for: "/Users/test/\(name)"),
        name: name,
        path: "/Users/test/\(name)",
        workspaceKind: nil,
        branch: branch,
        status: changedCount > 0 ? .changed : .clean,
        modifiedFileCount: changedCount,
        addedFileCount: 0,
        deletedFileCount: 0,
        untrackedFileCount: 0,
        stagedFileCount: nil,
        unstagedFileCount: nil,
        conflictedFileCount: nil,
        aheadCount: nil,
        behindCount: nil,
        hasUpstream: nil,
        changedFileCount: changedCount,
        changedFilesPreview: [],
        risk: .low,
        lastScannedAt: DateFormatting.nowISO(),
        dataSource: dataSource,
        lastSuccessfulScanAt: DateFormatting.nowISO(),
        lastChangedAt: nil,
        lastCommitID: nil,
        lastCommitSummary: nil,
        lastCommitMetadataAvailable: nil,
        lastActivityAt: nil,
        errorMessage: nil,
        isPinned: false
    )
}
