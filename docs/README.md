# 文档索引

本目录归档 DevPulse 的验收说明、故障排查笔记，以及每一轮性能优化的基线、测量方法、原始数据与结论。
索引只列出既有文件，不改动其路径与文件名。

## 验收与测试签名

- [test-signing-modes.md](test-signing-modes.md)：`./scripts/verify.sh` 在 `unsigned` / `signed` 模式下如何把测试进程隔离到一次性容器与偏好域，以及签名不再是测试前提的原因。
- [main-test-baseline.md](main-test-baseline.md)：某一 `main` 提交在指定机器上的既有测试失败集合，用于区分历史失败与性能改动引入的新失败。
- [developer-feedback-cycle.md](developer-feedback-cycle.md)：`verify.sh build` + `test` 复用同一 DerivedData 的日常迭代方式，以及重复定向测试启动的测量。

## 本地化

- [localization.md](localization.md)：字符串目录（`Localizable.xcstrings`）的键命名规范、`zh-Hans` 逐字保留原则、`scripts/localize.sh` 的三道门禁（catalog 结构 / 工程接线 / 中文裸字面量棘轮），以及 App+Widget 951 条与 Core 1153 条文案的后续迁移路径。

## 故障排查

- [widgetkit-troubleshooting.md](widgetkit-troubleshooting.md)：WidgetKit 扩展、App Group 与签名相关的常见本地调试问题，以及 `scripts/verify-widgetkit.sh` 的检查项。

## 性能基线与测量入口

- [incremental-refresh-baseline.md](incremental-refresh-baseline.md)：只测量不改变产品的增量刷新基线入口与可重跑命令。
- [refresh-end-to-end-measurement.md](refresh-end-to-end-measurement.md)：驱动 `ScanScheduler` 与 `RefreshEngine` 的端到端刷新测量设施，补足扫描器级测量的盲点。

## 性能改动评审与实测结论

- [global-refresh-performance.md](global-refresh-performance.md)：增量刷新在给定基线上的瓶颈定位与整体对照结论。
- [incremental-refresh-verification.md](incremental-refresh-verification.md)：增量刷新改动的集成与终局验收核验记录，含各轮次的历史结论与适用范围。
- [next-performance-review.md](next-performance-review.md)：一轮性能优化的收敛范围、已有成果的去重核对与结果。
- [refresh-git-execution-performance.md](refresh-git-execution-performance.md)：刷新阶段 Git 子进程等待移出 Swift 协作线程池的改动与对照。
- [git-command-execution-performance.md](git-command-execution-performance.md)：`ProcessRunner` 输出管道排空方式改为共享队列 `DispatchSourceRead` 的验证。
- [scan-root-resolution-performance.md](scan-root-resolution-performance.md)：扫描目录解析精简、规范路径复用的基线与性能证据。
- [post-scan-derivation-scope.md](post-scan-derivation-scope.md)：扫描后派生链（扫描 → 派生 → 快照 → Widget 投影）共用一份规范路径复用表的改动说明。
- [snapshot-commit-barrier-performance.md](snapshot-commit-barrier-performance.md)：消除共享快照提交尾部一次冗余目录耐久屏障的改动与边界。
- [repository-identity-performance.md](repository-identity-performance.md)：仓库身份 SHA-256 摘要十六进制编码改写带来的派生链收益。
- [repository-list-query-performance.md](repository-list-query-performance.md)：仓库列表排序输入预计算与时间戳解析器复用，含排序语义保持不变的前提。
- [date-formatting-performance.md](date-formatting-performance.md)：`DateFormatting` 复用格式化器、避免每次调用重建的开销分析。
- [tab-performance.md](tab-performance.md)：多标签页切换时的页面更新抑制与渲染开销对照。
- [timeline-performance.md](timeline-performance.md)：扫描结果更新后的活动时间线派生与更新次数对照。

## 功能行为研究

- [scan-directory-feedback.md](scan-directory-feedback.md)：扫描目录添加失败时的即时反馈方案与当时的研究范围。

## 原始测量数据

以下 JSON 是上列性能文档引用的归档结果，用于复核数值；单独阅读意义有限，建议与对应文档一起看。

- [git-refresh-performance-results.json](git-refresh-performance-results.json)：Git 刷新成对测量的原始结果。
- [git-refresh-end-to-end-results.json](git-refresh-end-to-end-results.json)：端到端刷新测量的环境信息与原始结果。
- [refresh-git-execution-results.json](refresh-git-execution-results.json)：刷新阶段 Git 执行改动的成对端到端测量结果。
- [tab-performance-results.json](tab-performance-results.json)：多标签页性能对照的基线数据。
- [tab-performance-latest-results.json](tab-performance-latest-results.json)：多标签页性能对照的最新一次结果。
- [timeline-performance-results.json](timeline-performance-results.json)：活动时间线性能对照的原始结果。
