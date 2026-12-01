# Changelog

本文件记录 DevPulse 的显著变更。格式参考 [Keep a Changelog](https://keepachangelog.com/)，
条目按实际提交归纳，并引用提交短 SHA 便于追溯。

仓库目前**没有发布 tag**，也没有已发布的构建产物，因此不划分版本号和发布日期：
全部内容都归在 `Unreleased` 下。`DevPulseNative/project.yml` 中的
`MARKETING_VERSION` 是构建元数据，不代表一次发布。

## Unreleased

### Added — 产品能力

- 原生 macOS SwiftUI 应用与 WidgetKit 扩展 MVP，仅读取本地 Git 元数据（`a07a524`）。
- 只读仓库发现、批量 `git status` 扫描、慢仓库跟踪与扫描调度。
- App Group 快照在应用与 Widget 之间共享，并带版本化头、原子写入与恢复路径。
- 应用内 WidgetKit 诊断、共享快照路径与新鲜度检查（`3a4e6d0`）。
- Widget 数据可信状态栏及其修复动作（`f12f2be`、`21db323`）。
- Widget 信息密度与视图调整（`f045679`、`ada4108`）。
- 快照存储刷新过程的可观测信息（`63a1e29`）。
- 版本化仓库历史、有界存储、可解释的健康引擎与趋势 UI（`af6e99c`）。
- 工作区系统：多仓库聚合、自动分组建议与迁移（`0f39668`）。
- 待收尾事项（Processing Center）：12 条规则、生命周期状态机、通知策略与 Widget 摘要（`5637c01`）。
- 变更影响分析、依赖推断与发布就绪引擎（`984143f`）。
- 可靠性实验室：基准、故障注入与回归门禁（`bc7e255`）。
- 本地备份 / 恢复 / 迁移，含隐私过滤与保留策略（`f1fa7a1`）。
- 陈旧仓库恢复与清理生命周期（`eab8c28`）。
- 统一的数据新鲜度可观测（`ed31533`）。
- 扫描数据一致性校验与跨进程 revision guard（`9c50845`）。
- 今日开发摘要（`1372ec7`），项目健康概览与综合评分（`44c254c`、`aa436d4`）。
- 仓库收藏与排序（`1164eed`）。
- 首次启动空状态引导（`85a7bad`）、仓库下一步动作提示（`a7f31b0`）。
- 开机自动启动开关（`729498c`）。

### Changed — 行为与体验调整

- 原生单线收敛，Electron 原型退出主线（`e54606d`），并以 `0b36885` 准备公开的源码形态发布。
- Overview 信息层级重构（`4217561`）；六区域体验深度优化，统一活动时间口径、清理重复派生（`19f0c89`）。
- 今日摘要的未扫描状态不再误导，趋势标签去掉双重负号，Widget 摘要条单位统一（`713de83`）。
- 「最近变化」注意力计数只统计未解除事件；显示链路降级语义统一（`f606763`）。
- 待收尾事项集中入口（`97f15fb`）；工作区详情展示成员待收尾事项（`af66330`）。
- 多项目共用的签名安装脚本（`8d2d409`）。
- 应用形态改为带 Dock 图标的普通窗口应用：移除 `MenuBarExtra`、`LSUIElement` 与自建 `NSWindow`，窗口重开经 `applicationShouldHandleReopen` 继续触发 `.windowReopened` 生命周期刷新，测试宿主保持 accessory 激活策略（`73ca8dd`，PR #9）。

### Fixed

- 跨进程共享快照 revision 保持一致（`13de722`）。
- 待收尾事项历史匹配确定性（`17c171c`），规则停止匹配后仍能正确解除（`efc8b0b`）。
- 快照恢复屏障：仅当 payload 到达 fsync 后才跳过目录屏障（`582a026`）。
- 单次遍历快照头时保持严格版本类型（`bdcdced`）。
- canonical 时间戳快路径强制 ±14:00 时区上界（`a17ba9e`）；健康评估在时间戳遍历前采样时钟（`ac9aced`）。
- 扫描与恢复状态文案澄清（`b492b14`）。
- 无 Apple 账号时也能完成签名本地安装（`11b496b`）。
- 扫描、存储、备份与生命周期加固；重新签名时保留 App Group（`ca322f3`）。
- Widget 把降级扫描渲染为「部分待确认」而非过期（`17a87c5`）。
- 扫描重复磁盘检查与跳过批次的数据丢失（`08ef4b9`）；后台节奏受快照新鲜度约束（`02572f0`）。
- Widget 快照同步加固并移除死代码（`7c64f86`）。

### Performance

仓库共有 39 个 `perf:` 提交，覆盖刷新、扫描、派生与快照链路。代表性改动：

- 降低刷新路径与快照持久化开销（`d855b75`）；扫描根书签有界并发解析（`edb3814`）。
- 复用已记录的历史档案，避免重复加载（`6ce1959`）；进程级扫描位置常量只捕获一次（`af05b9a`）。
- Git 子进程等待移出 Swift 协作线程池（`f74d5ce`）；Git 命令管道在共享队列上排空（`66d8c57`）。
- 扫描根解析合并与内置检查精简（`346cba6`）；待收尾仓库刷新一次有序排空（`e992718`）。
- 标签页状态保留与隐藏页面更新抑制（`9339997`）；活动时间线派生范围收敛（`08f33ba`）。
- 时间戳解析与格式化不再重建 formatter（`5706d29`）；仓库身份摘要编码避免逐字节格式化（`9ca8173`）。

每轮改动的基线、复现命令、原始数据与结论见 [docs/README.md](docs/README.md) 的性能分组。

### Documentation, CI 与开发工具

- 新增文档索引 [docs/README.md](docs/README.md)。
- 新增 macOS CI 工作流：`xcodegen generate`（含工程漂移门禁）+ `./scripts/verify.sh final`（完整测试）+ Widget 接线检查 + 构建配置与活动时间线检查，全程 unsigned，无需签名证书。
- 测试与真实 App Group 隔离：`test` / `final` 使用一次性容器与偏好域（`e221536`，见 [docs/test-signing-modes.md](docs/test-signing-modes.md)）。
- `verify.sh` 支持可选的签名测试环境（`3775025`、`42ff685`）。
- `verify.sh` 增加可移植 `timeout` 降级，恢复最小 PATH 环境的构建入口（`ab4fcca`），并补回执行位（`4c5c6b7`）。
- 增量刷新基线（`3505e39`）、`main` 测试失败基线（`5663297`）、端到端验收核验（`e6f9457`）等性能与验收文档。
- 清理与仓库无关的 Agent 维护记录和项目指引（`d3d4dec`、`4a58cfa`、`e295cdf`）。
- 移除与本项目无关的 `.env.example`，并说明运行本项目无需 `.env` 凭据（仅测试隔离用的 `DEVPULSE_APP_GROUP_*` 覆盖变量，见 [docs/test-signing-modes.md](docs/test-signing-modes.md)）。

### 工程化整改（PR #9–#17）

本轮只调整工程质量、文件组织与文案承载方式；扫描、快照、规则与 Widget 数据语义不变。

- 格式化基线：新增 `.swift-format` 与 `scripts/format.sh`，对全部 Swift 源码执行一次格式化，并把 `format --check` 接入 `verify.sh final`（CI 随之校验）；同时删除从未生效的 SwiftLint 构建阶段（`3b292a5`、`33412b4`，PR #9）。规则与工具版本约束见 [docs/formatting.md](docs/formatting.md)。
- 并发审计：逐条复核 44 处 `@unchecked Sendable`（生产 29、测试 14、文档注释 1）与 15 处 `nonisolated(unsafe)`，将 3 个无可变状态的类型提升为普通 `Sendable`，其余保留并写明同步保护，结论见 [docs/concurrency-sendability-audit.md](docs/concurrency-sendability-audit.md)（`f4f033e`，PR #9）。
- 测试执行方式：实测并行 worker 共享同一隔离容器与偏好域会互相踩（约 2.5 倍加速但成组失败），因此保持串行，并把实测数据与约束写入 [docs/test-signing-modes.md](docs/test-signing-modes.md)（`ab37fa4`，PR #9）。
- 结构拆分（纯结构、不改行为）：`Core/Models.swift` → 10 个文件（`f6ab56b`）；`ScanScheduler` 卫星类型 → 5 个文件、类本体 → 6 个文件（`033ed1c`、`627d0c6`）；`UnifiedLifecycleSystem` → 7 个文件（`56b1d1b`）；活动时间线校验脚本同步指向拆分后的 Models 文件（`96575f3`），均在 PR #9。`Widget/DevPulseWidget.swift` → 6 个单一职责文件（`840e4f4`，PR #10）；`App/SettingsView.swift` → `App/Settings/` 下 6 个文件，并修正 tab 基准脚本按 basename 解析页面（`3a17c56`、`6594c53`，PR #11）。
- 本地化基础设施：新增 `DevPulseNative/Resources/Localizable.xcstrings`（`sourceLanguage` 为 `en`，`zh-Hans` 为第二语言）、`scripts/localize.sh`（catalog 结构、工程接线、中文裸字面量棘轮三道门禁，并修补 XcodeGen 未传播的 `knownRegions`）、catalog 完整性测试与 [docs/localization.md](docs/localization.md)，同时登记进 [docs/README.md](docs/README.md)（`2ab4788`，PR #12）。
- 文案迁移：设置页（`ee941c0`，PR #13）、Workspace / Impact / Backup（`c4e69fd`，PR #14）、仓库 / 待收尾 / 今日摘要 / 时间线（`17698d9`，PR #15）、壳层标签页 / 诊断面板 / Widget 文案（`c3276b9`、`f9f177f`，PR #16）迁入 catalog；现有中文按 [docs/localization.md](docs/localization.md) 的逐字保留原则进入 `zh-Hans`，原英文视图补齐中文。
- 无障碍：为 Workspace / Impact / Backup、仓库、待收尾 / 时间线 / 扫描状态 / 设置，以及 Widget 行与指标补 VoiceOver 标签（`02159bb`、`75f84bf`、`b259478`、`486da29`、`c62c32a`，PR #17）。

## 历史（按提交分组）

仓库历史包含两个阶段，本文件不改写它们，只按阶段分组便于查阅：

### 原生之前的 Electron 原型（已不在主线）

- 初始仓库建立与密钥扫描钩子（`994f13c`、`cad0abd`）。
- Electron 悬浮窗 Widget 原型、活动时间线与界面迭代（`d487f73`、`882dc9c`、`d9ec146`）。
- 原生单线收敛后，`src/` 原型已退出仓库（`e54606d`）。

### 原生主线之后

按「Added / Changed / Fixed / Performance」分组见上方 `Unreleased` 各节。
