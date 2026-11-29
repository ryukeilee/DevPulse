# Concurrency / sendability audit

Scope: every `@unchecked Sendable` and every `nonisolated(unsafe)` declaration in
`DevPulseNative/` at the time of the audit. The goal is not to remove the
escape hatches — most are justified — but to make each one accountable, and to
retire the ones where the compiler can check the invariant for free.

Inventory before the change: **44 `@unchecked Sendable` hits** = 29 production
declarations + 14 test declarations + 1 doc-comment mention
(`grep -rn '@unchecked Sendable' DevPulseNative | wc -l`), and
**15 `nonisolated(unsafe)`**.

Inventory after the change: **41 hits** (3 production declarations promoted),
unchanged `nonisolated(unsafe)` count.

## Decisions

| Outcome | Types | Rationale |
|---|---|---|
| Promoted to `Sendable` | `DependencyInferenceEngine`, `ImpactPropagationEngine`, `ReleaseReadinessEngine` | `final class`, every stored property is an immutable `let` (`Logger`, `Configuration`, both themselves `Sendable`). No shared mutable state exists, so `@unchecked` was only suppressing a compiler error caused by the opt-out itself. |
| Kept, documented in code | `BackupRetentionPolicy`, `BoundedResult` | `BackupRetentionPolicy` stores a non-`Sendable` `FileManager` but no mutable state; `BoundedResult.failure(Error)` carries an `Error` payload that Swift does not statically know to be `Sendable`. Both are read-only after construction. |
| Kept, listed below | the remaining 26 production + 14 test types | Real shared mutable state guarded by a lock, a serial queue, an actor, or a single-resume box. |

`@unchecked` is correct for the second and third rows, but it is a promise, not a
proof: adding a mutable stored property to any of those types silently breaks the
promise. Treat the "protection" column as the invariant a reviewer must re-check
when such a type changes.

## Production types (29, now 26 after promotion)

| # | Type | File | Protection / invariant | Verdict |
|---|---|---|---|---|
| 1 | `WorkspaceStore` | `Core/WorkspaceModel.swift` | Serial `DispatchQueue`, instance `NSLock`, static `NSLock`, plus a POSIX file lock for cross-process writes | keep |
| 2 | `PerformanceBaselineManager` | `Core/PerformanceBaseline.swift` | `NSLock` around all mutable baseline state | keep |
| 3 | `PendingItemNotificationStore` | `Core/PendingItemNotificationStore.swift` | Serial queue + instance lock + static lock | keep |
| 4 | `RepositoryHistoryStore` | `Core/RepositoryHistoryStore.swift` | Serial queue + instance lock + static lock | keep |
| 5 | `PendingItemStore` | `Core/PendingItemStore.swift` | Serial queue + instance lock + static lock | keep |
| 6 | `AnalysisCache` | `Core/AnalysisCache.swift` | `OSAllocatedUnfairLock` | keep |
| 7 | `DependencyInferenceEngine` | `Core/DependencyInferenceEngine.swift` | Stateless: immutable `let` only | **promoted to `Sendable`** |
| 8 | `BoundedResult<T>` | `Core/Lifecycle/LifecycleSupport.swift` | Immutable enum; `failure(Error)` payload is only read, never mutated | keep (`@unchecked` required) |
| 9 | `BaselineManager` | `Core/BaselineManager.swift` | `OSAllocatedUnfairLock` | keep |
| 10 | `ChangeImpactStore` | `Core/ChangeImpactStore.swift` | Serial queue + static `NSLock` | keep |
| 11 | `ImpactPropagationEngine` | `Core/ImpactPropagationEngine.swift` | Immutable `logger` + `Configuration` only | **promoted to `Sendable`** |
| 12 | `GitInvocationCounter` | `Core/RefreshEngine.swift` | `NSLock` | keep |
| 13 | `OffloadedCallCancellation` | `Core/RefreshEngine.swift` | `OSAllocatedUnfairLock` | keep |
| 14 | `SharedSnapshotStore` | `Core/SharedSnapshotStore.swift` | Instance `NSLock` + static `NSLock` + file lock | keep |
| 15 | `CanonicalizationScope` (`RepositoryIdentity`) | `Core/Models/SnapshotSchemaAndIdentity.swift` | `NSLock` around the canonicalisation map | keep |
| 16 | `ReleaseReadinessEngine` | `Core/ReleaseReadinessEngine.swift` | Immutable `logger` + `Configuration` only | **promoted to `Sendable`** |
| 17 | `RefreshCancellationToken` | `Core/RefreshStage.swift` | `NSLock` around the cancel flag | keep |
| 18 | `FaultInjector` | `Core/FaultInjector.swift` | Instance `NSLock` + static `NSLock` guarding the static enable flag | keep |
| 19 | `TimeoutResultBox<Value>` | `Core/GitRepositoryScanner.swift` | `NSLock` + single-resume guard (prevents double continuation resume) | keep |
| 20 | `Semaphore` (`ChangeImpactEngine`) | `Core/ChangeImpactEngine.swift` | `NSLock`-backed bounded semaphore | keep |
| 21 | `BackupManager` | `Core/Backup/BackupManager.swift` | Serial queue + static `NSLock` | keep |
| 22 | `BackupRetentionPolicy` | `Core/Backup/BackupRetentionPolicy.swift` | No mutable state; holds a non-`Sendable` `FileManager` used synchronously | keep (documented in code) |
| 23 | `RestoreManager` | `Core/Backup/RestoreManager.swift` | Serial queue + `NSLock` | keep |
| 24 | `RefreshObservationStore` | `Core/RefreshObservation.swift` | Serial queue, all access via `sync` | keep |
| 25 | `ScanMetricsCollector` | `Utilities/ProcessRunner.swift` | `NSLock` | keep |
| 26 | `GlobalFullScanConcurrency` | `Utilities/ProcessRunner.swift` | `NSLock` around semaphore slots | keep |
| 27 | `ProcessPipeDrain` | `Utilities/ProcessRunner.swift` | `NSLock` around drained chunks | keep |
| 28 | `ProcessOutputCollector` | `Utilities/ProcessRunner.swift` | `NSLock` around the bounded buffer | keep |
| 29 | `SharedFormatters` | `Utilities/DateFormatting.swift` | `NSLock` around formatter caches | keep |

## Test types (14 declarations)

Test-side conformance only needs to survive a concurrent test process; these are
not shipped in the app. Still, two of them were unguarded and are recorded here
so a future parallel-testing experiment (see `docs/test-signing-modes.md`) does
not silently race.

| # | Type | File | Protection | Verdict |
|---|---|---|---|---|
| T1 | `SnapshotOperationObserver` | `DevPulseNativeTests/LifecyclePerformanceTests.swift` | No lock; append-only array read after the observed window | keep (test-only, single reader) |
| T2 | `SnapshotOperationRecorder` | `DevPulseNativeTests/SharedSnapshotStoreTests.swift` | `NSLock` | keep |
| T3 | `InjectionGate` | `DevPulseNativeTests/SharedSnapshotStoreTests.swift` | No lock; one-shot gate consumed once by the test body | keep (test-only) |
| T4 | `MockGitCommandRunner` | `DevPulseNativeTests/RefreshEngineIntegrationTests.swift` | `NSLock` over queued results/counters | keep |
| T5 | `StoreWriteCounter` | `DevPulseNativeTests/ReliabilityLabTests.swift` | `NSLock` | keep |
| T6 | `BlockingFirstActivityWrite` | `DevPulseNativeTests/ReliabilityLabTests.swift` | `NSLock` + semaphore handshake | keep |
| T7 | `ActivityArchiveBenchmarkFixture` | `DevPulseNativeTests/ReliabilityLabTests.swift` | All stored properties are `let` | keep (could be promoted later; left as-is to keep this change minimal) |
| T8 | `MockScanExecutor` | `DevPulseNativeTests/LifecycleSleepWakeTests.swift` | `NSLock` | keep |
| T9 | `CancellationFlag` | `DevPulseNativeTests/ScanConcurrencyTests.swift` | `NSLock` | keep |
| T10 | `MockGitCommandRunner` | `DevPulseNativeTests/RefreshCompletionTests.swift` | `NSLock` | keep |
| T11 | `GitCallLedger` | `DevPulseNativeTests/DiscoveryGitCallAccountingTests.swift` | `NSLock` | keep |
| T12 | `GitConcurrencyProbe` | `DevPulseNativeTests/ScanPerformanceTests.swift` | `NSLock` around peak counters | keep |
| T13 | `MockSnapshotStore` | `DevPulseNativeTests/LifecycleIntegrationTests.swift` | `NSLock` | keep |
| T14 | `RefreshPhaseRecorder` | `DevPulseNativeTests/EndToEndRefreshMeasurementTests.swift` | `NSLock` | keep |

The 15th `grep` hit in that target is a doc comment in
`RefreshEngineIntegrationTests.swift` that names `@unchecked Sendable`; it is not
a declaration.

## `nonisolated(unsafe)` (15)

| Locations | Reason | Action |
|---|---|---|
| 13 × `ScanScheduler` notification/observer tokens (`Core/ScanScheduler.swift`) | `@MainActor`-isolated class whose `deinit` is nonisolated; removing the observers from `deinit` requires reaching the stored tokens without actor hop. Each token is only touched from the main actor or from `deinit` after the scheduler is no longer reachable. | keep; do not "fix" by adding locks — the tokens are not concurrently writable |
| `FaultInjector.isEnabled` (`Core/FaultInjector.swift`) | Static flag read from arbitrary threads in tests; all reads/writes are funneled through the static `NSLock`. | keep |
| `CrossProcessConcurrencyTests.isoFormatter` | `ISO8601DateFormatter` is not `Sendable`; the shared instance is read-only after configuration. | keep (test-only) |

The 3 promotions above are the only code changes; no concurrency model,
isolation boundary, or lock discipline was altered.

## Known cost of the ScanScheduler split

The `ScanScheduler` class is now spread over `Core/ScanScheduler.swift` plus five
extension files, so members that are written from another file can no longer stay
`private`. 108 of its 140 `private`/`fileprivate` declarations became
module-`internal`, and eight `@Published` publishers lost `private(set)`:
`sharedSnapshotSyncFailureMessage`, `scanLocationConfiguration`,
`activityEvents`, `ignoredRepositories`, `retryingRepositoryIDs`,
`lastScanMetrics`, `currentProgress`, and `config`. Only `ScanScheduler+*`
extensions write them today; every other module file only reads them. If that
write surface should be closed again, add internal mutators inside the class and
restore `private(set)` — do not "fix" it by reverting the split.

## Rules for future changes

1. A new `@unchecked Sendable` needs a comment on the declaration naming its
   protection, or an entry in this file. Prefer a compiler-checked `Sendable`
   whenever all stored properties are immutable `Sendable` values.
2. Adding a mutable stored property to a type listed here invalidates the audit;
   re-review the row and the protection.
3. `nonisolated(unsafe)` is reserved for `deinit`-time cleanup of observer
   tokens and for test-only statics; do not use it to silence actor-isolation
   errors on real state.
