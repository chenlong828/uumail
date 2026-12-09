---
layer: design
module: mail
status: verified
updated: 2026-12-09
flow: mail/receive
scenario: SCN-0034
---

# SCN-0034 本地库空间回收与重同步孤儿清理

**结果**：网关返回 Sync 状态 3/4 触发整夹重建后，被清空文件夹的搜索索引随消息行一起删除，库里不留无主索引，其他文件夹的搜索结果不受影响；重新打开数据库时，历史遗留的孤儿搜索索引、附件元数据与正文被清掉，live 邮件仍可搜索、附件元数据与正文保持不动；碎片化库在打开时把空闲页还给磁盘，`integrity_check` 仍为 `ok`；健康库不触发 `VACUUM`，文件页数与有效数据不变。

## 入口

- `CMP-STORE#resetCollection`（`Sources/MailStore/MailStore.swift#resetCollection`，同一事务删索引 + 消息 + 游标）
- `CMP-STORE#runStorageMaintenance`（`Sources/MailStore/MailStore+Maintenance.swift#runStorageMaintenance`；`MailStore.init` 在迁移后调用，失败不阻止打开）
- `CMP-ACCOUNT-STORE`（本次拆分后 `MailStore` 的账号/文件夹调用面；本场景不改其行为）

## 运行序

流程 `F-RECEIVE-02`（同步的复位分支）与打开库维护（本场景新增，不另立流程 ID）：

1. `SyncEngine` 收到 `Sync/Status=3/4`（`syncKeyInvalid`）→ `resetCollection(account, folder)`。
2. `resetCollection` 在一个事务内按顺序执行：删 `message_bodies`（该夹）→ 删 `messages_fts`（`rowid IN (SELECT rowid FROM messages WHERE account_id=? AND folder_id=?)`）→ 删 `messages`（该夹）→ 删 `sync_state`（该集合）。任一步失败整批回滚、key 不推进。
3. 同一轮同步按 key `0` 重建该夹：消息重新 upsert，`reindexMessage` 按新 rowid 写入新的索引行；其他文件夹的消息与索引行完全不动。
4. 用户再次打开应用 → `MailStore.init` 完成迁移后调用 `runStorageMaintenance()`：事务内删 `messages_fts` 孤儿（`rowid NOT IN messages`）、删无邮件的 `attachments` 行、删无邮件的 `message_bodies` 行、`INSERT INTO messages_fts(messages_fts) VALUES('optimize')`。
5. 事务提交后读 `freelist_count * page_size`；超过阈值（默认 4 MB）→ `VACUUM`，把空闲页还给文件系统；未超过 → 不动文件。
6. 搜索、列表、附件读取走既有契约：`searchLocal` 仍 JOIN `messages` 且过滤软删，附件下载仍先按确定性路径查缓存文件。

失败路径：

- 维护失败（锁冲突、磁盘满、`VACUUM` 失败）→ `MailStore.init` 用 `try?` 兜住，库照常打开；下一次启动重试，因为没有「已完成」标记，也不会重复删除 live 行。
- 清理期间进程被杀 → 事务回滚，库里没有半删状态；`VACUUM` 是原子的，失败保留原文件。
- 附件缓存文件：行被清掉后文件仍在，下载入口按 `fileReference + displayName` 的确定性路径命中并复用，不重复下载。
- 网关在重建轮再次返回 3/4 → `SyncEngine` 的 `rebuilt` 门禁止同一轮二次复位，按既有失败路径收敛。

## 不可变引用

- `resetCollection` 的「同一事务」语义与 `sync_state` 游标推进规则不变；附件行仍不在复位时删除（保留 `cache_path` 与缓存文件复用）。
- `searchLocal` 的 `messages_fts MATCH` + `JOIN messages` + `deleted_at IS NULL` 过滤、2 字 LIKE 回退不变；孤儿索引对用户不可见，本次只清空间。
- 软删语义不变：同步删除仍只 `deleted_at`，不物理删行；本场景的清理只针对「没有消息行」的数据。
- 附件缓存 2 GB 上限与「最旧优先」淘汰不变（`2026-11-09-attachment-cache-cap.md`）；本次不引入文件级 GC。
- `MailStore` 仍是本地库唯一写入口；不新增 target、依赖、schema（仍 v13）。
- `CMP-ACCOUNT-STORE` 的账号/文件夹读写与 `SyncStore` 契约不变（`W-REFACTOR-02` 只换持有者，不改行为）。

## 测试

L1（`./Scripts/swiftw test --filter StorageMaintenanceTests`，全部通过）：

| ID | 类型 | 方案 | 可执行 ID |
|---|---|---|---|
| `T-SCN-0034-01` | 正 | 两夹各写消息并搜索命中；`resetCollection` 后被复位夹的搜索结果清空、FTS 行数从 3 变 1、另一夹仍命中；附件缓存行保留 | `StorageMaintenanceTests.resetDropsSearchRowsOfTheFolderOnly` |
| `T-SCN-0034-02` | 正 | 文件库写入 2 封（放过正文与附件）后直接删 1 行消息模拟旧 bug；重开库后该夹只剩 1 条索引、孤儿附件行与正文被清、live 邮件仍可搜、live 附件行保留 | `StorageMaintenanceTests.legacyOrphansAreDroppedOnOpen` |
| `T-SCN-0034-03` | 正 | 40 封带长摘要的消息写入后删掉全部消息行（索引留 40 条）；`runStorageMaintenance(vacuumThresholdBytes: 0)` 后索引 0 条、页数下降、空闲页低于默认阈值、`PRAGMA integrity_check = ok` | `StorageMaintenanceTests.maintenanceCompactsTheFile` |
| `T-SCN-0034-04` | 反 | 健康库（2 封 + 附件 + 正文）用默认阈值维护：页数不变（不 VACUUM）、空闲页低于阈值、搜索仍命中 2 条、附件行与正文原样 | `StorageMaintenanceTests.healthyLibraryIsLeftAlone` |

回归：`SCN-0003`（重同步路径）、`SCN-0009`（删除语义）由全量 `./Scripts/swiftw test` 覆盖，不退化。
