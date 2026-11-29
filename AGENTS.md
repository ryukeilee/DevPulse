# Repository Guidelines

## Current Scope
DevPulse is a local-first native macOS app with a WidgetKit extension. The entire product lives in `DevPulseNative/`. There is no Electron app, no backend, no cloud sync, no GitHub API integration, no AI integration, and no Git write path.

GitHub remote: `origin https://github.com/ryukeilee/DevPulse.git`

Preserve these boundaries unless the task explicitly changes product scope:
- 仅只读扫描本地 Git 元数据：`git status --porcelain=v2 --branch`、`git log -1`，以及发现关联 worktree 时的 `git worktree list --porcelain -z`
- show changed file basenames only; do not expose full paths unnecessarily
- do not read repository file contents unless the task requires it
- do not add network or cloud access implicitly

## Project Initialization

原生应用使用 Xcode 工程；仓库没有 `package.json` 或 Node 依赖安装步骤，不要运行 `npm install`。产品不需要 `.env` 凭据，不要要求复制或填入密钥。

只有任务明确授权配置本地 Git hooks 时，才执行 `git config core.hooksPath .githooks`；正常文档核对无需更改 Git 配置。

## Repository Layout

```
.
├── .agent/                   # 本地维护记录归档（非构建依赖）
├── .claude/worktrees/        # Claude worktree sessions
├── .githooks/
│   ├── pre-commit            # runs scripts/secret-scan.sh staged
│   └── pre-push              # runs scripts/secret-scan.sh tracked
├── DevPulseNative/           # ⬅ primary product (see DevPulseNative/AGENTS.md)
│   ├── App/                  # SwiftUI views (DevPulseApp, ContentView, settings, diagnostics, etc.)
│   ├── Core/                 # scanning, models, readiness, risk, activity, snapshots, backup
│   │   └── Backup/           # backup/restore engine, migration, privacy filter, retention
│   ├── Utilities/            # ProcessRunner, DateFormatting
│   ├── Widget/               # WidgetKit extension (DevPulseWidget.swift, entitlements, plist)
│   ├── DevPulseNativeTests/  # Swift Testing 测试；文件清单以当前目录为准
│   ├── Assets.xcassets/      # app icon
│   ├── project.yml           # XcodeGen declarative project spec
│   └── AGENTS.md             # detailed native-app agent guidelines
├── scripts/
│   ├── verify.sh                    # unified build/test/acceptance script
│   ├── format.sh                    # Swift formatting entry point (format / --check / --version)
│   ├── install-and-self-check.sh    # signed install + runtime self-check
│   ├── verify-install-upgrade.sh    # upgrade integrity verification
│   ├── verify-upgrade.sh            # upgrade path verification
│   ├── verify-build-consistency.sh  # build config consistency checks
│   ├── verify-widgetkit.sh          # WidgetKit wiring verification
│   ├── verify-activity-timeline.sh  # activity timeline logic check
│   ├── benchmark-workspace-aggregation.sh  # workspace aggregation A/B performance + output equivalence
│   ├── benchmark-repository-list-query.sh  # repository list filter/sort A/B performance + output equivalence
│   ├── secret-scan.sh               # secrets scanning (staged/tracked)
│   ├── generate-icon.mjs            # app icon generation
│   ├── build-and-install.sh         # 通用多项目签名安装脚本（DevPulse/TinyBuddy 等）
│   └── build-and-install.sh.disabled  # replaced by install-and-self-check.sh
├── .github/
│   └── workflows/ci.yml       # macOS CI: xcodegen generate (drift gate) + verify.sh final/widgetkit + config & timeline checks, unsigned
├── docs/
│   ├── README.md              # documentation index (acceptance, perf baselines, evidence)
│   └── widgetkit-troubleshooting.md
├── CHANGELOG.md
├── CLAUDE.md
├── AGENTS.md
├── README.md
├── SECURITY.md
└── .gitignore
```

Do not commit DerivedData, build products, installed app bundles, or Xcode user state.

## Maintenance Loop

维护按 Observe → Evidence → Decide → Execute → Verify → Record 进行。当前 `.agent/` 中没有 `loop.md`、`rules.md`、`memory.md` 或 `history.md`，不要把读取这些不存在的文件作为前置步骤。本文件及 `DevPulseNative/AGENTS.md` 的边界规则优先。

## Core files (DevPulseNative/Core/)

### Scanning & Discovery

| File | Purpose |
|------|---------|
| `GitRepositoryScanner.swift` | actor-based repo discovery + batched git-status read + slow-repo tracking |
| `GitStatusParser.swift` | 解析 porcelain v2 分支/状态与最新提交元数据，同时兼容 short 状态格式 |
| `GitCommitLogParser.swift` | parse `git log` output for recent commits |
| `ScanLocationProvider.swift` | scan root resolution |
| `ExcludedDirectoryRules.swift` | directory exclusion rules |
| `ScanScheduler.swift` | timer-based scan scheduling; manages pending item lifecycle |

### Models & Persistence

| File | Purpose |
|------|---------|
| `Models.swift` | RepositorySnapshot, RiskLevel, AppGroupData, WidgetRepositoryEntry, ScanSummary |
| `AppGroupStore.swift` | read/write AppGroupData to shared container (JSON-based) |
| `SharedSnapshotStore.swift` | atomic snapshot persistence for app + Widget sharing |
| `PendingItem.swift` | pending item model, severity/lifecycle enums, notification strategy, widget summary |
| `PendingItemStore.swift` | atomic persistence for pending items, user action management, schema migration |
| `PendingItemNotificationStore.swift` | notification state persistence, cooldown tracking |
| `PendingItemEvaluator.swift` | 12-rule engine for repository and workspace anomaly detection |
| `RepositoryHistoryEntry.swift` | repository history entry model |
| `RepositoryHistoryStore.swift` | repository history persistence |

### Readiness & Risk

| File | Purpose |
|------|---------|
| `CommitReadinessEngine.swift` | rules-based readiness assessment |
| `CommitReadinessBadge.swift` | badge rendering logic for readiness |
| `ReleaseReadinessEngine.swift` | release readiness assessment |
| `RiskHintEngine.swift` | flag risky changes |
| `RepositoryHealthEngine.swift` | repository health analysis |
| `RepositoryHealthOverview.swift` | repository health overview + composite score derivation |
| `RegressionGate.swift` | regression detection |

### Activity & Events

| File | Purpose |
|------|---------|
| `ActivityEvent.swift` | activity event model and derivation |
| `DailyDevelopmentSummary.swift` | today development summary derivation from activity events |
| `RepositorySorter.swift` | sort repos by recency, dirtiness, branch |

### Refresh & Lifecycle

| File | Purpose |
|------|---------|
| `RefreshEngine.swift` | orchestrates full refresh pipeline (discovery → scan → analysis → persistence → widget sync) |
| `RefreshObservation.swift` | refresh observation helpers |
| `RefreshStage.swift` | refresh stage enum and timing |
| `UnifiedLifecycleSystem.swift` | unified lifecycle management (app → widget coordination) |
| `StartupDiagnostics.swift` | startup diagnostic checks |
| `BaselineManager.swift` | performance baseline management |
| `PerformanceBaseline.swift` | performance baseline data model |

### Impact Analysis

| File | Purpose |
|------|---------|
| `ChangeImpactEngine.swift` | change impact analysis engine |
| `ChangeImpactModels.swift` | change impact data models |
| `ChangeImpactStore.swift` | change impact persistence |
| `ChangeImpactDiagnostics.swift` | change impact diagnostic reporting |
| `ImpactPropagationEngine.swift` | impact propagation graph analysis |
| `DependencyInferenceEngine.swift` | dependency inference from file structure |
| `FileCategoryClassifier.swift` | file type classification |

### Backup & Restore

| File | Purpose |
|------|---------|
| `Backup/BackupManager.swift` | backup orchestration |
| `Backup/BackupModels.swift` | backup data models |
| `Backup/BackupMigrationEngine.swift` | backup schema migration |
| `Backup/BackupMergeResolver.swift` | merge conflict resolution for backups |
| `Backup/BackupPrivacyFilter.swift` | privacy filter for exported backups |
| `Backup/BackupRetentionPolicy.swift` | retention policy enforcement |
| `Backup/BackupScheduler.swift` | scheduled backup triggers |
| `Backup/RestoreManager.swift` | restore orchestration |

### Diagnostics & Tooling

| File | Purpose |
|------|---------|
| `DiagnosticReport.swift` | structured diagnostic report generation |
| `DiagnosticMigration.swift` | diagnostic data migration |
| `FaultInjector.swift` | fault injection for resilience testing |
| `BenchmarkSuite.swift` | benchmark suite for performance regression |
| `ScenarioGenerator.swift` | scenario generation for integration tests |
| `AnalysisCache.swift` | analysis result caching |
| `AnalysisPipeline.swift` | analysis pipeline orchestration |

### Workspace

| File | Purpose |
|------|---------|
| `WorkspaceModel.swift` | workspace data model |
| `WorkspaceAggregationEngine.swift` | aggregate repos into workspaces |
| `WorkspaceAutoSuggestEngine.swift` | auto-suggest workspace groupings |
| `WorkspaceMigration.swift` | workspace data migration |

### Misc

| File | Purpose |
|------|---------|
| `LaunchAtLoginController.swift` | ServiceManagement-based launch-at-login |

## Test files (DevPulseNative/DevPulseNativeTests/)

| File | Coverage |
|------|----------|
| `ActivityEventTests.swift` | activity event derivation |
| `AnalysisCacheTests.swift` | analysis cache behavior |
| `BackupEngineTests.swift` | backup/restore engine |
| `BuildConfigConsistencyTests.swift` | build config consistency |
| `ChangeImpactDataModelTests.swift` | change impact data models |
| `CommitReadinessEngineTests.swift` | readiness rules |
| `CrossProcessConcurrencyTests.swift` | cross-process concurrency safety |
| `CrossProcessPipelineTests.swift` | cross-process pipeline integrity |
| `DailyDevelopmentSummaryTests.swift` | today development summary derivation |
| `DataFreshnessStateTests.swift` | data freshness state management |
| `FileCategoryClassifierTests.swift` | file classification |
| `ImpactPropagationEngineTests.swift` | impact propagation |
| `LaunchAtLoginControllerTests.swift` | login item registration |
| `LifecycleIntegrationTests.swift` | lifecycle integration |
| `LifecyclePerformanceTests.swift` | lifecycle performance |
| `LifecycleSleepWakeTests.swift` | sleep/wake cycle handling |
| `LifecycleSystemTests.swift` | lifecycle system scenarios |
| `PendingItemStaleLifecycleTests.swift` | pending item staleness lifecycle |
| `PersistenceRecoveryTests.swift` | persistence corruption recovery |
| `RefreshCompletionTests.swift` | refresh completion handling |
| `RefreshEngineIntegrationTests.swift` | refresh engine integration |
| `ReleaseReadinessEngineTests.swift` | release readiness rules |
| `ReliabilityLabTests.swift` | reliability stress tests |
| `RepositoryActivityConsistencyTests.swift` | repository activity timestamp consistency across health/list/widget derivation |
| `RepositoryDiscoveryExperienceTests.swift` | discovery flow |
| `RepositoryHistoryStoreTests.swift` | repository history persistence |
| `RepositoryHealthOverviewTests.swift` | repository health overview scoring |
| `ScanConcurrencyTests.swift` | scan concurrency |
| `ScanConfigSanitizationTests.swift` | scan config value sanitization/clamping |
| `ScanDataConsistencyTests.swift` | scan data consistency |
| `ScannerTimeoutErrorTests.swift` | timeout continuation double-resume safety |
| `ScanPerformanceTests.swift` | scanning performance |
| `SharedSnapshotStoreTests.swift` | snapshot persistence |
| `SnapshotStoreRecoveryTests.swift` | snapshot store recovery |
| `WidgetDegradedRenderingTests.swift` | widget degraded state rendering |
| `WidgetLifecycleScenariosTests.swift` | widget lifecycle scenarios |
| `WorkspaceModelTests.swift` | workspace model |

## Build and Verification

Run commands from the repository root unless stated otherwise.

### Unified verification script (recommended)

`./scripts/verify.sh` orchestrates the entire build/test workflow with a single
shared DerivedData cache, avoiding redundant compilation:

```sh
# Build once (compile app + test bundle)
./scripts/verify.sh build

# Run targeted tests (no recompilation — uses pre-built bundle)
./scripts/verify.sh test DevPulseTests/ActivityEventTests
./scripts/verify.sh test DevPulseTests/CommitReadinessEngineTests
./scripts/verify.sh test DevPulseTests/SharedSnapshotStoreTests

# Full acceptance gate: build + full test suite
./scripts/verify.sh final

# WidgetKit wiring check
./scripts/verify.sh widgetkit

# Swift formatting check (rewrites in place without --check)
./scripts/verify.sh format --check

# Activity timeline logic check
./scripts/verify-activity-timeline.sh
```

The script uses `build-for-testing` (compile once) and `test-without-building`
(reuse pre-built bundle) internally, so test iterations after the initial build
skip recompilation entirely.

Override defaults via environment:

```sh
DERIVED_DATA_PATH=/tmp/devpulse-custom BUILD_TIMEOUT=600 ./scripts/verify.sh final
```

### Formatting

Swift sources are formatted with `swift-format` (shipped with Xcode) using the
checked-in `.swift-format` configuration. `scripts/format.sh` is the only
supported entry point; `scripts/verify.sh format --check` delegates to it.

```sh
./scripts/format.sh                 # rewrite sources in place
./scripts/format.sh --check         # validate only (exit 1 on drift)
./scripts/verify.sh format          # same as --check; never rewrites
./scripts/format.sh --version       # print tool + pinned version and file count
```

The script pins both the `swift-format` version string and the Xcode build
string that produced the committed formatting. `swift-format --version` prints
`main` for every Apple release, so the Xcode build (`PINNED_XCODE_BUILD_VERSION`)
is the falsifiable half. A mismatching toolchain prints a loud warning;
`DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1` turns it into a hard failure (what CI
runs), and `format` refuses to rewrite sources with an unpinned tool unless
`DEVPULSE_SWIFT_FORMAT_ALLOW_VERSION_MISMATCH=1` is set. The real fail-closed
guard is `--check` itself, which diffs every formatted file against the tree.
See `docs/formatting.md` for the version-coupling rules.

### Raw xcodebuild commands (for CI or advanced workflows)

优先使用 `verify.sh test/final`：脚本通过 `TEST_RUNNER_DEVPULSE_APP_GROUP_CONTAINER_PATH` 和 `TEST_RUNNER_DEVPULSE_APP_GROUP_DEFAULTS_SUITE` 将测试隔离到一次性容器与偏好域，不读写用户真实 App Group。裸 `xcodebuild` 测试不自动提供此隔离，执行下方测试命令前必须设置同等隔离，详见 `docs/test-signing-modes.md`。

`DEVPULSE_SIGNING_MODE=auto` 默认仅在本机存在同时匹配 app/widget 的 profile 时签名，否则无签名；可显式指定 `unsigned`。并行验证应使用各自独立的 `DERIVED_DATA_PATH`，单次构建与测试则复用同一路径。

Build and test **share the same DerivedData** so incremental compilation is preserved:

```sh
# Build native app (no signing)
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-/tmp/devpulse-build}"
xcodebuild -project DevPulseNative/DevPulseNative.xcodeproj \
  -scheme DevPulse -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  build-for-testing

# Run targeted tests (reuses the build above — no recompilation)
xcodebuild -project DevPulseNative/DevPulseNative.xcodeproj \
  -scheme DevPulse -configuration Debug \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -destination 'platform=macOS' \
  -only-testing:DevPulseTests/ActivityEventTests \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  test-without-building

# Run full test suite
xcodebuild -project DevPulseNative/DevPulseNative.xcodeproj \
  -scheme DevPulse -configuration Debug \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  test-without-building

# Widget wiring check
DERIVED_DATA_PATH="$DERIVED_DATA_PATH" ./scripts/verify-widgetkit.sh

# Activity timeline logic check
./scripts/verify-activity-timeline.sh

# Signed local install + runtime self-check (requires signing identity).
# When the build embeds DevPulseTests.xctest, the script re-signs after
# removing it; the re-sign must pass --entitlements so the App Group
# capability is preserved (a bare `--generate-entitlement-der` drops it,
# which makes UserDefaults(suiteName:) fall back to ~/Library/Preferences).
./scripts/install-and-self-check.sh
```

### Targeted testing

After modifying source code, run the narrowest affected test class first.
`verify.sh test <TestClass>` 使用 `test-without-building`，不会重新编译；每次修改源码、测试或构建配置后必须先重新运行 `verify.sh build`，否则验证的是旧测试产物。

| Source area | Targeted test class |
|---|---|
| `Core/ActivityEvent.swift` | `DevPulseTests/ActivityEventTests` |
| `Core/AnalysisCache.swift` | `DevPulseTests/AnalysisCacheTests` |
| `Core/Backup/*.swift` | `DevPulseTests/BackupEngineTests` |
| `Core/ChangeImpact*.swift` | `DevPulseTests/ChangeImpactDataModelTests` |
| `Core/CommitReadinessEngine.swift` | `DevPulseTests/CommitReadinessEngineTests` |
| `Core/DailyDevelopmentSummary.swift` | `DevPulseTests/DailyDevelopmentSummaryTests` |
| `Core/FileCategoryClassifier.swift` | `DevPulseTests/FileCategoryClassifierTests` |
| `Core/ImpactPropagationEngine.swift` | `DevPulseTests/ImpactPropagationEngineTests` |
| `Core/LaunchAtLoginController.swift` | `DevPulseTests/LaunchAtLoginControllerTests` |
| `Core/Models.swift` | `DevPulseTests/SharedSnapshotStoreTests`, `DevPulseTests/ActivityEventTests`, `DevPulseTests/RepositoryActivityConsistencyTests` |
| `Core/PendingItem*.swift` | `DevPulseTests/PendingItemStaleLifecycleTests` |
| `Core/RefreshEngine.swift` | `DevPulseTests/RefreshEngineIntegrationTests`, `DevPulseTests/RefreshCompletionTests` |
| `Core/ReleaseReadinessEngine.swift` | `DevPulseTests/ReleaseReadinessEngineTests` |
| `Core/RepositoryHistoryStore.swift` | `DevPulseTests/RepositoryHistoryStoreTests` |
| `Core/RepositoryHealthOverview.swift` | `DevPulseTests/RepositoryHealthOverviewTests`, `DevPulseTests/RepositoryActivityConsistencyTests` |
| `Core/RepositorySorter.swift` | `DevPulseTests/CommitReadinessEngineTests` (favorites/sorting) |
| `Core/ScanScheduler.swift` | `DevPulseTests/CommitReadinessEngineTests`, `DevPulseTests/DataFreshnessStateTests` |
| `Core/SharedSnapshotStore.swift` | `DevPulseTests/SharedSnapshotStoreTests`, `DevPulseTests/SnapshotStoreRecoveryTests` |
| `Core/UnifiedLifecycleSystem.swift` | `DevPulseTests/LifecycleIntegrationTests`, `DevPulseTests/LifecycleSystemTests`, `DevPulseTests/LifecycleSleepWakeTests` |
| `Core/Workspace*.swift` | `DevPulseTests/WorkspaceModelTests` |
| repository discovery | `DevPulseTests/RepositoryDiscoveryExperienceTests` |
| scanning / concurrency | `DevPulseTests/ScanPerformanceTests`, `DevPulseTests/ScanConcurrencyTests`, `DevPulseTests/ScanConfigSanitizationTests`, `DevPulseTests/ScannerTimeoutErrorTests` |
| data consistency | `DevPulseTests/ScanDataConsistencyTests`, `DevPulseTests/DataFreshnessStateTests` |
| Widget extension | `DevPulseTests/WidgetDegradedRenderingTests`, `DevPulseTests/WidgetLifecycleScenariosTests` |
| Lifecycle / sleep-wake | `DevPulseTests/LifecycleIntegrationTests`, `DevPulseTests/LifecycleSystemTests`, `DevPulseTests/LifecycleSleepWakeTests` |
| Build config consistency | `DevPulseTests/BuildConfigConsistencyTests` |
| cross-process | `DevPulseTests/CrossProcessConcurrencyTests`, `DevPulseTests/CrossProcessPipelineTests` |
| persistence recovery | `DevPulseTests/PersistenceRecoveryTests`, `DevPulseTests/SnapshotStoreRecoveryTests` |
| performance | `DevPulseTests/ScanPerformanceTests`, `DevPulseTests/LifecyclePerformanceTests` |
| reliability | `DevPulseTests/ReliabilityLabTests` |

### Timeouts and failure logs

- `verify.sh` 默认配置构建 300 秒、测试 600 秒（`BUILD_TIMEOUT` / `TEST_TIMEOUT`）；只有 PATH 中存在 `timeout` 时才强制计时，否则脚本明确提示无超时运行。
- Build and test logs are captured to temporary files; on failure, the last
  120–200 lines are printed and the full log path is reported.
- Raw `xcodebuild` commands should be wrapped with `timeout` in CI:

```sh
timeout 300 xcodebuild … build-for-testing
timeout 600 xcodebuild … test-without-building
```

## 验证策略

- 构建与测试必须复用同一个 DerivedData 路径，避免重复编译。
- 修改后优先运行受影响的定向测试，不得每次都直接运行完整测试套件。
- 最终验收阶段才运行一次完整测试。
- 优先使用 `build-for-testing` 配合 `test-without-building`，避免测试阶段重新构建。
- 测试超时时必须保留失败日志，并判断是测试卡死、模拟器问题还是单纯耗时过长。
- 不得仅通过延长超时时间掩盖重复编译或测试进程不退出的问题。
- 提交前运行 `./scripts/format.sh --check`；不要手工调整缩进或用其它格式化工具覆盖 `swift-format` 的结果。

## Project Configuration

- app scheme: `DevPulse`
- app bundle id: `local.devpulse.app`
- widget bundle id: `local.devpulse.app.widget`
- shared App Group: `group.local.devpulse`
- test target bundle id: `local.devpulse.DevPulseTests`
- deployment target: macOS 14.0
- Swift: 6
- marketing version: 0.2.0

Changes affecting bundle IDs, entitlements, `Info.plist`, widget embedding, App Group wiring, or shared snapshot format are high-risk and must be verified explicitly.

`project.yml` is the declarative project definition; when changing targets, sources, build settings, or entitlements, update `project.yml` and regenerate with `cd DevPulseNative && xcodegen generate`. 不要手工修改生成的 `.xcodeproj` 数据。`project.yml` 的 `postGenCommand` 会运行 `scripts/ensure-app-groups-capability.sh` 修复 App Group capability，重新生成后需检查该部分差异。

## Change Boundaries

- Make the smallest sufficient change; preserve existing SwiftUI structure, naming, and behavior.
- Keep repository scanning read-only.
- Preserve App Group sharing between app and widget.
- Do not change signing, Team configuration, bundle identifiers, or entitlements as incidental cleanup.
- Never insert personal Team ID, certificate hash, provisioning UUID, or other machine-specific signing values into tracked files.
- Do not introduce broad formatting churn or unrelated file moves.
- Shared snapshot is JSON-based; all read/write goes through `AppGroupStore` / `SharedSnapshotStore`.

## Testing Guidance

Add or update focused coverage in `DevPulseNative/DevPulseNativeTests/` when changing:
- scanning, parsing, concurrency, timeout, or performance
- repository discovery, exclusions, or scan-location handling
- commit readiness, risk hints, sorting, or activity-event derivation
- shared snapshot encoding, atomic persistence, recovery, or diagnostics
- launch-at-login behavior
- **pending item model, state machine, identity stability (cross-refresh/restart/path-change dedup)**
- **pending item evaluator rules (condition detection, escalation/de-escalation, auto-recovery)**
- **pending item store atomicity, schema migration, and corruption recovery**
- **notification strategy (cooldown, severity escalation, suppression, quiet hours)**
- **pending item widget summary aggregation**
- **change impact analysis, dependency inference, and impact propagation**
- **backup/restore engine, migration, and retention**
- **refresh engine pipeline, cross-process coordination, and lifecycle management**
- **analysis cache invalidation and pipeline orchestration**
- **workspace aggregation, auto-suggest, and migration**

Pending item logic (`PendingItem`, `PendingItemEvaluator`, `PendingItemNotificationStrategy`) is pure (no I/O), making it straightforward to validate in CLI tests without App Group or signing. Tests can construct `PendingItemEvaluationContext` directly.

Widget-facing changes to `PendingItemWidgetSummary` must verify both sides: production (`PendingItemWidgetSummary.build`) in Core and consumption (field in `AppGroupData`) in `Widget/`.

If runtime behavior cannot be fully proven in CLI, state what was verified and what remains for manual confirmation.

## Security and Privacy (Blocking Regressions)

- new file-content reads unrelated to explicit user intent
- network, cloud, telemetry, or remote API access added without scope authorization
- Git write operations
- UI or logs disclosing full repository paths where basenames suffice
- committed credentials, signing material, private keys, or machine-specific identifiers
- incidental changes to bundle IDs, App Group entitlements, signing, deployment target, or shared snapshot format

Before commit or release-oriented work, run `./scripts/secret-scan.sh staged`.

## Definition of Done

- The requested behavior is implemented with no material scope expansion.
- The narrowest relevant verifier passes; broaden to build/tests only when risk justifies it.
- The final diff is focused; Git status contains no generated or machine-local artifacts.
- The final report lists only checks actually run and clearly states any unverified runtime behavior, environmental blocker, or required manual confirmation.
