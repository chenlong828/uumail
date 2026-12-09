---
layer: works
module: mail
scope: project:uumail
status: active
updated: 2026-12-09
---

# 评审与裁决：W-REFACTOR-02 + REQ-0047（P2 实现，P1 结构）

定级：`W-REFACTOR-02` **P1**（新增组件/改组件归属/跨组件事务边界，2026-12-09 发起人选择「先拆分再修」即批准）；`REQ-0047` **P2**（存储组件行为变化，不改 schema/依赖/target）。按 P1/P2 要求出 blocker / decision now / verified sound / hold 四档。

## Blocker

无。

## Decision now（已落文档 + pinning test）

| # | 决定 | 依据 | 落点 |
|---|---|---|---|
| D1 | `sync_state` 不随账号/文件夹拆走：表仍归 `CMP-STORE`，文件夹游标由 `FolderStore.applyFolderSnapshot` 在同一事务里调 `MailStore.upsertSyncKey` 写入 | 游标同时服务消息批次与文件夹快照；拆表会引入第二写入口或跨组件事务 | `CMP-ACCOUNT-STORE/spec.md` 数据所有权、`CMP-STORE/spec.md` 设计增量；`MailStoreTests.applySnapshot`/`idempotentUpsert` 钉住「文件夹 + key 同事务」 |
| D2 | 启动维护在 `MailStore.init` 里执行且用 `try?` 兜底：维护失败不阻止打开库，下次启动重试 | 空间回收是冷路径的尽力而为，不能把可用的库变成打不开的库 | `CMP-STORE/spec.md` 设计增量；`StorageMaintenanceTests.maintenanceCompactsTheFile` 与反例 `healthyLibraryIsLeftAlone` |
| D3 | `resetCollection` 不删 `attachments` 行 | 保留 `cache_path` 让重同步后的消息继续复用缓存文件（文件路径确定性查找兜底） | `CMP-STORE/spec.md` 设计增量；`StorageMaintenanceTests.resetDropsSearchRowsOfTheFolderOnly` 断言附件行保留 |
| D4 | 回收顺序固定为「删孤儿 → FTS `optimize` → 空闲页超 4 MB 才 `VACUUM`」 | 只 VACUUM 不 optimize 会让文件变大（2026-12-09 实测 69.3 MB → 71.7 MB） | `MailStore+Maintenance.swift` 注释与 `StorageMaintenanceTests.maintenanceCompactsTheFile`（阈值 0 时页数下降、`integrity_check = ok`） |

## Verified sound（已查，不改）

- **搜索正确性不受孤儿影响**：`searchLocal` 的 FTS 路径 `JOIN messages`，孤儿索引对用户不可见；清理前后 `MATCH '周例会'`/`'uumail'` 命中数一致（12/5，副本实测）。
- **既有回归全绿**：521 tests / 89 suites，含 `MailStoreTests`（账号/文件夹/批次/正文/附件/搜索/迁移）、`ScenesTests`、`SyncEngineTests`、`CompositionTests`、`PresentationTests`。
- **架构 4 门**：import 白名单（新组件只 import Foundation/GRDB/MailDomain）、场景互调、`AppComposition` 193/200、组合根无业务 switch。
- **项目规则**：`check-project.py --changed` 0 新增 error；`U-02` 的 `CMP-STORE` 1083→996 出清；`U-31`/`U-32`/`U-34` 对新组件规格校验通过；`U-33` SQL 全在 `Sources/MailStore/`。
- **SwiftLint**：基线 46→43 条（收窄，无新增）；`MailStore.swift` 的三条既有违规随拆分缩小（file/type/function body），已按「管理态只收窄」重写基线并逐条 diff 确认无新键。

## Hold（不阻塞，已转待办/登记）

| # | 事项 | 为什么不阻塞 | 去向 |
|---|---|---|---|
| H1 | `CMP-HTML` 439/420 存量 `U-02` error | 非本工序改动（工作区未触碰 `HTMLSupport`），全量门在本工序开始前已是红 | 登记在 `plan/risk`/`architecture` 债务清单，等其 owner 收口 |
| H2 | 附件缓存里 86 个孤儿文件（19.9 MB）不回收 | 在 2 GB「最旧优先」上限内，属既定策略；文件级 GC 会引入「下载中误删」风险 | `plan/risks.md` R12 既有接受项；`REQ-0047` 非目标 |
| H3 | 首次压缩 69 MB 库的启动耗时未做真机人工评估 | 本机一次性 VACUUM 实测在亚秒级，之后每次启动只付毫秒级清理 | `roadmap.md` W-M3-29 发布前人工项 |
| H4 | 3 个月保留期清理仍未实现（Q1/R76） | 本次只落地级联样板，保留期是独立需求 | `plan/open-questions.md` Q1、`risks.md` R76 |

## 结论

**通过**（blocker 0 / decision 4 已落测试 / verified 5 项 / hold 4 项）。
