---
layer: design
module: store
status: active
updated: 2026-12-09
component: CMP-ACCOUNT-STORE
---

# CMP-ACCOUNT-STORE 账号与文件夹存储组件规格

## 模块卡

- 状态：`active`（2026-12-09 由 `W-REFACTOR-02` 落地）
- 单元：组件（L1a 数据服务；住 `MailStore` target，**不新增 target**）
- 层 / 类型：L1a；数据
- 业务价值：把账号与文件夹的物理读写从已经顶在预算线上的 `CMP-STORE` 剥出来，让一条表域只有一个写入口、每个存储组件各自守行数预算；没有它，`REQ-0047` 的空间回收修复只能在超限组件上继续加行。
- 负责 X：`accounts`、`device_profiles`、`folders` 三张表的行级读写——账号创建/列举/读取/改邮箱地址/置 ready/回滚删除，文件夹快照的 upsert 与软删。
- 不负责 Y：消息、正文、附件、搜索索引、outbox、投递状态机（分别归 `CMP-STORE`/`CMP-OUTBOX-STORE`/`CMP-OUT`）、schema 与迁移（仍由 `MailStore` 的 `MailStoreMigrations` 注册）、UI。
- 内部逻辑：所有方法跑在共享的 `DatabaseQueue` 上；`applyFolderSnapshot` 把「文件夹行 + 文件夹 SyncKey」放在同一事务并拒绝未知账号；`discardAccount` 保留「非空账号拒删」并清掉该账号的同步游标。
- 拥有的数据：`accounts`、`device_profiles`、`folders`（唯一写入口）；`sync_state` 仍归 `CMP-STORE`，本组件只在 `applyFolderSnapshot` 的事务里调 `MailStore.upsertSyncKey` 写 `collection='folders'` 一行。
- 变化轴：账号/文件夹的存储形态；如未来换引擎只改本组件与 `MailStoreMigrations`。
- 公开契约：`CMP-ACCOUNT-STORE#createAccount`、`#accounts`、`#account`、`#updateAccountAddress`、`#markAccountReady`、`#discardAccount`、`#folders`、`#applyFolderSnapshot`
- 入口：`Sources/MailStore/AccountStore.swift#AccountStore`、`Sources/MailStore/FolderStore.swift#FolderStore`
- 依赖：`MailDomain`（`AccountID`/`NewAccount`/`Folder`）、GRDB（`DatabaseQueue`）。扇出 2。
- 冷热：冷（启动、配置页、文件夹同步、失败回滚），与 UI 热读共享同一队列但事务短。
- 尺寸预算：唯一权威见 `Scripts/project-rules.json`（组件 `CMP-ACCOUNT-STORE`）；2026-12-09 实测 239 行（`AccountStore` 126 + `FolderStore` 113）。
- 单独运行：`./Scripts/swiftw test --filter AccountStoreTests`
- 删除测试：删掉后账号/文件夹 SQL 回到 `MailStore`，后者重新超预算，且一个组件同时拥有三组无业务关联的表 → 复杂度集中，是真边界。

## 契约卡：AccountStore / FolderStore v1

- 签名（摘要）：

  ```swift
  public final class AccountStore {
      public init(queue: DatabaseQueue)
      public func createAccount(_ draft: NewAccount) throws -> AccountID
      public func accounts() throws -> [AccountID]
      public func account(_ id: AccountID) throws -> (displayName: String, address: String, host: String)?
      public func updateAccountAddress(_ id: AccountID, address: String) throws
      public func markAccountReady(_ id: AccountID) throws
      public func discardAccount(_ id: AccountID) throws
  }

  public final class FolderStore {
      public init(queue: DatabaseQueue)
      public func folders(account id: AccountID) throws -> [StoredFolder]
      public func applyFolderSnapshot(
          account id: AccountID, folders incoming: [MailFolder],
          removedServerIDs: [String] = [], syncKey: String
      ) throws
  }
  ```

- 不变量：
  - `createAccount` 写入即 `state='draft'`，由 `markAccountReady` 翻转；未知账号的 `updateAccountAddress`/`markAccountReady` 报 `accountNotFound`。
  - `applyFolderSnapshot`：未知账号、空 `serverID` 一律拒绝；文件夹 upsert/软删与 `sync_state('folders')` 同事务，任一步失败整批回滚、key 不推进；同键重复写不产生第二行。
  - `discardAccount`：账号仍有 `messages` 时拒绝（`accountNotEmpty`）；空账号删除 `sync_state` 游标与 `accounts` 行，`folders`/`device_profiles` 走外键级联。
- 错误模式：`MailStoreError.accountNotFound`/`.accountNotEmpty`/`.invalidFolder`/`.database`，与拆分前逐字一致。
- 并发 / 顺序：与 `MailStore` 共享同一 `DatabaseQueue`，不并发打开第二个连接；跨进程依赖 SQLite 事务。
- 一致性 / 可见性：提交后立即可见；`MailStore` 门面已删除，调用方直接持有本组件的实例。

## 数据所有权

| 实体 | 唯一写入口 | 写契约 | 读方 | 一致性 |
|---|---|---|---|---|
| accounts | CMP-ACCOUNT-STORE | `createAccount`/`updateAccountAddress`/`markAccountReady`/`discardAccount` | CMP-ROOT、CMP-SCN-ACCOUNT、CMP-OUT | 强 |
| device_profiles | CMP-ACCOUNT-STORE | 仅随 `accounts` 外键级联（当前无运行时写入） | — | 强 |
| folders | CMP-ACCOUNT-STORE | `applyFolderSnapshot` | CMP-SYNC、CMP-SCN-READ、CMP-SCN-COMPOSE | 强（与文件夹游标同事务） |
| sync_state（`collection='folders'`） | CMP-STORE（表所有者） | `applyFolderSnapshot` 事务内调 `upsertSyncKey` | CMP-SYNC | 强 |

## 验证计划

| 维度 | 证明方式 |
|---|---|
| 契约不变量 | `AccountStoreTests`：账号 round-trip、未知账号报错、文件夹快照排序、回滚删除清空账号/文件夹/游标 |
| 事务与回滚 | `MailStoreTests` 的 `applyFolderSnapshot`/`idempotentUpsert`/`softDelete`/`unknownAccount` 用例（门面删除后直接打本组件） |
| 失败/降级 | 未知账号、空 `serverID`、非空账号拒删 |
| 兼容性 | `SyncStore` 的 `folders`/`applyFolderSnapshot` 仍由 `MailStore` 满足（改为委托），`SyncEngine` 零改动 |
| 依赖 | 门 1：只 import `Foundation`/`GRDB`/`MailDomain` |

## 设计增量：W-REFACTOR-02 拆分（2026-12-09）

- 范围：`accounts`/`device_profiles`/`folders` 三张表的物理读写；`MailStore` 删除全部账号/文件夹门面方法，调用方改为持有 `store.accountStore`/`store.folderStore`。
- 刻意不拆：`sync_state`（同时承载消息游标与文件夹游标，消息游标必须与批次同事务）；schema 与迁移（仍由 `MailStoreMigrations` 注册，与 `CMP-MEETING-STORE`/`CMP-OUTBOX-STORE` 同约定）。
- 拆分后 `MailStore` 的行数从 1 083 降到 996（含新 `MailStore+Maintenance.swift`），`CMP-STORE` 回到预算内；`SyncStore` 协议由 `SyncStoreConformance` 委托给本组件。
- 回退：把两个文件的内容并回 `MailStore.swift` 并恢复门面即可；无 schema 变更、无数据迁移。
