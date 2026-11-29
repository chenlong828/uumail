---
layer: works
module: global
scope: project:uumail
status: active
updated: 2026-11-26
---

# 代码评审规则与门限草案（评估 + 校准）

> 来源：`~/harness/agent-flow-orchaster` 的 `js-backend-code-review` v0.1（规则引擎）与 `docs/playbook/code-health-rules.md`（阈值来历）。
> 本草案**不动任何代码、不动文档树**：结论与门限表都在本文件，供评审后再决定落地形态。

## 0. 结论先行

1. **机制层可以整套搬**：`HARD/RATCHET/WARN/INFO` 四级、`scope=file|repo`、`baseline` 只降不升、`precheck/report/gate` 三段、退出码 `0/1/2`、「ERROR 不许当 PASS」、profile 带 `revision+history` 的校准纪律。这套东西与本仓 `arch-design-spec` 的四档裁决、`dev-execution-spec` 的验收纪律互补，不冲突。
2. **规则层要按 SwiftPM 改写，不能照抄**：31 条里约 1/3 依赖 JS 专属工具（ts-morph/oxlint/tsc/knip/jscpd/pgsql-ast-parser），本仓没有也不该引入；可以零依赖重实现的是「尺寸/复杂度/重复/逃逸/边界/测试卫生」六类，本文件给出 28 条（`U-xx`）与实测基线；其中 8 条已改由 SwiftLint 执行（§11）。
3. **本仓最缺的不是新规则，而是「已有预算没人守」**：21 个组件里 20 个已写了行数预算（CMP-STORE 1000、CMP-EAS 1500、CMP-APP 单文件 300…，只有 CMP-CLI 没写），但全靠手工 `wc -l`。实测已漂移 **6 处**，其中 `CMP-EASADAPTER` 从文档的 134 行涨到 **240 行**（预算 300 的 80%），文档完全没记；更直接的证据是本草案写作期间的一次并行改动，把 `CMP-DOMAIN` 从 774 行推到 **812 行**，越过 800 预算且无人报警。这是最该机器化的一条。

## 1. 来源那套的结构

| 层 | 内容 | 对本仓的适用性 |
|---|---|---|
| 判定模型 | `HARD`（新代码不得引入）/`RATCHET`（存量只减不增）/`WARN`（gate 阻塞、report 不阻塞）/`INFO` | 直接可用 |
| 范围模型 | `scope=file` 只看本次 diff；`scope=repo` 按基线 | 直接可用（`--changed` 用 `git diff` + 未跟踪文件） |
| 三段命令 | `precheck`（<10s，评审第一步，失败直接回退实现）/`report`（全量）/`gate`（阻塞） | 直接可用 |
| 状态机 | `PASS/FAIL/WARN/ERROR/SKIP/INFO`；退出码 `0/1/2`；**`ERROR` 不得降级为 PASS** | 直接可用 |
| 单一权威 | 阈值只在 `profile.json`，规格页只写来历；`revision` 只增、`history` 记 `before/after/reason/observed` | 直接可用，但本仓目前是「规格页即权威」，需要选一个（见 D7） |
| 人工半场 | `judgment-checklist.md`：每项给「查了什么/结论/证据位置」，禁止写「已检查」 | 直接可用，与本仓 `review.md` 四档合并（见 §7） |
| 反馈闭环 | 报告是唯一事实来源；只处理本次改动；为变绿改阈值算失败信号 | 直接可用 |

## 2. 不可搬的部分（工具）与替代

| 来源工具 | 用途 | 本仓现状 | 建议替代 |
|---|---|---|---|
| `oxlint` | 尺寸、复杂度、`any`、`!` | 未安装；装 SwiftLint 需下载二进制并新增配置 | 零依赖 Python 词法扫描（本项目已有 bash+grep 门禁传统）；词法口径写死并附误报清单 |
| `tsc` | 类型错误 | `./Scripts/swiftw build`（已存在） | 直接转调，`gate --build` 或里程碑才跑（约 30s+） |
| `knip` | 孤儿文件/导出/类型 | Swift 无等价物（Periphery 需装 + 索引） | 降级为 `INFO`：公开符号仅在本文件出现即列出，不设门限 |
| `ts-morph` | 依赖图、深导入、扇出、路由分支 | Swift 无路径导入；target 依赖在 `Package.swift` 声明 | 扇出读 `Package.swift` 与架构 §2.5 预算比较；深导入规则**不适用**（删除） |
| `jscpd` | 克隆块 | 未安装 | 归一化行窗口（已实测：8 行→18 组、10 行→5 组、12 行→1 组） |
| `pgsql-ast-parser` | 表宽、可空列 | SQL 内嵌在 `Migrations.swift` 多行字符串 | 正则解析 `CREATE TABLE`，只做 `WARN` |

**明确删除的规则**：Q-06（循环依赖，SPM 编译期即禁止跨 target 成环）、Q-07（跨组件深导入，Swift 无路径导入）、Q-15（重复字符串，Swift 枚举/常量已消解）、Q-16（可选字段比例，无 DTO 层）、Q-26（单文件公开符号数，域值类型公开面是设计使然：EASClient 119、Values 88、Meeting 69）。

## 3. 本仓实测基线（校准依据）

口径一律**物理行**（含注释与空行），与既有规格页 `wc -l` 一致；测量脚本见 `probe/`，命令见 §10。

> **快照口径**：下列实测取自 2026-11-26 23:30–00:00 的工作区快照。同一时段另一会话正在改 7 个源文件（未提交，+181 行），落地前须在提交后的树上重跑 `probe/`；本文所有**阈值**不随个位数行数变化，只有「当前值」会变。

### 3.1 规模

| 项 | 值 |
|---|---|
| target | 12 库 + 2 可执行 = 14；测试 target 11 |
| 源文件 | 107 个 / 14,973 行（`Sources/`） |
| 测试文件 | 46 个 / 12,405 行（`Tests/`） |
| 测试 | `@Test` 467 个；`#expect` 1,634；`#require` 113 |
| 提交 | 最近 60 天 209 次；改动最多的是文档（roadmap 70、CMP-APP 58、README 53） |

### 3.2 文件行数分布（Sources）

`>100: 51　>200: 27　>300: 6　>400: 3　>500: 3　>600: 3`

最大 8 个：EASClient 1065、Meeting 682、MailStore 615、MailboxViewModel 391、WBXML 363、SyncEngine 315、MailboxView 298、CalendarView 297。

> 取 **400 为单文件硬上限**：能保住现有 107 个文件里的 104 个，只把 3 个最大的挂进基线；取 **300 为提醒线**（CMP-APP 现行口径），能覆盖 MailboxViewModel 391 / WBXML 363 / SyncEngine 315，它们不必立刻拆，但不应再长。

### 3.3 函数行数 / 复杂度 / 嵌套 / 参数（Sources，558 个函数）

| 维度 | 分布 | 超限清单 |
|---|---|---|
| 函数行数 | `>40: 28　>60: 8　>80: 6　>100: 4　>150: 2　>200: 2` | `UumailCtl.run` 220（cx 47）、`Migrations.register` 203、`EASClient.sync` 111、`MailStore.applyDelta` 105、`WBXML.decode` 84（嵌套 7）、`MeetingStore.upsertMeeting` 81 |
| 圈复杂度（词法） | `>10: 20　>15: 5　>20: 2` | `run` 47 / `decode` 21 / `sync` 19 / `occurrences` 19 / `make` 17 |
| 嵌套深度 | `>3: 38　>4: 3　>5: 1` | max 7（`WBXML.decode`） |
| 参数个数 | `>5: 8　>6: 4` | max 8（`EASClient.call`）；7 参 3 个（`applySyncBatch`/`upsertMeeting`/`writeMeetingRow`） |

> 来源阈值 80 行 / 15 复杂度 / 5 参数在本仓的命中数是 6 / 5 / 8，全部集中在 6 个函数里，适合**整体进基线**而不是集体重写。参数阈值放宽到 **6**：Swift 带标签参数的可读性高于 TS，且本仓 6 参的 4 个函数都是协议/工厂签名，判死没有收益。

### 3.4 重复块与逃逸构造

| 项 | 实测 | 说明 |
|---|---|---|
| 跨文件克隆块 | 10 行窗口 **5 组 / 2 簇**；8 行窗口 18 组 | 簇 A：`MailStore.swift:411` ↔ `MailStore+Lookup.swift:61`（`StoredMessage` 行映射在拆分后复制了一份）；簇 B：`ReaderViewModel.swift:203` ↔ `MailboxViewModel+Body.swift:85`（正文失败路径两份）。8 行窗口额外抓到 `EASConfiguration` ↔ `MailDomain.Configuration` 的字段与默认值重复（防腐层翻译成本，可接受，但要登记） |
| 强制解包 `!` | Sources **8**（EASClient 4、uumail 2、Composition/Platform 2）；Tests **51**（11 文件） | Sources 中 `WKNavigation!`（`ComposeEditor.swift:169`）是 IUO 签名，属误报，需 allowlist。Tests 的 51 处 + 30 处 `try!` 是夹具写法，是否纳入门禁见 D10 |
| `try!` / `as!` | **1** / **0** | `EASClient.swift:355`（默认参数 `try! WBXMLCodec.standard()`） |
| `try?` / `??` | 57 / 179 | 只做 `INFO`，不设门限（`??` 在投影/展示层是合法默认值） |
| sendability / unsafe 逃逸 | **6**：`@unchecked Sendable` 3（URLSessionTransport、MailStore、OutboxStore）、`nonisolated(unsafe)` 1、`withUnsafe` 1、`Task.detached` 1 | 每一处都应是显式决策，不是顺手写的 |
| `NSLog`/`os_log`/信号量/`.wait()` | 0 / 0 / 0 / 0 | 无残留 |

### 3.5 边界与 schema

| 项 | 实测 |
|---|---|
| 配置外 `ProcessInfo.environment` | 4 处，全部在 `Sources/Composition/`（3）与 `Sources/uumailctl/`（1） |
| `print` | 35 处，全部在 `uumailctl`（CLI 输出）；其余 target 0 |
| 框架边界 | GRDB 仅 `MailStore`（6 文件）；WebKit/AppKit 仅 `uumail`（2/14 文件）；Security/CryptoKit/UserNotifications 各 1，均在 `Composition/Platform` |
| 表 | 9 张：`meetings` **21 列**（>20）、`outbox` 14、`messages` 11；可空比例 max `messages` **54.5%**、`meetings` 47.6% |
| TODO/FIXME/HACK | 0 |

### 3.6 测试有效性

`#expect(x != nil)` **11** 处（0.7%）；`#expect(x == nil)` 101 处（多为错误文案为空的负向断言，属有效断言）；`.isEmpty` 81 处；`.disabled`/`withKnownIssue`/`XCTSkip` **0**。
**1 个占位测试**：`Tests/MailStoreTests/Smoke.swift` = `@Test func smoke() { #expect(true) }`，断言恒真、不验证任何业务规则。
最大测试文件 `MailboxViewModelTests.swift` 1,641 行 / 65 测试（密度 3.9 断言/例，健康）；`SyncContract` 无测试 target（87 行纯类型）。

### 3.7 已发生的文档漂移（手工预算失守的证据）

| 组件 | 规格页写的「当前」 | 实测 | 预算 | 结论 |
|---|---|---|---|---|
| CMP-EASADAPTER | 134 | **240** | 300 | 未登记 +106 行，已用掉 80%；再 +61 行就破预算且无人报警 |
| CMP-STORE | 952 | **977** | 1000 | +25（`MailStore.swift` 591→615），97.7% 水位 |
| CMP-DOMAIN | 759 | **774** → **812**（工作区现值，未提交） | 800 | 快照时 96.8%；同一时段的并行改动（`Values.swift` +38）已**破 800 预算**，文档仍写 759 |
| CMP-OUT | 344 | **375** | 500 | +31 |
| CMP-PRES | 2,846 | **2,860** | 单文件 ≤400 | +14 |
| CMP-APP | 3,956 | **4,043** | 单文件 ≤300 | +87 |
| CMP-MEETING-STORE | 287（140+147） | **275**（125+150） | 400 / 单文件 150 | 文档方向反了（文件拆分后未回写） |
| CMP-CLI | **无「尺寸预算」行** | 284 | — | 预算没登记 |
| CMP-APP / CMP-PRES | 只有单文件上限 | — | — | 缺组件总预算 |

> 这张表是整份草案里最有说服力的部分：**规则已经存在，只是没有机器去读它**。

## 4. 规则集与门限（初版 28 条，§13 增补 7 条）

级别含义同来源；`存量` 指进入 `baseline.json` 的只减不增项。**未注明的阈值都是本次按 §3 实测校准的结果，不是照搬来的。**

> U-01/U-03/U-04/U-05/U-06/U-08/U-27/U-28 已由 SwiftLint 执行，口径见 §11.2；其余由自研脚本或转调既有门禁执行。

### A. 尺寸与复杂度

| ID | 规则 | 级别 | 阈值 | scope | 存量 / 现状 | 来源 |
|---|---|---|---|---|---|---|
| U-01 | 单文件行数 | HARD | 新增/改动 >400；>300 提醒 | file | 3 个进基线（1065/682/615）；测试文件 >800 只 `WARN` | Q-01（600→400） |
| U-02 | 组件预算 | HARD | 超规格页预算即 FAIL | repo | 6 处漂移见 §3.7；`CMP-DOMAIN` 现值 812/800 已破；先清 EASADAPTER | Q-01 组件化 |
| U-03 | 函数行数 | HARD | 新增/改动 >80 | file | 6 个进基线 | Q-02 |
| U-04 | 参数个数 | HARD | >6（5–6 只提醒） | file | 4 个进基线（8/7/7/7） | Q-03（5→6） |
| U-05 | 圈复杂度 | HARD | 新增/改动 >15 | file | 5 个进基线（47/21/19/19/17） | Q-04 |
| U-06 | 嵌套深度 | WARN | >4 | file | 3 个（max 7） | Q-05 |
| U-27 | 单类型体量（SwiftLint 独有） | HARD | 新增/改动 >300 行（>250 提醒，排除注释与空行） | file | 2 个 error + 2 个 warning 进基线（`EASClient` actor 696、`MailStore` class 542） | 新增 |
| U-28 | 单闭包体量（SwiftLint 独有） | HARD | 新增/改动 >60 行（>40 提醒） | file | 3 个 error + 2 个 warning 进基线（`CalendarView` 68/62、`RecipientForm` 63） | 新增 |

### B. 重复与逃逸

| ID | 规则 | 级别 | 阈值 | scope | 存量 / 现状 | 来源 |
|---|---|---|---|---|---|---|
| U-07 | 跨文件克隆块 | HARD | 新增 0；10 行窗口 | repo | 2 簇进基线（行映射、正文失败路径） | Q-12（8 行→10 行） |
| U-08 | 强制解包 / `try!` / `as!` | RATCHET | 0 | file（默认 Sources） | Sources 9 处进基线（8 个 `!` + 1 个 `try!`）+ 1 处 allowlist；Tests 81 处默认只提示（D10） | Q-13 + Q-14 |
| U-09 | sendability/unsafe 逃逸 | HARD | 新增 0，且每处须在组件规格登记理由 | file | 6 处进基线 | 新增（Swift 专属） |

### C. 边界、契约与数据

| ID | 规则 | 级别 | 阈值 | scope | 存量 / 现状 | 来源 |
|---|---|---|---|---|---|---|
| U-10 | 架构门禁 | HARD | 0 fail | repo | 现行 4/4 通过（转调 `check-architecture.sh`） | Q-17 |
| U-11 | 表宽 | WARN | >20 列 | repo | `meetings` 21（刚上阈值） | Q-18 |
| U-12 | 可空列比例 | WARN | >50% | repo | `messages` 54.5% | Q-19 |
| U-13 | 命令分派分支 | HARD | 新增/改动 >12 | file（仅 `uumailctl`/入口文件） | `UumailCtl.run` cx 47 / 220 行（唯一存量）；其余 cx>12 的函数归 U-05 | Q-20 |
| U-14 | 配置外 env 读取 | HARD | 0 | file | 4 处全在白名单（`Composition/`、`uumailctl/`） | Q-21 |
| U-15 | 非入口输出 | HARD | 0（`print`/`NSLog`/`debugPrint`） | file | 35 处全在 `uumailctl` | Q-23 |
| U-16 | 框架边界 | HARD | 0 越界 | repo | 已被架构门 1 覆盖，本规则只做**声明与引用**，不重复实现 | Q-22 |
| U-17 | 密钥/凭据字面量 | HARD | 0 | repo | 0（`.env` 已 gitignore） | 新增（全局 AGENTS 安全边界） |
| U-18 | TODO/FIXME 年龄 | WARN | >90 天 | repo | 0 | Q-24 |
| U-19 | 文档符号引用 | HARD | 引用缺失 0 | repo | 9 处 `CMP-xxx/file.swift#Symbol`（全在 scenario.md），可自动校验 | Q-17 文档侧 |
| U-20 | 预算文档一致 | WARN | 偏差 >5% | repo | 6 处已漂移（§3.7） | Q-17 尺寸侧 |

### D. 测试与交付

| ID | 规则 | 级别 | 阈值 | scope | 存量 / 现状 | 来源 |
|---|---|---|---|---|---|---|
| U-21 | 弱断言 | RATCHET | 0（`#expect(x != nil)`、`#expect(true)`、`XCTAssertNotNil`） | file | 12 处进基线（11 + `Smoke.swift`） | Q-25 |
| U-22 | skip 测试 | HARD | 0 | file | 0 | Q-25b |
| U-23 | 测试入口覆盖 | INFO | 列表 | repo | `SyncContract` 无 testTarget；`Smoke.swift` 是占位 | 新增 |
| U-24 | 单测试文件行数 | WARN | >800 | file | `MailboxViewModelTests` 1,641 | Q-01 测试侧 |
| U-25 | 编译 | HARD | 0 错误 | repo | `./Scripts/swiftw build`；默认不跑 | Q-31 |
| U-26 | 提交信号 | INFO | 只报告 | repo | 60 天 209 次；文档占改动大头 | Q-30 |

## 5. 门限的来历（不允许「为了让门禁变绿」改数）

- **400 行**：只挂 3 个文件，其余 104 个不用动；取 300 会让 6 个文件全红，取 600 会让 EASClient 继续长而无人知。
- **80 行**：对应「一屏能读完」。本仓 >80 只有 6 个函数，其中 2 个（`Migrations.register` 登记表、`UumailCtl.run` 命令分派）本质是数据/分派表，建议**按文件名 allowlist 登记理由**，不要为了它们把阈值抬到 150（那会一次少抓 4 个）。
- **10 行克隆窗口**：8 行窗口在本仓有 18 组，其中 13 组是结构体字段与行映射的「正当重复」，噪声过大；10 行窗口剩 5 组、正好 2 个真簇，信噪比可以接受。
- **参数 6**：5 会让 8 个函数全红，6 只剩 4 个、且都是协议/工厂签名。
- **可空 50% / 表宽 20**：来源值直接沿用，因为本仓刚好压线（`meetings` 21 列、`messages` 54.5%），保留为回归护栏而不是重构理由。

## 6. 存量基线草案（`baseline.json` 形状）

```json
{
  "schemaVersion": 1,
  "revision": 1,
  "updated": "2026-11-26",
  "rules": {
    "U-01": { "files": { "Sources/EASClient/EASClient.swift": 1065,
                          "Sources/MeetingDomain/Meeting.swift": 682,
                          "Sources/MailStore/MailStore.swift": 615 } },
    "U-03": { "functions": { "Sources/uumailctl/UumailCtl.swift#run": 220,
                             "Sources/MailStore/Migrations.swift#register": 203,
                             "Sources/EASClient/EASClient.swift#sync": 111,
                             "Sources/MailStore/MailStore.swift#applyDelta": 105,
                             "Sources/EASClient/WBXML.swift#decode": 84,
                             "Sources/MailStore/MeetingStore+Write.swift#upsertMeeting": 81 } },
    "U-04": { "functions": 4 },
    "U-05": { "functions": 5 },
    "U-06": { "functions": 3 },
    "U-07": { "clusters": 2 },
    "U-08": { "sites": 9, "allow": ["Sources/uumail/ComposeEditor.swift#WKNavigation!"] },
    "U-09": { "sites": 6 },
    "U-21": { "assertions": 12 }
  },
  "history": []
}
```

规矩同来源：**基线只降不升，新增问题不得进基线**；`calibrate --write-baseline` 只在代码修好后收窄。

## 7. 与本仓既有机制的关系

| 既有机制 | 位置 | 新规则怎么接 |
|---|---|---|
| 架构门禁 4 门 | `Scripts/check-architecture.sh` | 作为 U-10 转调；不重复实现 import 白名单 |
| 组件行数预算 | 20 份带预算行的 `design/components/*/spec.md`（CMP-CLI 缺） | U-02/U-20 读它；预算值仍需一个机器可读映射（D7） |
| 评审四档 | `arch-design-spec` 第 8 步 + `works/<工序>/review.md` | 机器门禁是**评审节点的第一步**：先跑 `precheck --changed`，通过后再做四档裁决；机器报告不产出裁决 |
| 验收纪律 | `dev-execution-spec` §三 | U-21/U-22 是「禁止存在性断言、skip 须登记」的机器化 |
| 构建与发布 | `Scripts/swiftw`、`Scripts/make-app.sh` | U-25 转调 `swiftw build`；只在 `gate --build` 与里程碑跑，日常不跑 |
| 场景卡验收 | `design/scenarios/**/scenario.md` | U-19 校验场景里引用的入口符号真实存在 |

### 人工判断清单（机器测不出的，逐项给证据）

1. **分层与依赖**：白名单之内是否越权用了不该用的能力（如 `Scenes` 里直接拼 URL）？场景之间、视图与组合根之间是否只经 `Presentation` 契约相识？
2. **契约与数据**：schema/`SyncContract` 变更是否单一写入口、迁移只归数据所有者？新字段是兼容扩展还是破坏？一个用户动作是否只产生一个事务？
3. **错误处理**：`MailError` 每个 case 是否有中文文案与可重试性，还是被 `default:` 吞掉？`??`、`try?` 是否把业务失败伪装成空态/零值？
4. **异步与资源**：Task 是否在 `.onDisappear`/替换时取消？WKWebView、文件句柄、轮询定时器失败路径是否释放？同步热路径是否被附件/缩略图冷活拖住？
5. **测试有效性**：新增断言是否断具体值/状态？每个错误模式是否有测试触发？L2 探针与替身是否登记？
6. **改动卫生**：diff 每行是否属于本任务？commit 是否绑 `T-`/`SCN-`？凭据是否可能进了日志/截图？

写进 `review.md` 时映射到四档：`Blocker`＝机器 FAIL 或人工 fail；`Decision now`＝必须现在定的口径；`Verified sound`＝机器 PASS + 人工查过；`Hold`＝既有欠账。

## 8. 落地分阶段（本次不执行，供评审）

| 阶段 | 内容 | 出口 |
|---|---|---|
| P0 | 评审本草案，定 D1–D9 | 你确认 |
| P1 | 落 `report` 只读全量报告（不阻塞、不接入流程），连跑一周 | 漂移清单稳定、误报清单收敛 |
| P2 | 清存量：2 簇克隆、`Smoke.swift` 占位、EASADAPTER 预算回写、3 个 >400 文件的拆分计划 | 基线只降不升 |
| P3 | `precheck --changed` 接入评审节点第一步（<10s）；里程碑加 `--build`；全仓 `gate` 留作发布前体检 | 门禁有约束力 |

## 9. 待评审决定项

| ID | 问题 | 建议 | 备选 |
|---|---|---|---|
| D1 | 规则 ID 用 `U-xx`（本仓）还是沿用来源 `Q-xx` 血缘？ | `U-xx` + 「来源」列 | 直接沿用 Q-xx |
| D2 | 单文件硬上限用统一 400，还是各组件现行的 150–400？ | 统一 400 为**绝对上限**，组件预算更严时以组件为准 | 只保留组件预算 |
| D3 | `Migrations.register`(203) 与 `UumailCtl.run`(220) 是否 allowlist？ | 登记理由后 allowlist，各立一条拆分待办 | 一律要求拆到 80 行内 |
| D4 | 克隆窗口 8 行还是 10 行？ | 10 行（2 个真簇，噪声可忽略） | 8 行 + 白名单 |
| D5 | 弱断言只禁 `!= nil`，还是也管 `.isEmpty`？ | 只禁 `!= nil`/恒真；`isEmpty` 是有效行为断言 | 一并禁 |
| D6 | 表宽 20 / 可空 50% 现在就设，还是等清完？ | 现在就设 `WARN`（都不阻塞，只提示） | 先只报告 |
| D7 | 预算权威放规格页还是机器可读 profile？ | **已按建议落定（2026-11-29）**：profile 为唯一权威，规格页只写实测快照；见 §12 | 规格页为权威、脚本解析 |
| D8 | 门禁形态：`report` 只读多久、`gate` 拦 `--changed` 还是全仓？ | 一周只读 → `gate --changed`；全仓只做发布前体检 | 直接全仓阻塞 |
| D9 | 判断清单并入 `review.md` 模板，还是单独文件？ | 并入 `review.md`（四档之外加「判断清单」小节） | 单独 `checklist.md` |
| D10 | 逃逸类规则（U-08）是否含 `Tests/`？ | 只卡 `Sources/`；`Tests` 只提示（夹具里 `try!`/`!` 是写法，不是缺陷） | 全树 0 容忍 |

## 10. 复现与风险

```bash
# 本草案的全部数字：
python3 task-spaces/20261126-235507-review-gate-rules/probe/measure.py
python3 task-spaces/20261126-235507-review-gate-rules/probe/measure2.py
wc -l Sources/MailStore/*.swift Sources/EASAdapter/EASAdapter.swift
```

**风险**

1. **词法扫描器误报**：IUO 签名（`WKNavigation!`）、单行 `if {}` 会算低嵌套、`#if` 分支会让括号计数漂移。对策：误报清单 + `allow` 白名单 + 每次规则升级跑同一批样本回归。
2. **口径双源**：规格页与实测数字必须同口径（物理行），否则 `U-20` 会天天报假漂移。见 D7。
3. **基线越滚越大**：新增问题一律不进基线，只有「改之前就存在」的才进；`calibrate` 必须带 `before/after/reason/observed`。
4. **为了变绿改阈值**：与来源同样列为失败信号；阈值变更必须有实测分布支撑（§3 就是这次的数据）。
5. **成本**：`report` 全量约数秒（纯词法），`--build` 才是分钟级；不要把 build 塞进日常 `precheck`。
6. **并行会话冲突**：本仓 2026-11-26 23:28–23:56 出现过一版 `Scripts/review.py` + `Scripts/checks/*.json` + `CMP-REVIEW` 规格，随后被全部撤回（见附录 B）。若那版回归，先合并规则 ID 与阈值口径，再决定谁做权威。

## 附录 A：来源规则的逐条处置

| 来源 | 处置 | 说明 |
|---|---|---|
| Q-01 文件行数 | 保留 → U-01 + U-02 | 阈值 600→400，并把它下沉到组件预算 |
| Q-02 函数行数 | 保留 → U-03 | 80 原值可用 |
| Q-03 参数 | 保留 → U-04 | 5→6（Swift 标签参数） |
| Q-04 复杂度 | 保留 → U-05 | 15 原值可用 |
| Q-05 嵌套 | 保留 → U-06 | 4 原值可用，只 WARN |
| Q-06 循环依赖 | 删除 | SPM 编译期禁止跨 target 成环 |
| Q-07 跨组件深导入 | 删除 | Swift 无路径导入；等价物是 import 白名单（U-10） |
| Q-08 孤儿文件 | 降级 | → U-23 `INFO`（`Smoke.swift` 这类占位靠它提示） |
| Q-09 孤儿导出 | 降级 | 并入 U-23，不设门限 |
| Q-10 孤儿类型 | 删除 | 无等价物 |
| Q-11 扇出 | 保留（并入 U-02） | `Package.swift` + 架构 §2.5 预算 |
| Q-12 克隆块 | 保留 → U-07 | 8→10 行窗口 |
| Q-13 非空断言 | 保留 → U-08 | `!`/`try!`/`as!` 合并为一条 RATCHET |
| Q-14 any/ts-ignore | 改造 → U-09 | Swift 的等价物是 sendability/unsafe 逃逸 |
| Q-15 重复字符串 | 删除 | Swift 常量/枚举已消解 |
| Q-16 可选字段比例 | 删除 | 无 DTO 层 |
| Q-17 契约一致 | 保留 → U-10 + U-19 + U-20 | 拆成「架构门 + 文档符号 + 预算一致」三条 |
| Q-18 表宽 | 保留 → U-11 | 20 列 |
| Q-19 可空比例 | 保留 → U-12 | 50% |
| Q-20 路由分支 | 改造 → U-13 | HTTP 路由 → CLI 命令分派 |
| Q-21 env | 保留 → U-14 | 白名单两个目录 |
| Q-22 运行时 API | 保留 → U-16（转调架构门） | GRDB/WebKit/AppKit/Security 边界 |
| Q-23 console | 保留 → U-15 | print 仅 CLI |
| Q-24 TODO 年龄 | 保留 → U-18 | 90 天，当前 0 |
| Q-25 弱断言 | 保留 → U-21 | `#expect(x != nil)` / 恒真 |
| Q-26 公开面 | 关闭 | 域值类型公开面是设计使然（119/88/69） |
| Q-27 import 数 | 降级 `WARN` 12 | 现状 max 9（AppComposition） |
| Q-28 单文件函数数 | 降级 `WARN` 25 | 现状 max 28（EASClient） |
| Q-29 单类型方法数 | 降级 `WARN` 8 | 现状 max 8 |
| Q-30 git 信号 | 保留 → U-26 `INFO` | 只观察 |
| Q-31 类型错误 | 保留 → U-25 | `swiftw build`，只在 gate/里程碑 |

## 附录 B：已撤回的并行草案（事实记录）

- 23:23 首次列目录：`Scripts/` 只有 `check-architecture.sh`、`make-app.sh`、`swiftw`。
- 23:28–23:29 出现：`Scripts/review.py`（825 行）、`Scripts/checks/{profile,baseline,rules.defaults}.json`、`doc/design/components/CMP-REVIEW/spec.md`（均未跟踪），同时 `doc/README.md`、`doc/design/architecture.md` 有改动。
- 23:56 复查：上述路径**全部消失**，`git status` 回到 clean。
- 其 `CMP-REVIEW` 规格自述「规则模型移植自 js-backend-code-review v0.1，Q-ID 保留血缘，零依赖 Python 重实现」——与本草案 §0 的结论一致，说明方向没错；分歧在口径。
- 其校准数字与本探针**口径不同、需先对齐再合并**：
  - 「`try!`/`as!` 存量 31 处」＝本探针 `Sources` 1 + `Tests` 30，**一致**，说明那版把 `Tests/` 计入；
  - 「强制解包 117 处 / 52 文件」与本探针（`Sources` 8 / `Tests` 51，共 59）不符，差异在正则口径（是否排除 IUO、是否含 `!=`），需用同一批样本对齐；
  - 「`EASClient.call()` 724 行、复杂度 max 98」在两棵树里都复现不出来：`Sources` max 是 220 行 / cx 47（`UumailCtl.run`），`Tests` max 是 131 行 / cx 14。`call()` 实测 38 行（923–960），在 1,065 行文件里装不下 724 行函数，应是括号计数在 `#if`/字符串插值处失衡后溢出到文件尾。
  - 结论：口径与扫描器都要先固定，再谈哪一版数字权威。
- 建议：无论哪一版落地，先把 3 个样本（`call` 的函数体、`UumailCtl.run` 的复杂度、`ComposeEditor` 的 IUO）做成回归用例，再采信任何 `max` 值。

## 11. 混合模式落地（2026-11-29，已实施）

### 11.1 决定与落点

| 项 | 决定 |
|---|---|
| 形态 | **混合**：SwiftLint 管语言级规则；自研脚本管项目级规则（预算/重复/schema/文档引用/白名单） |
| 安装位置 | 系统公共区域 `/opt/homebrew/bin/swiftlint`（brew 安装，**0.65.1**，2026-11-29 实测） |
| 配置文件 | `.swiftlint.yml`（仓库根；SwiftLint 默认发现，社区惯例位置） |
| 存量基线 | `Scripts/swiftlint-baseline.json`（**46 条**，只降不升） |
| 运行入口 | `Scripts/check-lint.sh`：默认 `report`、`--gate`、`--write-baseline` |
| 扫描范围 | `Sources/`（生产代码）。`Tests/` 不进门禁，符合 D10；`try!` 夹具不因此红 |
| 自研那一半 | `Scripts/check-project.py`（规则实现）、`Scripts/project-rules.json`（阈值/组件归属/白名单的唯一权威）、`Scripts/project-baseline.json`（37 个键）、`Scripts/check-all.sh`（三合一入口） |

### 11.2 三条口径（已定；改这里必须同步改本节与配置注释）

| 口径 | 取值 | 理由 |
|---|---|---|
| 文件行数 | **物理行**（`ignore_comment_only_lines: false`） | 与 CMP 组件预算的 `wc -l` 同口径，否则 U-02 与 U-01 会互相打架 |
| 函数体长 | **代码行**（SwiftLint 固定排除注释与空行，无开关） | 工具限制；U-03 的定义随之改为「代码行」，不再按 §3 的物理行 |
| 参数个数 | **只数无默认值的参数**（`ignores_default_parameters: true`） | Swift 里带默认值的是可选配置；`EASClient.call` 8 个参数中 6 个有默认值，按必填 2 计是合理的，不判死 |

### 11.3 校准结果（2026-11-29 当前树，`Sources/`）

46 条违规 = **25 error + 21 warning**，全部进基线：

| 规则 | error | warning | 对应 |
|---|---|---|---|
| `force_unwrapping` | 6 | 0 | U-08 |
| `function_body_length` | 4 | 4 | U-03 |
| `cyclomatic_complexity` | 4 | 7 | U-05 |
| `file_length` | 3 | 4 | U-01 |
| `closure_body_length` | 3 | 2 | U-28 |
| `type_body_length` | 2 | 2 | U-27 |
| `function_parameter_count` | 2 | 2 | U-04 |
| `force_try` | 1 | 0 | U-08 |
| `nesting` | 0 | 0 | U-06（阈值内，留作回归护栏） |

与 §3 探针的差异（都是口径，不是仓库变化）：`force_unwrapping` 6 条（探针 8 条，SwiftLint 正确排除了 `WKNavigation!` 这类 IUO）；`function_parameter_count` 2 error（探针 4 个 >6，因为 6 个带默认值的参数不再计入）；复杂度 38（探针 47，`??`/`?:` 计法不同）。

### 11.4 分工边界

| 交给 SwiftLint（已生效） | 自研脚本 `check-project.py`（已生效） |
|---|---|
| U-01 文件行数、U-03 函数行数、U-04 参数、U-05 复杂度、U-06 嵌套 | U-02 组件预算 + 单文件预算 + 未归属文件 |
| U-27 类型体量、U-28 闭包体量 | U-07 克隆块 |
| U-08 强制解包 / `try!` / `as!` | U-09 sendability 与 unsafe 逃逸 |
| | U-11/U-12 表宽与可空率 |
| | U-13 命令分派、U-14/U-15 env 与 print 白名单 |
| | U-17 密钥、U-19 文档符号引用、U-20 规格页漂移 |
| | U-21/U-22 弱断言与 skip、U-23 测试入口、U-24 测试文件行数 |
| | U-10 转调架构门、U-25 转调 `swiftw build`、U-26 提交信号 |
| | U-16 声明为 SKIP：已由 U-10 的 import 白名单覆盖 |

### 11.5 已验证的行为

| 场景 | 结果 |
|---|---|
| 干净树 `report` / `--gate` | `PASS`，exit 0 |
| 新增 error 级违规（`Int("1")!`） | 列出 file:line，exit 1（report 与 gate 一致） |
| 新增 warning 级违规（321 行文件） | `report` exit 0（只提示）；`--gate` exit 1 |
| 未安装 SwiftLint | `ERROR swiftlint 未安装：brew install swiftlint`，exit 2（不降级为 PASS） |
| 未知参数 | exit 2 |
| 运行耗时 | 76 ms（107 文件，`--no-cache`） |

> 踩坑记录：SwiftLint 只在**error** 级违规时返回 2，warning 仍是 0；包装脚本第一版按退出码提前放行，导致 `--gate` 对 warning 失效，已修并加注释。

### 11.6 自研部分（2026-11-29 实施）

| 项 | 落点 |
|---|---|
| 规则实现 | `Scripts/check-project.py`（约 720 行，零第三方依赖，python3 标准库） |
| 阈值与归属 | `Scripts/project-rules.json`：21 个组件、21 组文件模式、5 条单文件预算、Scenes target 预算、允许清单、阈值 |
| 存量基线 | `Scripts/project-baseline.json`：**37 个键 / 9 类规则**，按「实测值」存 |
| 入口 | `Scripts/check-all.sh`：架构门 + SwiftLint + 项目级，一道命令跑完 |

实现清单（**26 条执行** / 8 条委托 / 1 条声明为 SKIP；U-29–U-35 见 §13）：

| 状态 | 规则 |
|---|---|
| 执行 | U-02、U-07、U-09、U-10（转调）、U-11、U-12、U-13、U-14、U-15、U-17、U-18、U-19、U-20、U-21、U-22、U-23、U-24、U-25（`--build`）、U-26 |
| 委托 | U-01/03/04/05/06/08/27/28 → `check-lint.sh` |
| SKIP | U-16 框架边界：已由 U-10 的架构门 1（import 白名单）覆盖，不重复实现 |

**基线语义（与来源的差别）**：基线存的是**实测值**，不是次数。判定为「当前值 ≤ 基线值放行」，所以同一文件/组件内的**增长**也会被抓到（例如 `CMP-STORE` 基线 1083，涨到 1084 即 FAIL；按次数扣减则永远放行）。缺点是对「数值变小后再变回」不敏感，靠 `--write-baseline` 重新锚定。

**这次基线吸收的存量（37 键）**

| 规则 | 存量内容 |
|---|---|
| U-02 | 4 个组件超预算：`CMP-STORE` 1083/1000、`CMP-DOMAIN` 835/800、`CMP-SYNC` 595/400、`CMP-OUTBOX-STORE` 535/400；1 个单文件：`DotEnvCredentialStore` 133/120 |
| U-07 | 3 个文件对：`EASClient`↔`SyncContract`（草稿值类型两份）、`MailStore`↔`MailStore+Lookup`（行映射）、`MailboxViewModel+Body`↔`ReaderViewModel`（正文失败路径） |
| U-09 | 6 处逃逸：`@unchecked Sendable` ×3、`nonisolated(unsafe)`、`withUnsafe`、`Task.detached` |
| U-11 | `meetings` 21 列 |
| U-12 | `messages` 可空 6 列（54.5%） |
| U-13 | `UumailCtl.run` 14 个 case |
| U-20 | 6 个组件的规格页行数已过期（`CMP-STORE` 写 952、`CMP-EASADAPTER` 写 134、`CMP-SYNC` 写 315、`CMP-OUT` 写 344、`CMP-DOMAIN` 写 759、`CMP-EAS` 写 1150） |
| U-21 | 11 个测试文件共 12 处弱断言（含 `Smoke.swift` 的 `#expect(true)`） |
| U-24 | 3 个测试文件超 800 行：`MailboxViewModelTests` 1641、`EASClientTests` 913、`MailStoreTests` 820 |

**U-20 的口径**：只比规格页「当前 N 行」与实测；`CMP-SCN-READ` 的预算行描述的是共享 target `Scenes`（923 行），不是该组件的两个文件（285 行），已在配置里 `specDrift: false` 关掉，避免误报。`Scenes` 的总量另由 target 预算（1200）守。

### 11.7 验证过的行为（自研部分）

| 场景 | 结果 |
|---|---|
| 干净树 `report` / `--gate` | `PASS`，37 键被吸收，exit 0 |
| 新增超预算（探针塞进 `CMP-HTML` 到 446/420） | U-02 FAIL，exit 1 |
| 新增重复文件对（探针抄 10 行 `StoredMessage` 映射） | U-07 报 2 个新文件对，exit 1 |
| 新增 `nonisolated(unsafe)` / 配置外 `ProcessInfo` | U-09 / U-14 FAIL，exit 1 |
| 仅新增 warning（813 行测试文件） | `report` exit 0、`--gate` exit 1 |
| `--changed`（precheck） | 跳过 U-10 全仓架构门，只判改动文件，2.6s |
| `--json` | `project-check@1`：metrics + violations + summary，可被调度器聚合 |
| `--build` | `swiftw build` 通过，U-25 PASS（分钟级，只在发布前跑） |
| 检查器异常 | 捕获后 exit 2（不许当 PASS） |

**与来源输出契约的差别**：来源的 `report` 只要没有 ERROR 就退 0；本仓 `report` 对新 error 也退 1，因为评审节点要把它当门用（`dev-execution-spec` 要求「precheck 失败直接回退实现」）。WARN 只在 `--gate` 阻塞，两边一致。

### 11.8 已知限制（下次迭代）

1. 词法近似：`func` 解析不建 AST，`#if` 分支与字符串插值可能影响函数体长（这块主要交给 SwiftLint，自研只做粗粒度）。
2. 克隆块窗口 10 行：2–4 行的 helper 复制是检测盲区（来源同样承认这一点）。
3. 表结构只解析 `Migrations.swift` 与 `OutboxStore*.swift`；新加迁移文件要同步加进 `parse_tables` 的 `sources`。
4. U-20 只在数值增长时提示；文档主动改小数字不会被发现（可接受，因为改文档不会让代码变坏）。
5. ~~`project-rules.json` 与 21 份规格页仍是双源~~：2026-11-29 已收口，预算数字只留 profile，规格页只写实测快照（§12）。
6. 未接流程：`check-all.sh` 仍需手动跑；接 `make-app.sh` / 提交前钩子属于下一步。

### 11.9 运维注意

- **必须 `--no-cache`**：本机 file sandbox 拦 `~/Library/Caches`，默认缓存目录不可写（实测 `Cannot create cache ... 0.65.1`）；包装脚本已固定该参数。
- **版本固定**：规则数值随版本可能变，报告才可比。当前记录 **0.65.1**；升级视作规则集变更，走管理态并重写基线。
- **brew 安装需要更宽权限**：`/opt/homebrew` 与 `~/Library/Caches/Homebrew` 都在工作区外，workspace-write 沙箱会拒绝（已用一次 `danger-full-access` 完成安装）。
- **基线只降不升**：`--write-baseline` 只能在代码修好后收窄；为让门禁变绿而重写基线，与来源的失败信号同义。
- **尚未接入流程**：当前需手动跑 `Scripts/check-lint.sh`；接 `make-app.sh` / `swiftw test` / 提交前钩子属于下一步（提案 §8 P3），本次未动。

## 12. 预算权威收口（D7 最终版，2026-11-29）

### 12.1 审核发现的具体问题（全部为实测数字）

| 组件 | profile 预算 | 规格页原来写「当前」 | 实测 | 具体问题 |
|---|---|---|---|---|
| CMP-STORE | 1000 | 952 | **1083** | 超预算 83；规格快照落后 131 |
| CMP-DOMAIN | 800 | 759 | **835** | 超预算 35；快照落后 76 |
| CMP-SYNC | 400 | 315 | **595** | 超预算 195；快照落后 280 |
| CMP-OUTBOX-STORE | 400 | 预计 240 | **535** | 超预算 135；规格写的还是「预计」 |
| CMP-EASADAPTER | 300 | 134 | **292** | 未超但已用 97%；快照落后 158 |
| CMP-EAS | 1500 | 1150 | **1278** | 未超；快照落后 128 |
| CMP-SYNC-CONTRACT | 400 | 87 | **175** | 未超；快照落后 88，且旧 U-20 解析漏判（原文写「当前 87（…」没有「行」字） |
| CMP-OUT | 500 | 344 | **375** | 未超；快照落后 31 |
| CMP-SCN-READ | 无组件总预算 | 923（实为 `Scenes` 总量） | **285** | 口径错位：预算行描述的是共享 target，不是该组件的两个文件 |
| CMP-CLI | **无预算** | 无预算行 | **284** | 完全没上限，也不受任何门禁约束 |
| CMP-APP / CMP-PRES / CMP-ROOT | 无组件总预算 | 只有单文件上限 | 4246 / 2914 / 946 | 设计如此，靠单文件上限守；总量无上限 |

问题归纳成三条：

1. **同一份预算有两个副本**：`project-rules.json` 与 21 份规格页各写一遍（组件总预算 16 处 + 单文件上限 5 处），没有任何规则比对两者，改一边就分叉。
2. **规格页快照普遍过期**：8 个组件的「当前 N 行」与实测差 31–280 行，其中 `CMP-EASADAPTER` 差 158 行、`CMP-SYNC-CONTRACT` 差 88 行，而旧 U-20 因为要匹配「行」字还漏判。
3. **两个覆盖空洞**：`CMP-CLI` 完全没有预算；`CMP-SCN-READ` 的预算行写的是共享 target 的总量。

### 12.2 最终版做法（选 A：profile 唯一权威）

| 项 | 决定 |
|---|---|
| 预算数字 | 只写在 `Scripts/project-rules.json`；U-02 读它执行 |
| 组件规格 | 只写「唯一权威见规则文件 + 2026-11-29 实测 N 行 + 分文件明细」；不再出现 `≤N 行`/`硬上限 N 行`/`单文件 ≤N` |
| `CMP-CLI` | 补预算 400（按同类单组件 target 定的初始上限，已在配置里注明不是实测分布推出来的）；当前 284，水位 71% |
| `CMP-SCN-READ` | 组件总预算留空，改用 `targets.Scenes` 的 1200；规格页写明这层关系 |
| U-20 | 改为三条判定：缺预算行、预算数字被写回规格页、实测快照过期（容差 max(20 行, 5%)） |

### 12.3 改动清单

- 21 份组件规格的「尺寸预算」行改写：预算数字改为引用，快照统一到 2026-11-29 实测值；`CMP-CLI` 新增该行。
- `Scripts/project-rules.json`：`CMP-CLI` 增加 `budget: 400` 与 `budgetNote`。
- `Scripts/check-project.py`：`U-20` 重写（新格式解析 + 回写检测 + 缺行检测）。
- `doc/design/architecture.md`：新增 §7.4，写明三道门、预算唯一权威、基线与退出码、当前存量债务。

### 12.4 验证

| 项 | 结果 |
|---|---|
| U-20 存量 | 6 条 → **0 条**（快照与实测对齐） |
| 项目级基线 | 37 键 → **31 键**（只降不升，删掉的是 6 条已修的 U-20） |
| 回写检测 | 临时把「目标 ≤400 行」写回 `CMP-CLI` 规格 → U-20 立刻报「预算数字写回了规格页」，已复原 |
| 全门 | `check-all.sh --full --gate` 通过；U-02 现在也守 `CMP-CLI 284/400` |

边界：组件规格的**历史增量小节**仍保留写入当时的数字（17 处，例如「新增文件 ≤300 行」），它们是记录不是权威；门禁只认模块卡的「尺寸预算」行与 `project-rules.json`。

## 13. 只认脚本：文档软规则的下沉（2026-11-29）

原则：**判定只信脚本**。文档（architecture、组件规格、risks）只写「为什么」与「实测快照」；文档里出现而脚本没实现的口径，按「待补的脚本缺口」处理，不再当作可引用的规则。

### 13.1 本轮下沉的 7 条（原来是散文）

| 规则 | 原本文档位置 | 判定方式 | 首次运行抓到的问题 |
|---|---|---|---|
| U-29 目标扇出 | architecture §2.5「预算」列 | Package.swift 声明依赖数 vs 配置的 fanout 预算；组合根豁免 | 无越界（Scenes 7/8 压线） |
| U-30 依赖与目标白名单 | §2.4 禁止边、各组件规格「不新增 target/依赖」 | 新 target / 外部依赖 / 版本钉住必须先在配置登记 | 无越界（GRDB.swift 7.12.0 exact 已登记） |
| U-31 规格页入口引用 | 各组件规格「入口：」行 | 引用的文件与符号必须存在 | **2 处真漂移**：`MailGateway` 已迁 `CMP-SYNC-CONTRACT`、`WBXML` 已改名 `WBXMLCodec` |
| U-32 单独运行命令 | 各组件规格「单独运行」行 | `Scripts/*` 存在；`--filter` 指向真实测试 target 或测试类型 | **4 条死命令**：`MeetingStoreTests`/`CalendarSceneTests`/`WBXMLTests` 是套件类型（已放宽为合法）、`OutboxStoreTests` 根本不存在 |
| U-33 数据所有权（SQL 落点） | architecture §5「数据所有权」、§2.4 | 存储组件之外不得出现 `execute(sql:`/`DatabaseQueue(`/`SELECT`/`CREATE TABLE` 等 | 无越界（存储组件内 31/31/6 处由白名单放行） |
| U-34 规格字段完整性 | doc-layout-spec「组件规格缺数据所有权/预算/单独运行」 | 每份组件规格必须有这三类字段（同义词容忍） | 1 处：`CMP-CLI` 缺「单独运行」 |
| U-35 文档契约 | doc-layout-spec 的 frontmatter 规则 | `doc/design/**` 的 layer/status/updated；组件规格 `component` 与目录一致；场景卡 `flow`/`scenario` 与路径一致 | 无违例（54 份文档全过） |

### 13.2 顺带修掉的真问题

- `CMP-DOMAIN` 入口还写着已经迁走的 `MailGateway`；`CMP-EAS` 入口写着不存在的 `WBXML` 类型 —— 都已按实际符号改正。
- `CMP-OUTBOX-STORE` 的「单独运行」是死命令，且它 **535 行没有任何直接测试**（`OutboxStore` 在 Tests 里零引用）——已改为真实命令并登记 **R78**。
- `CMP-CLI` 补「单独运行」；`risks.md` 更新到 2026-11-29 并追加变更记录。

### 13.3 仍不交给脚本的（有意为之）

契约语义与不变量、冷热路径设计与资源隔离、事务边界、删除测试、命名可读性、「这段改动是否属于本任务」。这些进工序 `review.md` 的四档裁决，机器只给 PASS/FAIL 信号，不给结论。

### 13.4 验证

- 7 条新规则全部做了**负向验证**：注入违规后 `check-project.py` 必须 exit 1 并命中对应规则，验证后自动还原（U-29 压预算、U-30 删登记、U-31 加假符号、U-32 改假 filter、U-33 塞 SQL、U-34 删字段、U-35 删 status，逐条 OK）。
- 发现并修掉一个自研 bug：U-33 第一版在**剥离字符串后**才扫 SQL，而 SQL 正住在 Swift 字符串里，导致永远 0 命中；改为只剥注释。
- 基线仍为 31 键（新规则在修正文档后无新增），`check-all.sh --full --gate` 通过。
