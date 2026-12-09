---
layer: works
module: mail
scope: project:uumail
status: active
updated: 2026-12-09
---

# W-REFACTOR-02 + W-M3-29 账号/文件夹存储拆分与本地库空间回收

## 需求

- `W-REFACTOR-02`（结构，P1）：按 `plan/roadmap.md` 的既定方向，把 `accounts`/`folders`/`device_profiles` 的物理读写从 `CMP-STORE` 拆出，成立 `CMP-ACCOUNT-STORE`；`CMP-STORE` 保留同名门面方法，调用方零改动。
- `REQ-0047`（quality）：本地库不因网关重同步而无限膨胀；打开库时自动回收历史垃圾与磁盘空间。

两项在 2026-12-09 由发起人选择「先跑 W-REFACTOR-02 拆分再修」，回收范围选择「启动时按空闲页阈值自动 VACUUM」。

## 背景（实测，2026-12-09）

`~/Library/Application Support/uumail/mail.sqlite` 69.3 MB，其中 3.0 MB 是真实数据：

- `messages` 269 行，`messages_fts` 索引 4 850 文档 → **4 581 条孤儿索引**，影子表占 62.5 MB（90%）。
- `attachments` 1 502 行中 1 182 行的邮件已不存在；附件缓存 36 MB 中 19.9 MB 属已删邮件（2 GB 上限内，按既有策略淘汰）。
- 根因：`MailStore.resetCollection` 只删 `messages`/`message_bodies`/`sync_state`，不删 `messages_fts`；网关返回 Sync 状态 3/4 时每整夹重同步一次，就留下约 250 条孤儿索引（≈3 MB），永不回收。
- 生成机制已由 `task-spaces/20261209-1510-storage-leak/design.md` §1 证据固定：30 天写入过 4 850 封、现存 269 封，FTS 行无一条被删。

## 验收

- `SCN-0034` 的 `T-SCN-0034-01..04`（3 正 1 反）全绿并转 `verified`。
- `CMP-STORE` 实测行数回到预算内（目标 < 1 000 行），`U-02` 不再需要基线吸收。
- `CMP-ACCOUNT-STORE` 规格、数据所有权、预算与单独运行入口齐备；`U-31`/`U-32`/`U-34` 通过。
- 全量 `./Scripts/swiftw test` 全绿；`bash Scripts/check-architecture.sh` 4/4；`check-project.py --changed` 无新增问题。
- `REQ-0047` 转 `delivered`；本机真实库备份后由新实现压回约 3 MB（含 `integrity_check = ok`）。

## 任务表

| 任务 | 类型 | 组件 | 依赖 | 状态 | 出口 / 装载清单 |
|---|---|---|---|---|---|
| `T-1209-06` | `design` | — | — | 已完成（2026-12-09） | 本目录 `design.md`：根因证据、拆分边界、事务边界、回收规则、候选方案、定级；`REQ-0047` 与 `SCN-0034` 落卡。装载：`CMP-STORE`/`CMP-OUTBOX-STORE` 规格、`architecture.md` §2/§10、`project-rules.json` |
| `T-1209-07` | `change` | `CMP-ACCOUNT-STORE`（新） | `T-1209-06` | 已完成（2026-12-09） | `AccountStore.swift`/`FolderStore.swift`：账号与文件夹读写主体；`AccountStoreTests`。装载：`CMP-STORE/spec.md` 账号/文件夹节、`Migrations.swift`、`Values.swift`、`MailStoreTests` |
| `T-1209-08` | `change` | `CMP-STORE` | `T-1209-07` | 已完成（2026-12-09） | `MailStore` 改委托、`applyFolderSnapshot`/`discardAccount` 保留同事务；组件行数回预算；既有 `MailStoreTests` 全绿。装载：`MailStore.swift`、`SyncStoreConformance.swift`、`MailStoreTests.swift` |
| `T-1209-09` | `change` | `CMP-STORE` | `T-1209-08` | 已完成（2026-12-09） | `resetCollection` 级联 FTS；`runStorageMaintenance`（孤儿清理 + optimize + 阈值 VACUUM）在打开库时执行；`StorageMaintenanceTests`。装载：`MailStore.swift`、`Migrations.swift`、`MailStoreTests` |
| `T-1209-10` | `verify` | — | `T-1209-09` | 已完成（2026-12-09） | `T-SCN-0034-01..04` 逐条执行；全量测试、架构 4/4、项目门 `--changed`；`SCN-0034` 转 `verified` |
| `T-1209-11` | `doc` | — | `T-1209-10` | 已完成（2026-12-09） | `CMP-ACCOUNT-STORE` 规格、`CMP-STORE` 增量、`architecture`、`roadmap`、`REQ-0047`、`README`、规则与基线 |
| `T-1209-12` | `release` | — | `T-1209-11` | 已完成（2026-12-09） | `make-app.sh`；备份后用新实现清理本机真实库并验证 69.3 MB → 约 3 MB；`dist/build-info.txt` 重写 |

## 装载清单

- 需求：`doc/requirements/REQ-0047-local-store-hygiene.md`（本次落卡）
- 场景：`doc/design/scenarios/mail/receive/storage-hygiene/scenario.md`（`SCN-0034`）
- 规格：`doc/design/components/CMP-STORE/spec.md`、新建 `doc/design/components/CMP-ACCOUNT-STORE/spec.md`
- 规则：`Scripts/project-rules.json`、`Scripts/project-baseline.json`、`Scripts/check-project.py`（U-02/U-20/U-31/U-32/U-33）
- 代码：`Sources/MailStore/*`、`Tests/MailStoreTests/*`
- 候选方案过程中的副本实验：`task-spaces/20261209-1510-storage-leak/design.md` §1（实测数字）
