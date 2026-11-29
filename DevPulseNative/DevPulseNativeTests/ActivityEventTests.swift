import Foundation
import Testing
@testable import DevPulse

struct ActivityEventTests {
    @Test func unchangedSnapshotsDoNotProduceDuplicateEvents() {
        let baseline = snapshot()
        let previous = data([baseline], generatedAt: "2026-07-15T10:00:00Z")
        let current = data([baseline], generatedAt: "2026-07-15T10:05:00Z")

        #expect(
            ActivityEventDiffer.events(
                previous: previous,
                current: current,
                observedAt: current.generatedAt
            ).isEmpty)

        let legacyCounts = snapshot(modified: 1, staged: nil, unstaged: nil)
        let explicitCounts = snapshot(modified: 1, staged: 0, unstaged: 1)
        #expect(
            ActivityEventDiffer.events(
                previous: legacyCounts,
                current: explicitCounts,
                observedAt: "2026-07-15T10:10:00Z"
            ).isEmpty)
    }

    @Test func differDetectsCommitWorkingTreeStagingBranchSyncAndConflictTransitions() {
        let previous = snapshot(
            branch: "main",
            modified: 1,
            staged: 0,
            unstaged: 1,
            conflicted: 0,
            ahead: 0,
            behind: 0,
            lastCommitID: "old",
            lastCommitSummary: "Old"
        )
        let current = snapshot(
            branch: "feature",
            modified: 2,
            untracked: 1,
            staged: 1,
            unstaged: 2,
            conflicted: 1,
            ahead: 2,
            behind: 1,
            lastCommitID: "new",
            lastCommitSummary: "New"
        )

        let detected = ActivityEventDiffer.events(
            previous: previous,
            current: current,
            observedAt: "2026-07-16T10:00:00Z"
        )
        let kinds = Set(detected.map(\.kind))

        #expect(
            kinds
                == Set([
                    .newCommit,
                    .workingTreeChanged,
                    .stagingChanged,
                    .branchChanged,
                    .synchronizationChanged,
                    .conflictStarted,
                ]))
        #expect(
            detected.map(\.kind) == [
                .conflictStarted,
                .newCommit,
                .branchChanged,
                .synchronizationChanged,
                .stagingChanged,
                .workingTreeChanged,
            ])

        let resolved = snapshot(
            branch: "feature",
            modified: 2,
            untracked: 1,
            staged: 1,
            unstaged: 2,
            conflicted: 0,
            ahead: 2,
            behind: 1,
            lastCommitID: "new",
            lastCommitSummary: "New"
        )
        let resolutionKinds = ActivityEventDiffer.events(
            previous: current,
            current: resolved,
            observedAt: "2026-07-16T10:05:00Z"
        ).map(\.kind)
        #expect(resolutionKinds == [.conflictResolved])
        #expect(
            ActivityEventDiffer.events(
                previous: snapshot(modified: 2),
                current: snapshot(modified: 1),
                observedAt: "2026-07-16T10:10:00Z"
            ).map(\.kind) == [.workingTreeChanged])
    }

    @Test func readFailureIsDeduplicatedAndRecoveryIsRecorded() {
        let readable = snapshot(modified: 2, staged: 1, unstaged: 1)
        let failed = readable.retainingLastSuccessfulData(
            attemptedAt: "2026-07-16T11:00:00Z",
            errorMessage: "读取失败"
        )
        let repeatedFailure = failed.retainingLastSuccessfulData(
            attemptedAt: "2026-07-16T11:05:00Z",
            errorMessage: "读取失败"
        )

        #expect(
            ActivityEventDiffer.events(
                previous: readable,
                current: failed,
                observedAt: "2026-07-16T11:00:00Z"
            ).map(\.kind) == [.readFailed])
        #expect(
            ActivityEventDiffer.events(
                previous: failed,
                current: repeatedFailure,
                observedAt: "2026-07-16T11:05:00Z"
            ).isEmpty)
        #expect(
            ActivityEventDiffer.events(
                previous: repeatedFailure,
                current: readable,
                observedAt: "2026-07-16T11:10:00Z"
            ).map(\.kind) == [.readRecovered])
    }

    @Test func attentionCountCoversConflictsAndReadFailuresOnly() {
        // 「最近变化」提示条只统计需要优先确认的事件（冲突开始 / 读取失败），
        // 冲突解除、读取恢复与普通改动不计入，避免计数与提示口径漂移。
        // 已解除/已恢复的注意力事件同样不计入：它们不再需要优先确认。
        let readable = snapshot(modified: 2, conflicted: 1)
        let failed = readable.retainingLastSuccessfulData(
            attemptedAt: "2026-07-16T11:00:00Z",
            errorMessage: "读取失败"
        )

        let conflictStarted = try? #require(
            event(
                previous: snapshot(modified: 2, conflicted: 0),
                current: snapshot(modified: 2, conflicted: 1),
                at: "2026-07-16T10:00:00Z",
                kind: .conflictStarted
            ))
        let conflictResolved = try? #require(
            event(
                previous: snapshot(modified: 2, conflicted: 1),
                current: snapshot(modified: 2, conflicted: 0),
                at: "2026-07-16T10:30:00Z",
                kind: .conflictResolved
            ))
        let readFailed = try? #require(
            event(
                previous: readable,
                current: failed,
                at: "2026-07-16T11:00:00Z",
                kind: .readFailed
            ))
        let readRecovered = try? #require(
            event(
                previous: failed,
                current: readable,
                at: "2026-07-16T11:30:00Z",
                kind: .readRecovered
            ))
        let changed = try? #require(makeWorkingTreeEvent(from: 1, to: 2, at: "2026-07-16T12:00:00Z"))

        let all = [conflictStarted, conflictResolved, readFailed, readRecovered, changed].compactMap { $0 }
        #expect(all.count == 5)
        #expect(ActivityTimelineAttention.count(in: all) == 0)

        #expect(
            ActivityTimelineAttention.count(
                in: [conflictStarted, readFailed].compactMap { $0 }
            ) == 2)
        #expect(
            ActivityTimelineAttention.count(
                in: [conflictResolved, readRecovered, changed].compactMap { $0 }
            ) == 0)
        #expect(ActivityTimelineAttention.count(in: []) == 0)
    }

    @Test func attentionCountReflectsUnresolvedStateOnly() throws {
        // 注意力计数只统计「未解除」的冲突开始 / 读取失败：
        // 后续出现解除/恢复事件后不再计入；再次冲突/再次失败则恢复计入。
        let conflictStarted = try #require(
            event(
                previous: snapshot(conflicted: 0, id: "repo-a"),
                current: snapshot(conflicted: 1, id: "repo-a"),
                at: "2026-07-16T10:00:00Z",
                kind: .conflictStarted
            ))
        let conflictResolved = try #require(
            event(
                previous: snapshot(conflicted: 1, id: "repo-a"),
                current: snapshot(conflicted: 0, id: "repo-a"),
                at: "2026-07-16T10:30:00Z",
                kind: .conflictResolved
            ))
        let conflictRestarted = try #require(
            event(
                previous: snapshot(conflicted: 0, id: "repo-a"),
                current: snapshot(conflicted: 1, id: "repo-a"),
                at: "2026-07-16T11:00:00Z",
                kind: .conflictStarted
            ))
        let readable = snapshot(id: "repo-b")
        let failed = readable.retainingLastSuccessfulData(
            attemptedAt: "2026-07-16T11:00:00Z",
            errorMessage: "读取失败"
        )
        let readFailed = try #require(
            event(
                previous: readable,
                current: failed,
                at: "2026-07-16T11:00:00Z",
                kind: .readFailed
            ))
        let readRecovered = try #require(
            event(
                previous: failed,
                current: readable,
                at: "2026-07-16T11:30:00Z",
                kind: .readRecovered
            ))

        #expect(ActivityTimelineAttention.count(in: [conflictStarted]) == 1)
        #expect(
            ActivityTimelineAttention.count(
                in: [conflictStarted, conflictResolved]
            ) == 0)
        #expect(
            ActivityTimelineAttention.count(
                in: [conflictStarted, conflictResolved, conflictRestarted]
            ) == 1)
        #expect(ActivityTimelineAttention.count(in: [readFailed]) == 1)
        #expect(
            ActivityTimelineAttention.count(
                in: [readFailed, readRecovered]
            ) == 0)
        // 跨仓库独立：repo-a 未解除 + repo-b 已恢复 → 只计 repo-a
        #expect(
            ActivityTimelineAttention.count(
                in: [conflictStarted, readFailed, readRecovered]
            ) == 1)
    }

    @Test func ordinaryEventsDoNotChangeAttentionRecoveryOrDisplayOrder() throws {
        let started = try #require(
            event(
                previous: snapshot(conflicted: 0, id: "repo-a"),
                current: snapshot(conflicted: 1, id: "repo-a"),
                at: "2026-07-16T10:00:00Z", kind: .conflictStarted
            ))
        let resolved = try #require(
            event(
                previous: snapshot(conflicted: 1, id: "repo-a"),
                current: snapshot(conflicted: 0, id: "repo-a"),
                at: "2026-07-16T10:30:00.000Z", kind: .conflictResolved
            ))
        let open = try #require(
            event(
                previous: snapshot(conflicted: 0, id: "repo-b"),
                current: snapshot(conflicted: 1, id: "repo-b"),
                at: "2026-07-16T11:00:00Z", kind: .conflictStarted
            ))
        let ordinary = try #require(
            event(
                previous: snapshot(modified: 0, id: "repo-a"),
                current: snapshot(modified: 1, id: "repo-a"),
                at: "invalid-timestamp", kind: .workingTreeChanged
            ))
        // Unsorted input, mixed timestamp formats and an ordinary event from
        // the same repository must not alter the latest attention family.
        let mixed = [ordinary, started, open, resolved]
        #expect(ActivityTimelineAttention.openAttentionEvents(in: mixed) == [open])
        #expect(ActivityTimelineAttention.split(events: mixed, displayedPrefix: 2) == (0, 1))
        #expect(ActivityTimelineAttention.split(events: mixed, displayedPrefix: 3) == (1, 0))
        #expect(ActivityTimelineAttention.openAttentionEvents(in: [ordinary]).isEmpty)
    }

    @Test func attentionSplitSeparatesDisplayedAndEarlierRecords() throws {
        // 12 条事件按时间倒序（最新在前）排列，模拟视图折叠态输入：
        // 索引 0-1 repo-a 改动；2 冲突开始（未解除，在折叠区内）；
        // 3-7 repo-b 改动；8-9 repo-c 改动；10 repo-b 读取失败（未解除，在更早记录）；11 repo-d 改动。
        let conflictStarted = try #require(
            event(
                previous: snapshot(conflicted: 0, id: "repo-a"),
                current: snapshot(conflicted: 1, id: "repo-a"),
                at: "2026-07-16T11:50:00Z",
                kind: .conflictStarted
            ))
        let readableB = snapshot(id: "repo-b")
        let failedB = readableB.retainingLastSuccessfulData(
            attemptedAt: "2026-07-16T11:10:00Z",
            errorMessage: "读取失败"
        )
        let readFailed = try #require(
            event(
                previous: readableB,
                current: failedB,
                at: "2026-07-16T11:10:00Z",
                kind: .readFailed
            ))
        var ordered: [ActivityEvent] = []
        ordered.append(try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T12:00:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 1, to: 2, at: "2026-07-16T11:55:00Z")))
        ordered.append(conflictStarted)
        ordered.append(try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T11:45:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 1, to: 2, at: "2026-07-16T11:40:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T11:35:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 1, to: 2, at: "2026-07-16T11:30:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T11:25:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T11:20:00Z")))
        ordered.append(try #require(makeWorkingTreeEvent(from: 1, to: 2, at: "2026-07-16T11:15:00Z")))
        ordered.append(readFailed)
        ordered.append(try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T11:05:00Z")))
        #expect(ordered.count == 12)

        // 折叠前 8 条：只有索引 2 的冲突开始可见，索引 10 的读取失败在更早记录中
        #expect(ActivityTimelineAttention.split(events: ordered, displayedPrefix: 8) == (displayed: 1, additional: 1))
        // 展开全部：两条都在显示区内
        #expect(ActivityTimelineAttention.split(events: ordered, displayedPrefix: 12) == (displayed: 2, additional: 0))
        // 显示区为空：全部计入 additional
        #expect(ActivityTimelineAttention.split(events: ordered, displayedPrefix: 0) == (displayed: 0, additional: 2))
        // 前 3 条仍含索引 2 的冲突开始
        #expect(ActivityTimelineAttention.split(events: ordered, displayedPrefix: 3) == (displayed: 1, additional: 1))
        // 两条未解除事件都未进入显示区
        #expect(ActivityTimelineAttention.split(events: ordered, displayedPrefix: 1) == (displayed: 0, additional: 2))
    }

    @Test func persistedTransitionPreventsReplayAfterSnapshotWriteFailureButAllowsCycles() throws {
        let first = try #require(
            makeWorkingTreeEvent(
                from: 0,
                to: 1,
                at: "2026-07-16T11:00:00Z"
            ))
        let replay = try #require(
            makeWorkingTreeEvent(
                from: 0,
                to: 1,
                at: "2026-07-16T11:05:00Z"
            ))
        let inverse = try #require(
            makeWorkingTreeEvent(
                from: 1,
                to: 0,
                at: "2026-07-16T11:10:00Z"
            ))
        let repeatedAfterCycle = try #require(
            makeWorkingTreeEvent(
                from: 0,
                to: 1,
                at: "2026-07-16T11:15:00Z"
            ))

        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [replay],
                comparedTo: [first]
            ).isEmpty)
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [repeatedAfterCycle],
                comparedTo: [inverse, first]
            ) == [repeatedAfterCycle])
    }

    @Test func batchDeduplicationUsesTheAcceptedCandidateAsTheFamilyBaseline() throws {
        // Stored history: one working-tree event and one commit event.
        let seeded = try #require(
            makeWorkingTreeEvent(
                from: 0, to: 1, at: "2026-07-16T11:00:00Z"
            ))
        let priorCommit = try #require(
            event(
                previous: snapshot(lastCommitID: "base", lastCommitSummary: "Base"),
                current: snapshot(lastCommitID: "prev", lastCommitSummary: "Prev"),
                at: "2026-07-16T11:05:00Z",
                kind: .newCommit
            ))

        // One batch, deliberately out of order. `latest` is newer than the
        // stored working-tree event, so accepting it moves the family baseline
        // for the rest of the same batch; the commit family is unaffected by
        // either working-tree candidate.
        let latest = try #require(
            makeWorkingTreeEvent(
                from: 2, to: 3, at: "2026-07-16T12:30:00Z"
            ))
        let latestReplay = try #require(
            makeWorkingTreeEvent(
                from: 2, to: 3, at: "2026-07-16T12:20:00Z"
            ))
        let commitReplay = try #require(
            event(
                previous: snapshot(lastCommitID: "base", lastCommitSummary: "Base"),
                current: snapshot(lastCommitID: "prev", lastCommitSummary: "Prev"),
                at: "2026-07-16T12:10:00Z",
                kind: .newCommit
            ))
        let nextCommit = try #require(
            event(
                previous: snapshot(lastCommitID: "prev", lastCommitSummary: "Prev"),
                current: snapshot(lastCommitID: "next", lastCommitSummary: "Next"),
                at: "2026-07-16T12:00:00Z",
                kind: .newCommit
            ))

        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [latestReplay, nextCommit, commitReplay, latest],
                comparedTo: [seeded, priorCommit]
            ) == [latest, nextCommit])

        // The same replay is *not* a duplicate of the older stored event, which
        // is what makes the drop above attributable to the batch baseline.
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [latestReplay],
                comparedTo: [seeded]
            ) == [latestReplay])
    }

    @Test func equalTimestampTieBreakSelectsTheDedupBaselineWithinAFamily() throws {
        let at = "2026-07-20T13:00:00Z"
        let started = try #require(
            event(
                previous: snapshot(conflicted: 0),
                current: snapshot(conflicted: 1),
                at: at,
                kind: .conflictStarted
            ))
        let resolved = try #require(
            event(
                previous: snapshot(conflicted: 1),
                current: snapshot(conflicted: 0),
                at: at,
                kind: .conflictResolved
            ))

        // Both share the conflict family and the timestamp; conflictStarted
        // sorts first (lower priority), so it is the baseline of the family.
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [resolved, started],
                comparedTo: []
            ) == [started, resolved])

        // The baseline is decided by ordering, not by kind: a replay of the
        // family's newest event drops even though the incoming array holds the
        // other family member first.
        let startedReplay = try #require(
            event(
                previous: snapshot(conflicted: 0),
                current: snapshot(conflicted: 1),
                at: "2026-07-20T13:10:00Z",
                kind: .conflictStarted
            ))
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [startedReplay],
                comparedTo: [resolved, started]
            ).isEmpty)

        // The opposite transition is not a duplicate of that baseline, so it
        // is still accepted.
        let resolvedReplay = try #require(
            event(
                previous: snapshot(conflicted: 1),
                current: snapshot(conflicted: 0),
                at: "2026-07-20T13:05:00Z",
                kind: .conflictResolved
            ))
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [resolvedReplay],
                comparedTo: [resolved, started]
            ) == [resolvedReplay])
    }

    @Test func eventStoreDeduplicatesSortsAndTrimsWhileKeepingCrossDayEvents() throws {
        let url = temporaryURL()
        let store = ActivityEventStore(fileURL: url, capacity: 2)
        let older = try #require(
            makeWorkingTreeEvent(
                from: 0,
                to: 1,
                at: "2026-07-14T09:00:00Z"
            ))
        let middle = try #require(
            makeWorkingTreeEvent(
                from: 1,
                to: 2,
                at: "2026-07-15T09:00:00Z"
            ))
        let newest = try #require(
            makeWorkingTreeEvent(
                from: 2,
                to: 3,
                at: "2026-07-16T09:00:00Z"
            ))

        let merged = store.merging(
            existing: [older, middle],
            newEvents: [middle, newest]
        )
        #expect(merged.map(\.id) == [newest.id, middle.id])

        let saved = try store.save(merged).get()
        let loaded = try store.load().get()
        #expect(saved == loaded.events)
        #expect(
            loaded.events.map(\.occurredAt) == [
                "2026-07-16T09:00:00Z",
                "2026-07-15T09:00:00Z",
            ])
    }

    @Test func eventStoreMigratesLegacyArrayAndRecoversCorruption() throws {
        let url = temporaryURL()
        let store = ActivityEventStore(fileURL: url)
        let event = try #require(
            makeWorkingTreeEvent(
                from: 0,
                to: 1,
                at: "2026-07-16T09:00:00Z"
            ))
        try JSONEncoder().encode([event]).write(to: url, options: .atomic)

        let migrated = try store.load().get()
        #expect(migrated.recovery == .migratedLegacy)
        #expect(migrated.events == [event])
        let archive = try JSONDecoder().decode(
            ActivityEventArchive.self,
            from: Data(contentsOf: url)
        )
        #expect(archive.schemaVersion == ActivityEventArchive.currentSchemaVersion)

        try Data("not-json".utf8).write(to: url, options: .atomic)
        let recovered = try store.load().get()
        #expect(recovered.recovery == .recoveredCorruption)
        #expect(recovered.events.isEmpty)
        #expect(try store.save([event]).get() == [event])
        #expect(try store.load().get().events == [event])
    }

    @Test func widgetProjectionIsBoundedRecentPriorityOrderedAndRoundTrips() throws {
        let conflict = try #require(
            event(
                previous: snapshot(conflicted: 0),
                current: snapshot(conflicted: 1),
                at: "2026-07-15T08:00:00Z",
                kind: .conflictStarted
            ))
        let latest = try #require(
            makeWorkingTreeEvent(
                from: 0,
                to: 1,
                at: "2026-07-16T08:00:00Z"
            ))
        let old = try #require(
            makeWorkingTreeEvent(
                from: 1,
                to: 2,
                at: "2026-07-01T08:00:00Z"
            ))
        let summaries = ActivityEventWidgetSummaryBuilder.build(
            from: [latest, old, conflict],
            now: try #require(DateFormatting.date(from: "2026-07-16T09:00:00Z"))
        )

        #expect(summaries.count == 2)
        #expect(summaries.first?.kind == .conflictStarted)
        #expect(!summaries.contains { $0.id == old.id })

        let payload = data([snapshot()], generatedAt: "2026-07-16T09:00:00Z")
            .withRecentActivityEvents(summaries)
        let decoded = try JSONDecoder().decode(
            AppGroupData.self,
            from: JSONEncoder().encode(payload)
        )
        #expect(decoded.recentActivityEvents == summaries)
        #expect(
            ActivityEventWidgetSummaryBuilder.topSummary(
                from: decoded.recentActivityEvents ?? []
            )?.id == conflict.id)
    }

    @Test func normalizedSnapshotRemapsLegacyActivityIDsAndDropsRemovedSummaries() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("activity-normalize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repository")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: repository)

        let legacyRepository = snapshot(id: "legacy-repository", path: alias.path)
        let legacyEvent = ActivityEventSummary(
            id: "legacy-event",
            repositoryID: "legacy-repository",
            repositoryName: legacyRepository.name,
            kind: .workingTreeChanged,
            occurredAt: "2026-07-16T09:00:00Z",
            message: "旧路径活动",
            priority: ActivityEventKind.workingTreeChanged.priority
        )
        let removedEvent = ActivityEventSummary(
            id: "removed-event",
            repositoryID: "removed-repository",
            repositoryName: "Removed",
            kind: .workingTreeChanged,
            occurredAt: "2026-07-16T09:01:00Z",
            message: "已移除活动",
            priority: ActivityEventKind.workingTreeChanged.priority
        )
        let normalized = RepositoryIdentity.normalize(
            data([legacyRepository], generatedAt: "2026-07-16T09:05:00Z")
                .withRecentActivityEvents([legacyEvent, removedEvent])
        )

        let currentID = RepositoryIdentity.id(for: repository.path)
        let repositoryIDs = normalized.repositories.map { $0.id }
        let eventRepositoryIDs = normalized.recentActivityEvents?.map { $0.repositoryID } ?? []
        #expect(repositoryIDs == [currentID])
        #expect(eventRepositoryIDs == [currentID])
        #expect(normalized.recentActivityEvents?.first?.id == legacyEvent.id)
    }

    @Test func eventStorePruningKeepsOnlyCurrentRepositoryIDs() throws {
        let store = ActivityEventStore(fileURL: temporaryURL())
        let kept = try #require(makeWorkingTreeEvent(from: 0, to: 1, at: "2026-07-16T09:00:00Z"))
        let removed = kept.remappingRepositoryID(to: "removed-repository")

        let pruned = store.pruning(
            [kept, removed],
            keepingRepositoryIDs: [kept.repositoryID]
        )

        #expect(pruned.map(\.repositoryID) == [kept.repositoryID])
        #expect(pruned.map(\.id) == [kept.id])
    }

    // ────────────────────────────────────────────────
    // MARK: - 排序快路径与归一化恒等
    // ────────────────────────────────────────────────

    /// 定宽 `YYYY-MM-DDTHH:MM:SSZ` 的字典序等于时间序，快路径据此直接比较字符
    /// 串。小数秒、带偏移量和不可解析的时间戳不具备该性质，必须继续走通用路径。
    @Test func orderingKeepsChronologicalOrderForNonCanonicalTimestamps() {
        let fractional = [
            orderedEvent(id: "later", at: "2026-07-16T10:00:01Z"),
            orderedEvent(id: "fraction", at: "2026-07-16T10:00:00.500Z"),
            orderedEvent(id: "earlier", at: "2026-07-16T10:00:00Z"),
        ]
        #expect(ActivityEventOrdering.sorted(fractional).map(\.id) == ["later", "fraction", "earlier"])

        // 同一时刻的两种写法：字符串序与时间序不同，通用路径以字符串序为准。
        let equalInstants = [
            orderedEvent(id: "utc", at: "2026-07-16T10:00:00Z"),
            orderedEvent(id: "offset", at: "2026-07-16T15:30:00+05:30"),
        ]
        #expect(ActivityEventOrdering.sorted(equalInstants).map(\.id) == ["offset", "utc"])

        let unparseable = [
            orderedEvent(id: "unparseable", at: "not-a-timestamp"),
            orderedEvent(id: "canonical", at: "2026-07-16T10:00:00Z"),
        ]
        #expect(ActivityEventOrdering.sorted(unparseable).map(\.id) == ["unparseable", "canonical"])
    }

    /// `isStrictlyOrdered` 决定 `ActivityEventStore` 能否跳过重新归一化，所以它
    /// 只在“已经有序且 id 唯一、时间戳全部规范”时才能为真。
    @Test func strictlyOrderedAcceptsOnlyCanonicalSortedUniqueLists() {
        let newest = orderedEvent(id: "newest", at: "2026-07-16T10:00:00Z")
        let middle = orderedEvent(id: "middle", at: "2026-07-16T09:00:00Z")
        let oldest = orderedEvent(id: "oldest", at: "2026-07-16T08:00:00Z")

        #expect(ActivityEventOrdering.isStrictlyOrdered([]))
        #expect(ActivityEventOrdering.isStrictlyOrdered([newest]))
        #expect(ActivityEventOrdering.isStrictlyOrdered([newest, middle, oldest]))
        #expect(!ActivityEventOrdering.isStrictlyOrdered([middle, newest, oldest]))
        #expect(!ActivityEventOrdering.isStrictlyOrdered([oldest, middle, newest]))
        #expect(!ActivityEventOrdering.isStrictlyOrdered([newest, newest]))
        #expect(
            !ActivityEventOrdering.isStrictlyOrdered([
                orderedEvent(id: "fractional", at: "2026-07-16T10:00:00.500Z"),
                orderedEvent(id: "canonical", at: "2026-07-16T10:00:00Z"),
            ]))
    }

    /// 已归一化的归档在“本轮没有新事件”时原样返回：即恒等，而不是另一份等值副本。
    @Test func eventStoreMergingLeavesAnAlreadyNormalizedArchiveAlone() throws {
        let store = ActivityEventStore(fileURL: temporaryURL(), capacity: 3)
        let newest = orderedEvent(id: "newest", at: "2026-07-16T10:00:00Z")
        let middle = orderedEvent(id: "middle", at: "2026-07-16T09:00:00Z")
        let oldest = orderedEvent(id: "oldest", at: "2026-07-16T08:00:00Z")
        let archive = [newest, middle, oldest]

        #expect(store.merging(existing: archive, newEvents: []) == archive)

        // 容量截断与去重不因该恒等被跳过。
        let beyondCapacity = archive + [orderedEvent(id: "older", at: "2026-07-16T07:00:00Z")]
        #expect(
            store.merging(existing: beyondCapacity, newEvents: []).map(\.id)
                == ["newest", "middle", "oldest"])

        let unsorted = [oldest, newest, middle]
        #expect(
            store.merging(existing: unsorted, newEvents: []).map(\.id)
                == ["newest", "middle", "oldest"])

        let duplicate = [
            orderedEvent(id: "dup", at: "2026-07-16T09:00:00Z"),
            newest,
            orderedEvent(id: "dup", at: "2026-07-16T11:00:00Z"),
        ]
        let merged = store.merging(existing: duplicate, newEvents: [])
        #expect(merged.map(\.id) == ["dup", "newest"])
        #expect(merged.first?.occurredAt == "2026-07-16T11:00:00Z")
    }

    /// 裁剪只按仓库过滤，但结果仍必须是归一化后的顺序，即使恒等快路径因输入
    /// 乱序而不可用。
    @Test func eventStorePruningNormalizesTheKeptEvents() throws {
        let store = ActivityEventStore(fileURL: temporaryURL())
        let newest = orderedEvent(id: "newest", repository: "keep", at: "2026-07-16T10:00:00Z")
        let oldest = orderedEvent(id: "oldest", repository: "keep", at: "2026-07-16T08:00:00Z")
        let dropped = orderedEvent(id: "dropped", repository: "drop", at: "2026-07-16T09:00:00Z")

        let pruned = store.pruning(
            [oldest, dropped, newest],
            keepingRepositoryIDs: ["keep"]
        )

        #expect(pruned.map(\.id) == ["newest", "oldest"])
    }

    @Test func linkedWorktreesProduceIsolatedEvents() {
        let worktreeA = snapshot(
            modified: 0, id: "worktree-A", path: "/tmp/worktree-A"
        )
        let worktreeB = snapshot(
            modified: 0, id: "worktree-B", path: "/tmp/worktree-B"
        )
        let previous = data([worktreeA, worktreeB], generatedAt: "2026-07-20T08:00:00Z")

        let changedA = snapshot(
            modified: 3, untracked: 1,
            id: "worktree-A", path: "/tmp/worktree-A"
        )
        let current = data([changedA, worktreeB], generatedAt: "2026-07-20T09:00:00Z")

        let events = ActivityEventDiffer.events(
            previous: previous,
            current: current,
            observedAt: current.generatedAt
        )

        #expect(events.map(\.repositoryID) == ["worktree-A"])
        #expect(events.count == 1)
        #expect(events.first?.kind == ActivityEventKind.workingTreeChanged)
    }

    @Test func bothWorktreesChangedProduceSeparateEvents() {
        let prevA = snapshot(
            modified: 0, id: "wt-A", path: "/tmp/wt-A"
        )
        let prevB = snapshot(
            modified: 1, id: "wt-B", path: "/tmp/wt-B"
        )
        let previous = data([prevA, prevB], generatedAt: "2026-07-20T08:00:00Z")

        let currA = snapshot(
            modified: 3, id: "wt-A", path: "/tmp/wt-A"
        )
        let currB = snapshot(
            modified: 0, id: "wt-B", path: "/tmp/wt-B"
        )
        let current = data([currA, currB], generatedAt: "2026-07-20T09:00:00Z")

        let events = ActivityEventDiffer.events(
            previous: previous,
            current: current,
            observedAt: current.generatedAt
        )

        let idsByKind: [String: [ActivityEventKind]] = Dictionary(
            grouping: events,
            by: \.repositoryID
        ).mapValues { $0.map(\.kind) }

        #expect(idsByKind["wt-A"] == [ActivityEventKind.workingTreeChanged])
        #expect(idsByKind["wt-B"] == [ActivityEventKind.workingTreeChanged])
    }

    @Test func eventStoreSaveLoadThenDedupPreventsReplay() throws {
        let url = temporaryURL()
        let store = ActivityEventStore(fileURL: url)

        let e1 = try #require(
            makeWorkingTreeEvent(
                from: 0, to: 1, at: "2026-07-20T09:00:00Z"
            ))
        #expect(try store.save([e1]).get() == [e1])

        let loaded = try store.load().get()
        #expect(loaded.events == [e1])

        let replay = try #require(
            makeWorkingTreeEvent(
                from: 0, to: 1, at: "2026-07-20T10:00:00Z"
            ))
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [replay],
                comparedTo: loaded.events
            ).isEmpty)

        let diff = try #require(
            makeWorkingTreeEvent(
                from: 1, to: 2, at: "2026-07-20T11:00:00Z"
            ))
        #expect(
            ActivityEventDeduplicator.newEvents(
                from: [diff],
                comparedTo: loaded.events
            ) == [diff])
    }

    @Test func unchangedStateAfterWakeOrRestartProducesNoEvents() {
        let snap = snapshot(modified: 2, staged: 1, unstaged: 1)
        let previous = data([snap], generatedAt: "2026-07-20T08:00:00Z")
        let current = data([snap], generatedAt: "2026-07-20T10:00:00Z")

        #expect(
            ActivityEventDiffer.events(
                previous: previous,
                current: current,
                observedAt: current.generatedAt
            ).isEmpty)
    }

    @Test func oldSharedSnapshotWithoutEventOrCommitFieldsStillDecodes() throws {
        let payload = data([
            snapshot(lastCommitID: "commit-id", lastCommitSummary: "Subject")
        ])
        let encoded = try JSONEncoder().encode(payload)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "recentActivityEvents")
        var repositories = try #require(object["repositories"] as? [[String: Any]])
        repositories[0].removeValue(forKey: "lastCommitID")
        object["repositories"] = repositories

        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(AppGroupData.self, from: legacyData)
        #expect(decoded.recentActivityEvents == nil)
        #expect(decoded.repositories.first?.lastCommitID == nil)
        #expect(decoded.repositories.first?.lastCommitSummary == "Subject")
    }

    @Test func identicalActivityEventsAreDeduplicated() {
        // Pair 1: state change 0→2 produces one event
        let base = snapshot(modified: 0)
        let changed = snapshot(modified: 2)
        let events1 = ActivityEventDiffer.events(
            previous: data([base], generatedAt: "2026-07-20T08:00:00Z"),
            current: data([changed], generatedAt: "2026-07-20T09:00:00Z"),
            observedAt: "2026-07-20T09:00:00Z"
        )
        #expect(events1.count == 1)

        // Pair 2: identical state produces no differ events
        let events2 = ActivityEventDiffer.events(
            previous: data([changed], generatedAt: "2026-07-20T09:00:00Z"),
            current: data([changed], generatedAt: "2026-07-20T10:00:00Z"),
            observedAt: "2026-07-20T10:00:00Z"
        )
        #expect(events2.isEmpty)

        // Deduplicator: same event filtered when already in history
        #expect(ActivityEventDeduplicator.newEvents(from: events1, comparedTo: events1).isEmpty)

        // Change one value → event appears once
        let further = snapshot(modified: 3)
        let events3 = ActivityEventDiffer.events(
            previous: data([changed], generatedAt: "2026-07-20T09:00:00Z"),
            current: data([further], generatedAt: "2026-07-20T11:00:00Z"),
            observedAt: "2026-07-20T11:00:00Z"
        )
        #expect(events3.count == 1)
        #expect(ActivityEventDeduplicator.newEvents(from: events3, comparedTo: events1) == events3)
    }

    // ────────────────────────────────────────────────
    // MARK: - ActivityTimelineBuilder 状态分类
    // ────────────────────────────────────────────────

    @Test func timelineBuilderClassifiesNeverScannedAndNoRepositories() {
        #expect(ActivityTimelineBuilder.build(from: [], lastScanAt: nil).state == .neverScanned)
        #expect(ActivityTimelineBuilder.build(from: [], lastScanAt: Date()).state == .noRepositories)
    }

    // ────────────────────────────────────────────────
    // MARK: - Widget 活动摘要（ActivityEventWidgetSummaryBuilder）
    // ────────────────────────────────────────────────

    private func widgetEvent(
        id: String,
        at: String
    ) -> ActivityEvent {
        ActivityEvent(
            id: id,
            repositoryID: "repo-\(id)",
            repositoryName: "Repo \(id)",
            kind: .newCommit,
            occurredAt: at,
            before: ActivityEventState(snapshot: snapshot(modified: 0)),
            after: ActivityEventState(snapshot: snapshot(modified: 1))
        )
    }

    @Test func widgetSummaryKeepsOnlyTheThreeMostRecentEvents() {
        let now = date("2026-07-16T12:00:00Z")
        let events = [
            widgetEvent(id: "a", at: "2026-07-16T09:00:00Z"),
            widgetEvent(id: "b", at: "2026-07-16T09:30:00Z"),
            widgetEvent(id: "c", at: "2026-07-16T10:00:00Z"),
            widgetEvent(id: "d", at: "2026-07-16T10:30:00Z"),
            widgetEvent(id: "e", at: "2026-07-16T11:00:00Z"),
        ]

        let summary = ActivityEventWidgetSummaryBuilder.build(from: events, now: now)

        #expect(summary.count == ActivityEventWidgetSummaryBuilder.maximumCount)
        #expect(summary.map(\.repositoryID) == ["repo-e", "repo-d", "repo-c"])
    }

    @Test func widgetSummaryToleratesSmallFutureTimestampsButNotLargeOnes() {
        let now = date("2026-07-16T12:00:00Z")
        let events = [
            widgetEvent(id: "within", at: "2026-07-16T12:00:30Z"),
            widgetEvent(id: "beyond", at: "2026-07-16T12:01:01Z"),
        ]

        let summary = ActivityEventWidgetSummaryBuilder.build(from: events, now: now)

        #expect(summary.map(\.repositoryID) == ["repo-within"])
    }

    @Test func widgetSummaryDropsEventsOlderThanRecencyWindow() {
        let now = date("2026-07-16T12:00:00Z")
        let events = [
            widgetEvent(id: "boundary", at: "2026-07-09T12:00:00Z"),
            widgetEvent(id: "old", at: "2026-07-09T11:59:59Z"),
        ]

        let summary = ActivityEventWidgetSummaryBuilder.build(from: events, now: now)

        #expect(summary.map(\.repositoryID) == ["repo-boundary"])
    }

    @Test func widgetSummaryFiltersEventsWithInvalidDates() {
        let now = date("2026-07-16T12:00:00Z")
        let events = [
            widgetEvent(id: "valid", at: "2026-07-16T10:00:00Z"),
            widgetEvent(id: "garbage", at: "not-a-date"),
            widgetEvent(id: "empty", at: ""),
        ]

        let summary = ActivityEventWidgetSummaryBuilder.build(from: events, now: now)

        #expect(summary.map(\.repositoryID) == ["repo-valid"])
    }

    private func date(_ value: String) -> Date {
        DateFormatting.date(from: value)!
    }

    private func makeWorkingTreeEvent(
        from oldCount: Int,
        to newCount: Int,
        at: String
    ) -> ActivityEvent? {
        event(
            previous: snapshot(modified: oldCount),
            current: snapshot(modified: newCount),
            at: at,
            kind: .workingTreeChanged
        )
    }

    /// 显式指定 id、仓库与时间戳的事件，用于精确锁定排序与去重结果。
    private func orderedEvent(
        id: String,
        repository: String = "repo",
        at: String,
        kind: ActivityEventKind = .workingTreeChanged
    ) -> ActivityEvent {
        ActivityEvent(
            id: id,
            repositoryID: repository,
            repositoryName: repository,
            kind: kind,
            occurredAt: at,
            before: ActivityEventState(snapshot: snapshot(modified: 0)),
            after: ActivityEventState(snapshot: snapshot(modified: 1))
        )
    }

    private func event(
        previous: RepositorySnapshot,
        current: RepositorySnapshot,
        at: String,
        kind: ActivityEventKind
    ) -> ActivityEvent? {
        ActivityEventDiffer.events(
            previous: previous,
            current: current,
            observedAt: at
        ).first { $0.kind == kind }
    }

    private func data(
        _ repositories: [RepositorySnapshot],
        generatedAt: String = "2026-07-16T08:00:00Z"
    ) -> AppGroupData {
        AppGroupData(
            schemaVersion: RepositorySnapshotSchema.version,
            generatedAt: generatedAt,
            writtenAt: nil,
            scanSummary: ScanSummary.build(from: repositories),
            repositories: repositories
        )
    }

    private func snapshot(
        branch: String = "main",
        modified: Int = 0,
        added: Int = 0,
        deleted: Int = 0,
        untracked: Int = 0,
        staged: Int? = 0,
        unstaged: Int? = 0,
        conflicted: Int = 0,
        ahead: Int = 0,
        behind: Int = 0,
        dataSource: RepositoryDataSource = .current,
        lastCommitID: String? = "base",
        lastCommitSummary: String? = "Base",
        id: String = "repo-id",
        path: String = "/tmp/Repo"
    ) -> RepositorySnapshot {
        let changed = modified + added + deleted + untracked
        return RepositorySnapshot(
            id: id,
            name: "Repo",
            path: path,
            branch: branch,
            status: dataSource == .current ? (changed > 0 ? .changed : .clean) : .error,
            modifiedFileCount: modified,
            addedFileCount: added,
            deletedFileCount: deleted,
            untrackedFileCount: untracked,
            stagedFileCount: staged,
            unstagedFileCount: unstaged,
            conflictedFileCount: conflicted,
            aheadCount: ahead,
            behindCount: behind,
            hasUpstream: true,
            changedFileCount: changed,
            changedFilesPreview: [],
            risk: .low,
            lastScannedAt: "2026-07-16T08:00:00Z",
            dataSource: dataSource,
            lastSuccessfulScanAt: dataSource == .current ? "2026-07-16T08:00:00Z" : nil,
            lastChangedAt: "2026-07-16T07:00:00Z",
            lastCommitID: lastCommitID,
            lastCommitSummary: lastCommitSummary,
            lastCommitMetadataAvailable: true,
            lastActivityAt: nil,
            errorMessage: dataSource == .current ? nil : "读取失败",
            isPinned: false
        )
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("activity-events-\(UUID().uuidString).json")
    }
}
