# 本地化基础设施（S12）

本文件描述 DevPulse 的本地化管道：`DevPulseNative/Resources/Localizable.xcstrings` 的结构、
键命名规范、`zh-Hans` 的处理原则、`scripts/localize.sh` 的门禁语义，以及尚未迁移的
文案（App/Widget 951 条、Core 1153 条）的后续路径。

当前状态：**管道已建，文案迁移按屏幕分批进行**。S13（`l10n-settings`）已把设置页
232 个键（231 条文案 + 1 条占位符拼接键 `%@ · %@`）迁入 catalog；S14
（`l10n-workspace-impact-backup`）把 Workspace / Impact / Backup 三个视图的
171 个新键迁入（另有 8 个键复用既有 catalog 条目），其余视图的文案尚未迁移。
catalog 当前共 406 个键，其中 3 个 `infrastructure.example.*` 脚手架键用于让管道端到端可观测；
它们不被产品代码消费，后续切片也不得依赖。

## 1. 管道组成

| 组成 | 位置 | 作用 |
|---|---|---|
| 字符串目录 | `DevPulseNative/Resources/Localizable.xcstrings` | 唯一 catalog，`sourceLanguage` 为 `en`，`zh-Hans` 为第二语言；同时属于 app 与 widget 两个 target 的资源 |
| 工程声明 | `DevPulseNative/project.yml` | app + widget target 均设 `SWIFT_EMIT_LOC_STRINGS: YES`、`LOCALIZATION_PREFERS_STRING_CATALOGS: YES`，并把 catalog 列入 `sources` |
| 生成期修补 | `scripts/localize.sh regions` | 由 `project.yml` 的 `postGenCommand` 在每次 `xcodegen generate` 后调用，把 catalog 声明的语言写进 `project.pbxproj` 的 `knownRegions` |
| 门禁 | `scripts/localize.sh verify` | catalog 结构、工程接线、中文裸字面量棘轮三道检查 |
| 测试 | `DevPulseNative/DevPulseNativeTests/LocalizationCatalogTests.swift` | 源码级不变量 + 构建产物级事实 |
| 棘轮基线 | `scripts/localize.sh` 内 `LITERAL_BASELINE` | 逐文件的中文裸字面量上限（`App/`、`Widget/`、`Utilities/`） |

> `localize.sh verify` **尚未接入** `scripts/verify.sh` 与 CI（本切片的边界禁止改动这两处的语义），
> 目前是显式调用的独立门禁；S13 开始前应把它接进 CI，否则只能靠人工执行。

### 为什么需要 `regions` 这一步

XcodeGen 2.49 只从 `.lproj` 变体组推断区域，不会读取 `.xcstrings` 内声明的语言
（yonaskolb/XcodeGen#1421）。不做修补时 `knownRegions` 只有 `Base, en`，
工程层面等于「没有中文这个本地化」。`regions` 在每次生成后按 catalog 内容重写该列表，
与既有的 `scripts/ensure-app-groups-capability.sh` 属于同一类「生成后再修正」的机制。
实测该修补幂等：连续两次 `xcodegen generate` 的 `project.pbxproj` 完全一致。

### `xcodebuild -exportLocalizations` 的两个实测行为

1. **它会回写源 catalog。** 导出过程会「Extracting strings from code」，把源码里的
   可本地化字符串同步进 `Localizable.xcstrings`（`extractionState: extracted`、
   `state: new`、无 `zh-Hans`）。在干净基线上实测：316 个键（3 个脚手架键 + 313 条
   提取项）。这是一把双刃剑——它给出了后续切片的待迁移清单，但**导出后工作树是脏的**，
   必须显式翻译或丢弃这些提取项，再重新跑 `localize.sh verify`。
2. **它默认只导出开发语言。** Xcode 27（`27A9275`）下不加参数只产出 `en.xcloc`；
   要拿到中文需要显式指定语言：

```sh
xcodebuild -exportLocalizations -project DevPulseNative/DevPulseNative.xcodeproj \
  -scheme DevPulse -localizationPath /tmp/devpulse-loc \
  -exportLanguage en -exportLanguage zh-Hans
```

此时 `/tmp/devpulse-loc/{en,zh-Hans}.xcloc` 都会生成，`zh-Hans.xliff` 里
`infrastructure.example.*` 三条 `trans-unit` 的 `state` 为 `translated`，说明 catalog
的 `zh-Hans` 被正确读取。若只想看源语言，忽略 `-exportLanguage` 即可。

## 2. 键命名规范

- **键就是英文展示文案**（`sourceLanguage: en`），不另造抽象标识符：
  `"Rescan Now"`、`"Search repositories…"`。这样 Xcode 的提取结果和手写键天然一致，
  纯英文视图迁移时不需要二次改名。
- 需要上下文或占位符说明时用 `comment` 字段，不要把上下文塞进键里。
- 占位符沿用现有来源字符串的写法（`%@`、`%lld`），**保持代码产生的普通顺序**：
  SwiftUI 运行期查表的键就是 `LocalizedStringKey` 里那个顺序形式的串（`Mirror` 可直接读出
  `key=%@ · %lld repositories`），`String(localized:)` 同理。因此**不要**把键改写成
  `%1$@`、`%2$lld` 这种位置化形式：`xcodebuild -exportLocalizations` 会为尚未入库的
  字符串产出位置化形式（导出器行为），那**不是**运行期键；照抄进 catalog 会让该条在
  `zh-Hans` 下静默回退成英文。只有在译文需要调换参数顺序时才在**译文**里用位置化占位符，
  且必须把该译文的**全部**占位符一次性改成位置化形式（`%1$@` 与 `%@` 混用是未定义行为，
  即使某个版本恰好能格式化）。
- 只有确实无法用英文文案表达、或需要与被消费代码解耦的场景，才使用点分标识符
  （当前仅 `infrastructure.example.*` 脚手架键属于此类，且显式标注了
  `extractionState: manual`）。
- 同一文案在多处使用应共用同一个键；不要为不同视图复制近似键。

## 3. `zh-Hans` 的处理原则（逐字保留）

- 现有中文**逐字**进入 `zh-Hans`：不机翻、不改措辞、不加删标点、不统一术语，
  也不为了「更自然」重写句子。迁移切片的 diff 只能体现「字符串搬进了 catalog」，
  不能体现「文案变了」。
- 现有英文文案直接作为键，需要补的 `zh-Hans` 是新写的产品文案，必须经产品审阅，
  不能由模型直译后直接入库。
- 每个键的 `zh-Hans` 状态保持 `translated`；`state: new` 视为未翻译，`localize.sh verify`
  与 `LocalizationCatalogTests` 都会失败。
- 复数形式放在 `variations.plural` 下（中文通常只有 `other`），校验脚本与测试都支持该结构。

## 4. 门禁语义

### `./scripts/localize.sh verify`

三段检查，全部通过才退出 0：

1. **catalog**：`sourceLanguage == "en"`、`version == "1.0"`；`strings` 必须是非空对象（空 catalog 会让「每键成对」真空成立）；必须至少声明 `zh-Hans`；JSON 无重复对象键（用
   `object_pairs_hook` 检测，`json.load` 本身会静默去重）；键非空；每个键
   `en`（显式 `localizations.en` 或键本身）与 `zh-Hans` 成对；任何 string unit 不为空、
   无 `state: new`；语言集合只允许 `{en, zh-Hans}`。
2. **config**：`project.yml` 中 app 与 widget 两个 target 都设了那两个开关并把 catalog
   列入 `sources`；生成的 `project.pbxproj` 里两个开关各出现 4 次（2 target × Debug/Release）、
   catalog 被 **2 个 `PBXResourcesBuildPhase` 的 `files` 列表**引用（只数 `PBXBuildFile`
   定义会漏掉「定义还在、但已从资源阶段解绑」的情况）、`knownRegions` 覆盖 catalog 声明的语言。
3. **ratchet**：见下节。

另有 `catalog`、`config`、`ratchet`、`baseline`、`regions` 子命令用于分段排查。

### 中文裸字面量棘轮

`./scripts/localize.sh ratchet` 统计 `DevPulseNative/App/**`、`DevPulseNative/Widget/**` 与
`DevPulseNative/Utilities/**` 中「字符串字面量文本含 CJK」的出现次数。扫描器会跳过行注释、
块注释（含嵌套，插值体内的注释也跳过）、处理 `"""` 多行串、`#"…"#` 原始串与 `\( … )` 插值
（插值里的嵌套字面量单独计数），并解码 `\u{…}` 转义，避免用转义绕过门禁。

基线（`11ff1e39a3a3ee7cb65790b910896b7493916073`，本工具实测）：

| 范围 | 计数 |
|---|---|
| `DevPulseNative/App/**` | 727 |
| `DevPulseNative/Widget/**` | 79 |
| `DevPulseNative/Utilities/**` | 4 |
| 合计 | 810（26 个文件） |

S13 迁移后实测：`App/**` 453、`Widget/**` 79、`Utilities/**` 4，合计 **536（20 个文件）**；
`App/Settings/*` 六个文件全部降到 0，`LITERAL_BASELINE` 已同步收紧。

S14 迁移后实测：`App/**` 232、`Widget/**` 79、`Utilities/**` 4，合计 **315（16 个文件）**；
`App/WorkspaceListView.swift`、`App/WorkspaceDetailView.swift`、`App/ImpactOverviewView.swift`、
`App/BackupManagementView.swift` 四个文件降到 0，`LITERAL_BASELINE` 已同步收紧。
两个 `print()` 调试行（导出成功/失败）也改成了英文，它们不是 UI 文案，因此不产生 catalog 键。

已知限制：由字符串拼接、或多级转义拼出的 CJK 不在扫描范围内（本仓库当前无此写法）。
棘轮只统计汉字（`U+3400`–`U+9FFF` 等区段），**不统计纯标点**：中文顿号、书名号、全角冒号
写进源码不会被门禁拦下，只能靠人工核对。S14 就漏掉了一处列表分隔符（
`joined(separator: "、")`），已改为可本地化分隔符 `String(localized: ", ")`
（catalog 键 `", "`：en 为 `", "`、zh-Hans 逐字保留 `"、"`）。
`Core/` 不在棘轮内，原因见第 6 节。

规则是**棘轮**，不是零容忍：

- 基线里列出的文件不得超过记录的条数；
- 基线里没有的文件不得出现任何一条。

因此本切片不要求把 951 条文案清零（那是 S13–S16 的工作），只保证「不会变多」。
计数下降时脚本只打印 NOTE，提示用 `./scripts/localize.sh baseline` 重新记录；
迁移落地后重跑该命令并把 diff 当作「迁移声明」一起评审。

注意基线是**逐文件**的：文件重命名会被判为「基线条目消失」，需要同步更新基线。

## 5. 后续切片的分摊

两套口径必须分开看，否则数字会互相矛盾：

- **方案口径 951 条**（§4 原文，按可提取字符串统计，含纯英文文案）：S13 306 / S14 248 /
  S15 256 / S16 48+11+79。原文列项合计为 948，与 951 差 3，属方案内部口径不一致；
  本组不修改方案数字，只在此标注。
- **本门禁口径 806 条**（`localize.sh` 的 CJK 字面量计数，只统计含中文字面量，不含纯英文）：
  按同一分组实测为 Settings 组 274、Workspace/Impact/Backup 221、
  Repository/Pending/Today/Timeline/ScanStatus/ContentView 232、DiagnosticDashboard 与 shell 0、
  Widget 79。

| 切片 | 范围 | 方案口径 | 本门禁口径 |
|---|---|---|---|
| S13 | `App/SettingsView.swift` 及其拆分文件（`App/Settings/*`） | 306（264 中 + 42 英） | 274 → 0（已迁移） |
| S14 | Workspace / Impact / Backup 视图 | 248（含 14 条英文） | 221 → 0（已迁移） |
| S15 | Repository 四视图、Pending 两视图、Today、ActivityTimeline、ScanStatus、ContentView | 256 | 232 |
| S16 | DiagnosticDashboard 余量、shell 文案与 widget 79 条 | 48 + 11 + 79 | 0 + 0 + 79 |
| S17 | 16 个纯图标按钮与图表/组合行的 VoiceOver 标签（直接以 catalog 键形式加入） | 新增键 | 新增键 |

每迁移完一个切片，用 `./scripts/localize.sh baseline` 复核该组的实际降幅，不要把方案口径
数字直接当作棘轮预算。

每个切片的固定动作：改源码为英文键 → 把原中文逐字写入 `zh-Hans` → `localize.sh verify`
→ `format.sh --check` → 以 `-AppleLanguages '(zh-Hans)'` 与 `'(en)'` 各启动一次人工核对
→ `verify.sh final`，并在同一提交里用 `localize.sh baseline` 更新棘轮基线。

## 6. Core 的 1153 条展示文案：迁移路径（独立立项，不在本阶段范围）

Core 层目前直接在返回值里拼中文（`RepositoryHealthEngine`、`CommitReadinessEngine`、
`PendingItem`、`ChangeImpact*` 等）。两套口径给出的数量不同，迁移估算时都要知道：方案口径为
**1153** 条展示文案；用本仓库扫描器的 CJK 字面量口径在 `DevPulseNative/Core` 实测为 **1164** 条
（口径不同，因此数字不同，不是矛盾）。它**不能**和 UI 文案一起迁移，原因是测试里有大量中文
断言把它们当成了行为契约——方案口径为 **301** 条；用本仓库扫描器在 `DevPulseNativeTests`
全目录统计，CJK 字面量为 **546** 条（22 个文件），其中「同一行包含 `#expect(`/`#require(` 且含
CJK」的断言为 **292** 条。迁移时按实际断言逐条改写，不要拿单一数字当作完整清单：

```swift
#expect(engine.summary == "3 个仓库超过 7 天无活动")
```

迁移分四步，作为独立立项推进：

1. **抽出文案边界**：把 Core 里拼好的中文换成「语义化标识 + 参数」，例如
   `HealthExplanation(code: .staleRepositories, count: 3)`，让 Core 不再产生展示字符串。
   这一步只改结构，断言随之改为比较 `code` 与参数，不涉及翻译。
2. **UI 层解析**：在 App/Widget 的呈现边界用 `String(localized:)` 或
   `LocalizedStringResource` 把「标识 + 参数」渲染成文案，键与 `zh-Hans` 进入
   `Localizable.xcstrings`，沿用本文的命名与逐字保留原则。
3. **改写中文断言**（方案口径 301 条；全目录 CJK 字面量 546 / 含 CJK 断言行 292，按实际断言逐条改）：
   断言不再比对中文，改为按 locale 解析后的结果比对——
   即在测试里固定 locale（`Locale(identifier: "zh-Hans")` + `String(localized:table:bundle:locale:)`
   或注入一个 locale 显式的渲染器），断言「同一个 code 在 zh-Hans/en 下分别得到
   预期的两条文案」。断言从「文案等于某句中文」变成「文案由 code 决定且两语言都非空」。
4. **收口门禁**：Core 迁移完成后，把棘轮范围从 `App/`、`Widget/`、`Utilities/` 扩到 `Core/`，
   `localize.sh verify` 一并覆盖；在此之前 Core 的中文字面量是**已知豁免**，
   `LITERAL_BASELINE` 不统计它，避免把 1164 条历史债务混进 UI 文案的棘轮预算。

## 7. 常见故障

| 现象 | 原因与处理 |
|---|---|
| `localize.sh verify` 报 `knownRegions is missing zh-Hans` | 手工改过 `project.pbxproj`，或生成后没跑修补：执行 `cd DevPulseNative && xcodegen generate`（`postGenCommand` 会自动修补） |
| `verify` 报 `missing zh-Hans localization` / `empty string key` | 刚跑过 `-exportLocalizations`，catalog 里出现 `extractionState: extracted` 的待翻译键。注意导出还会产生一个**空字符串键** `""`，它会使 `verify` 首报 `empty string key`（先删掉它，再逐个翻译其余键或整体丢弃这些提取项） |
| `verify` 报 `catalog has no keys` / `catalog does not declare zh-Hans` | catalog 被清空或丢了中文语言声明。恢复 `strings` 内容；这两条同时保护 `regions` 不会把 `zh-Hans` 从 `knownRegions` 里删掉 |
| `verify` 报某文件「Chinese literal(s) exceeds the baseline」 | 新增了中文字面量。把它搬进 catalog（见第 2、3 节），不要抬基线 |
| 构建产物里没有 `zh-Hans.lproj` | catalog 没进 target 资源，或 `LOCALIZATION_PREFERS_STRING_CATALOGS` 被覆盖；先看 `localize.sh config` 的输出 |
| `xcodebuild -exportLocalizations` 只产出 `en.xcloc` | Xcode 27 默认只导出开发语言，显式传 `-exportLanguage zh-Hans` |
