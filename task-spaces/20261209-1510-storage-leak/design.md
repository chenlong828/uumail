---
layer: works
module: mail
scope: project:uumail
status: active
updated: 2026-12-09
---

# 设计：账号/文件夹存储拆分（W-REFACTOR-02）与本地库空间回收（REQ-0047）

## 1. 现状与根因证据

本机 `mail.sqlite`（2026-11-09 建库，2026-12-09 取证）的分布：

| 事实 | 实测 |
|---|---|
| 文件 | 69,341,184 B（16 929 页 × 4 096） |
| `messages` | 269 行（收件箱 250 + 发件箱 19） |
| `messages_fts` 文档 | 4 850（`docsize` 行数），即 4 581 条无对应 `messages.rowid` 的孤儿 |
| FTS 影子表 | 62.5 MB（90.2%）；`freelist` 仅 4.86 MB |
| `messages.rowid` | 1…4 850 曾全部写入，现只剩 4 320…4 588 |
| `attachments` | 1 502 行，其中 1 182 行无对应邮件；86 个缓存文件（19.9 MB）属已删邮件 |

写入路径：`SyncEngine.syncRound` 在网关返回 Sync 键失效（状态 3/4）时调用 `MailStore.resetCollection`（`Sources/SyncEngine/SyncEngine.swift#syncRound`），后者只删 `message_bodies`、`messages`、`sync_state`（`Sources/MailStore/MailStore.swift#resetCollection`），**不删 `messages_fts`**；整夹重建后新邮件拿新 rowid 再写一份索引。30 天约 18 次整夹重建 → 66 MB 死索引，按当前节奏约 2.2 MB/天、800 MB/年。

副本实验（`/tmp/uumail-leak-check/`，均为本机库快照）：

- 只 `VACUUM`：69.3 MB → **71.7 MB**（孤儿段仍是活数据，反而变大）。
- `DELETE` 孤儿 FTS + `optimize` + `VACUUM`：69.3 MB → **3.0 MB**；清过的库 `integrity_check = ok`，269 条真实索引保留，`MATCH '周例会'`/`'uumail'` 命中数与清理前一致（12/5）。
- 孤儿 `attachments` 行一并删除后：→ **2.35 MB**。
- 上述三条 DELETE + `optimize` 可在**同一事务内**完成（已实测），`VACUUM` 必须在事务外。

## 2. 工作项 A：W-REFACTOR-02 拆分（P1）

`CMP-STORE` 实测 1 083 行，预算 1 000，基线 1 083；`U-02` 规定改动组件超预算即失败且基线只降不升。修复本身净增约 15 行，无法在现有预算内落地。候选方案：

| 方案 | 内容 | 结论 |
|---|---|---|
| A 拆分（本次采纳） | `accounts`/`folders`/`device_profiles` 的物理读写拆到新组件 `CMP-ACCOUNT-STORE`（同 `MailStore` target、同一 `DatabaseQueue`），`CMP-STORE` 保留同名门面方法 | 与 `W-REFACTOR-03`（meetings/outbox 拆分）同构；调用方零改动；实测可释放约 180 行 |
| B 改预算 | `CMP-STORE` 预算 1 000 → 1 100、基线随实测更新 | 否决（发起人 2026-12-09 选择 A）；与 2026-11-24「不上调预算、先拆分」的既有决定冲突 |
| C 全量改调用点 | 新组件公开 `accounts()`/`folders()`，全仓 ~110 处调用点改名 | 否决：跨 8 个组件与 20 个测试文件的机械 diff，风险与收益不匹配 |

**边界与契约**

- `CMP-ACCOUNT-STORE` 拥有 `accounts`、`device_profiles`、`folders` 三张表的读写；表仍由 `MailStoreMigrations` 创建（与 `CMP-OUTBOX-STORE` 同约定）。
- `sync_state` **不拆**：它同时承载消息游标与文件夹游标，且游标必须与批次/快照同事务（`applySyncBatch`、`applyFolderSnapshot`、`resetCollection`）。文件夹游标的写入仍由 `CMP-STORE` 在 `applyFolderSnapshot` 的同一事务里完成；所有权按 `collection` 记在 `CMP-STORE`。
- `MailStore` 保留 `createAccount`/`accounts`/`account`/`updateAccountAddress`/`markAccountReady`/`discardAccount`/`folders(account:)`/`applyFolderSnapshot` 八个门面方法，内部委托新组件；公开契约（`SyncStore` 协议、场景调用）不变。
- 事务边界：`MailStore` 是事务所有者，在 `dbQueue.write { db in ... }` 内调用新组件的 `internal` 方法（接收 `Database`，同 target 可见），与 `CMP-MEETING-STORE` 的 `upsertMeeting(_ db:)` 完全同构。
- `discardAccount` 的「非空账号拒删」检查仍留在 `CMP-STORE`（它拥有 `messages`）：同一事务内先查 `messages`，再删 `folders`/`sync_state`/`accounts`。

**行数预算**：新组件约 185 行（预算 250）；`CMP-STORE` 预计 1 083 − 180 + 25 ≈ 930，加维护文件约 975，回到 1 000 以内。

## 3. 工作项 B：REQ-0047 空间回收

**根因修复**：`resetCollection` 在同一事务里先 `DELETE FROM messages_fts WHERE rowid IN (SELECT rowid FROM messages WHERE account_id = ? AND folder_id = ?)`，再删消息行。

**启动维护**（冷路径，在 `MailStore.init` 迁移之后执行；可用 `runStorageMaintenance(vacuumThresholdBytes:)` 单独触发）：

1. 事务内：删 FTS 孤儿（`rowid NOT IN (SELECT rowid FROM messages)`）、删无邮件的 `attachments` 行、删无邮件的 `message_bodies` 行、`INSERT INTO messages_fts(messages_fts) VALUES('optimize')`。
2. 事务外：`freelist_count * page_size > 4 MB` 时 `VACUUM`（阈值可注入，默认 4 MB）。

**为什么删附件行不丢缓存**：附件缓存文件路径由 `AttachmentRef.fileReference + displayName` 决定（`FileAttachmentFiles.fileURL`），下载入口先按路径查文件（`ReadScene.downloadAttachment`），不依赖 `attachments.cache_path` 是否存在；行被清掉后文件仍在，命中即复用，只在行重建前 `cachePath` 显示为空。

**为什么必须 optimize 再 VACUUM**：只 VACUUM 会把文件变大（§1 实测）；`optimize` 合并 FTS 段并释放页，VACUUM 才有意义。

**失败语义**：启动维护是尽力而为——`init` 里用 `try?` 调用，失败不阻止打开库（下一次启动重试，没有「已完成」标记）。单独调用时错误照常抛出。

**阈值选择的代价**：健康库（约 3 MB）空闲页远低于 4 MB，每次启动只付 3 条 `DELETE` + 1 条 `optimize`（毫秒级）；只有发生过大删除/历史垃圾的库才付一次 VACUUM（本机实测 69 MB → 2.35 MB）。

**文件缓存不回收**：86 个孤儿文件在 2 GB 上限内，由既有「最旧优先」策略淘汰（`2026-11-09-attachment-cache-cap.md`），本次不引入文件级 GC，登记为已知接受项。

## 4. 定级与确认记录

- `W-REFACTOR-02`：**P1**（新增组件、改组件归属、跨组件事务边界）。2026-12-09 发起人选择「先跑 W-REFACTOR-02 拆分再修」，即批准本次拆分；边界与事务方案按本文 §2 落地。
- `REQ-0047`：**P2**（存储组件行为变化：硬删级联与启动维护属兼容性行为变化，不改 schema、不改依赖）；2026-12-09 发起人选择「启动时按空闲页阈值自动 VACUUM」。
- 不新增 target、不新增依赖、不改 schema（v13 不变）；`U-33`（SQL 只允许 `Sources/MailStore/`）不破。

## 5. 验证计划

| 维度 | 证明 |
|---|---|
| 契约不变量 | 复位后 FTS 行数 == 消息行数；其他文件夹索引不受影响；`applyFolderSnapshot`/`discardAccount` 的事务与回滚不变 |
| 根因回归 | `T-SCN-0034-01`：重同步后无孤儿索引，搜索不再命中被清空文件夹的邮件 |
| 历史垃圾 | `T-SCN-0034-02`：旧库（直接 SQL 制造孤儿）重新打开后被清理，live 数据与搜索不受影响 |
| 空间回收 | `T-SCN-0034-03`：碎片化库在维护后文件显著变小且 `integrity_check = ok` |
| 反例 | `T-SCN-0034-04`：健康库不 VACUUM（页数不变）、维护不删有效附件行与正文 |
| 架构 | 4 门 + `U-31`/`U-32`/`U-34` 规格字段与入口符号；`U-02` 预算回落 |

## 6. 风险与回退

- 拆分风险：门面方法委托写错 → 既有 `MailStoreTests`（账号/文件夹用例）全部保留，逐条回归；`AccountStoreTests` 直测新组件。
- VACUUM 风险：事务外执行、需要独占；只在打开库时跑，单进程；失败被 `try?` 兜住，不影响使用。
- 回退：拆除分只需把两个文件的内容并回 `MailStore.swift`；回收逻辑是 `init` 里一行调用，删除即回退；两者都不改 schema，无数据迁移负担。
