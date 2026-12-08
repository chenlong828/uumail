# REQ-0045 认证失效重认证：设计提案

- 日期：2026-12-08
- 状态：提案（P1，待人工确认 D1–D3 后冻结）
- 输入：`REQ-0045`（accepted）、2026-12-08 三项人工确认口径
- 关联场景：新建 `SCN-0032`（`mail/access/credential-recovery`，待落卡）；`SCN-0001`/`SCN-0003`/`SCN-0006`/`SCN-0031` 增量断言

## 1. 已确认口径

1. 弹窗只补密码；服务器地址、账号、设备 ID 只读。
2. 取消/稍后后本轮不再自动弹；状态栏错误行保留「重新输入密码…」入口，手动刷新可再弹。
3. 认证成功后自动补发因 `authFailed` 落成 `failed_permanent` 的发件，并立即补一轮草稿同步。

## 2. 现状事实（本次设计的地基）

- 凭据只在启动时读一次：`AppComposition.make` → `ConfigurationSource.serverConfiguration`；`gatewayFactory` 闭包把 `ServerConfiguration` 烘进 `EASConfiguration`，`EASClient` 的 `configuration` 是 `let`。运行期改 Keychain 不生效。
- 失败语义分裂：读 401 → `authFailed`；`Sync` 写命令（标记已读/删除/草稿写）401 → `deviceNotRegistered`；`SendMail` 401 → `authFailed`（pinned）。
- 自动刷新一停到底：`SyncScene.performRefresh` 对 `authFailed` 置 `autoRefreshPaused`，`startAutoRefresh` 的流随即结束；`MailboxViewModel` 把 `autoRefreshTask` 置 nil。之后只有工具栏手动刷新还能发请求，且用的仍是内存里的旧密码。
- 发信失败不可见：`authFailed` 属永久失败，`Outbox` 落 `failed_permanent`；`claimOutbox` 不领永久失败行，重启也不补发；`ComposeScene.retry`/`Outbox.retry` 存在但无 UI 入口。
- 草稿同步错误被调用方丢弃（`_ = await syncScene.syncDrafts()`）。
- 应用内没有重配入口：`route` 在构造时确定，只有 `connect()` 会切回配置页，而它只在无账号/bootstrap 时调用。
- `~/.uumail.env` 优先于 Keychain；该文件存在时，只更新 Keychain 会在重启后回到旧密码。

## 3. 波及面

| 组件 | 改动 | 契约影响 |
|---|---|---|
| `CMP-EAS` | 运行期可替换密码；401 归类辅助 | `EASClient` 公共初始化/属性（兼容扩展优先）；写 401 语义（本次讨论核心） |
| `CMP-EASADAPTER` | 写路径 401 的归类（若选探测方案） | `MailWriteGateway` 错误语义变化 |
| `CMP-SYNC` | 恢复自动刷新；把 `authFailed` 作为可恢复状态上报 | `SyncScene` 新增恢复入口（public actor 方法） |
| `CMP-SCN-ACCOUNT` | 复用 `AccountSetupScene.connect` 做「先验后存」 | 无新 public 方法（组合根传入新密码的 `AccountInput`） |
| `CMP-PRES` | 认证失效状态、提交/取消/错误文案、恢复动作编排 | `MailboxViewModel` 新增公开状态与动作 |
| `CMP-APP` | 密码 sheet、状态栏入口、组装修复闭包 | `UumailApp`/`MailboxView` 视图层新增 |
| `CMP-ROOT` | 运行时凭据来源（见 D1）与配置更新 | `AppComposition` 新增恢复入口 |
| `CMP-OUT` | 无契约变化；复用 `retry` | 只读 `failed_permanent` 的 `lastError` 筛选 |
| `CMP-STORE` | 无 schema 变化 | — |

不新增 target、不新增依赖、不改 schema。

## 4. 已确认决策（2026-12-08 人工）

三项均已拍板：**D1 = A 凭据盒、D2 = A 失败后探测、D3 = B 只写 Keychain + 提示**。D3 由用户补充口径：`~/.uumail.env` 由用户本人维护，发布给其他人的软件只走 Keychain，App 不改写该文件。

### D1 运行期凭据更新通道 — 采用 A（凭据盒）

| 方案 | 做法 | 代价 / 风险 |
|---|---|---|
| **A 凭据盒（推荐）** | 组合根创建一个 `CredentialBox`（actor，持有当前密码）；`EASClient` 增加可选的异步密码提供者，请求头每次从盒里取；重认证成功后写盒 | 改 `EASClient` 公共初始化签名（新增可选参数，旧调用不变）；每次请求多一次 actor 读；`configuration.password` 变成仅初始值，需注释说明“真源在盒” |
| B 重建对象图 | 重认证成功后用新配置重新 `attachMailbox` | 不碰 EAS 契约，但选中/滚动/草稿编辑器状态丢失；浮窗 `ReaderCoordinator` 持有旧 VM 需重连；`OutboxPump` 要停旧起新；测试面更大 |
| C 只存后提示重启 | 校验成功 → 存 Keychain → 提示「请重启」 | 不满足「自动恢复」，与 REQ 场景叙述冲突；仅作兜底 |

### D2 写操作 401 的归类 — 采用 A（失败后探测）

| 方案 | 做法 | 代价 / 风险 |
|---|---|---|
| **A 失败后探测（推荐）** | 写命令 401 时用当前凭据发一次 `OPTIONS`：探测也 401 → `authFailed`；探测成功 → `deviceNotRegistered` | 仅在失败路径多一次请求（冷路径）；探测本身可能被限流；需要适配层持有 probe 能力 |
| B 统一 authFailed | 所有 401 一律 `authFailed` | 设备未激活的真实故障会得到「密码错误」指引，丢失 playbook 的登记指引；`SCN-0001` 既有反例需改 |
| C 维持现状 | 写 401 仍 `deviceNotRegistered`，只靠读路径触发弹窗 | 改代码最少；但改密期间标记已读/删除/草稿同步显示错误指引且不触发暂停，与「凭据失效」事实不符 |

### D3 `~/.uumail.env` 的写回 — 采用 B（只写 Keychain + 提示）

| 方案 | 做法 | 代价 / 风险 |
|---|---|---|
| A 写回生效来源 | 启动时记录凭据来源；成功后写回同一来源 | 应用会改写明文密码文件，与「应用永不自写该文件」的既有约定冲突；用户明确不需要 |
| **B 只写 Keychain + 提示（采用）** | 重认证只更新 Keychain（DEBUG 进程内来源则更新进程内存储）；当前来源是 dotenv 时，提示「`~/.uumail.env` 仍是旧密码，需你自行更新」 | 开发者机器下次启动仍会用文件里的旧密码，靠提示避免误判；发布版无此文件，不受影响 |
| C 忽略 dotenv | 重认证时删掉/暂停读取 dotenv | 破坏开发者免 Keychain 的工作方式 |

用户口径（2026-12-08）：「`.env` 的密码我来更改和维护，从发布给其他人的软件看实现 keychain 即可。」因此 App 不改写该文件，只在检测到来源为 dotenv 时给出可见提示。

## 5. 定稿方案与运行序（D1=A、D2=A、D3=B）

流程 `F-AUTH-01`：

1. 任一刷新结果 `error == authFailed`（读路径），或写路径经探测判定 `authFailed` → `MailboxViewModel` 置 `credentialIssue`（携带中文文案）。
2. 若本轮未 `suppressed`：主窗口弹出密码 sheet（服务器/账号/设备 ID 只读）；置 `suppressed` 防重复弹。
3. 提交 → 组合根闭包 `reauthenticate(password)` → 用当前配置 + 新密码构造 `AccountInput` → `AccountSetupScene.connect`（probe → provision → folderSnapshot → `markAccountReady` → `credentials.save`，沿用「凭据最后写」与回滚规则）。
4. 成功 → 写 `CredentialBox` → 更新 `AppComposition.configuration` → `MailboxViewModel` 清 `credentialIssue`/`suppressed` → 重启自动刷新（清 `autoRefreshPaused` 并重新挂流）→ 对 `failed_permanent` 且 `lastError == authFailed` 的行 `retry` → `syncDrafts()`。若启动来源是 dotenv，额外显示一次提示「登录钥匙串已更新；`~/.uumail.env` 仍是旧密码，需要你自行更新」，不写该文件。
5. 失败：新密码被拒 → sheet 内「密码不正确，请重新输入」，旧凭据与运行时不变；离线/其他 → 对应 `ErrorText`；保存失败 → `storage` 文案，不更新运行时。
6. 取消 → 关闭 sheet、置 `suppressed`；状态栏错误行显示「重新输入密码…」按钮，可再次打开。

失败路径与边界：

- 重认证期间自动刷新已停，不存在并发同步；手动刷新与提交由 `SyncScene` actor 串行。
- 主窗口不在前台时是否 `NSApp.activate`、浮窗打开时 sheet 挂哪个窗口，列入第 8 节未决。
- 输入错误不自动重试（防 AD 锁定），每次提交才发一次请求。

## 6. 冷热与并发

- 热路径不变：正常同步不经过凭据盒以外的任何新组件；凭据盒只做一次 actor 读。
- 恢复路径是冷路径：探测、重认证、补发、草稿补同步都只在认证失败后发生，可慢、可失败、失败不拖垮主路径。
- 单飞：`credentialIssue` 是视图模型上的单一状态；sheet 打开期间不接受第二次自动触发。

## 7. 验证计划（草案）

| ID | 类型 | 方案 |
|---|---|---|
| `T-SCN-0032-01` | 正 | 读同步 `authFailed` → 自动弹窗一次；只读字段正确；输入正确新密码 → 凭据更新、自动刷新恢复、状态栏错误消失 |
| `T-SCN-0032-02` | 正 | 取消后本轮不再自动弹；状态栏入口可再次打开；手动刷新可再触发 |
| `T-SCN-0032-03` | 正 | 成功后 `failed_permanent`（原因为 `authFailed`）的行被补发一次，其他永久失败不动；草稿同步被补跑 |
| `T-SCN-0032-04` | 反 | 新密码错误 → sheet 内错误文案、旧凭据不被覆盖、自动刷新仍暂停；离线 → 网络文案且不覆盖 |
| `T-SCN-0032-05` | 反 | 写命令 401 探测：密码错 → `authFailed`；设备未登记 → 仍 `deviceNotRegistered` 且不弹密码框 |
| `T-SCN-0032-06` | 正 | dotenv 来源：重认证只更新 Keychain、不改写 `~/.uumail.env`，成功后显示「文件仍是旧密码」提示；重启仍按文件旧密码（预期行为，不静默） |

## 8. 定级与确认门

- **P1**：触碰核心失败语义（`authFailed` 的传播与恢复）、`EASClient` 公共契约（凭据来源）、运行时凭据所有权（Keychain、dotenv、内存三处真源关系），并改热路径失败分支。
- **已确认（2026-12-08 人工）**：D1=A 凭据盒、D2=A 失败后探测、D3=B 只写 Keychain + dotenv 提示。本提案据此**冻结**；下一步落 `SCN-0032` 与任务表，实现按 `T-1208-02…08` 顺序执行。

## 9. 任务表

| 任务 | 类型 | 组件 | 状态 | 出口 |
|---|---|---|---|---|
| `T-1208-01` | `design` | — | 已完成（2026-12-08） | 本提案冻结，`SCN-0032` 落卡、任务表入 roadmap |
| `T-1208-02` | `change` | `CMP-EAS` / `CMP-EASADAPTER` | 已完成（2026-12-08） | 凭据盒接入、写 401 探测归类；契约测试 |
| `T-1208-03` | `change` | `CMP-ROOT` / `CMP-SCN-ACCOUNT` | 已完成（2026-12-08） | `reauthenticate` 闭包、Keychain 写回、dotenv 提示标记、配置更新 |
| `T-1208-04` | `change` | `CMP-SYNC` / `CMP-PRES` | 已完成（2026-12-08） | 暂停/恢复、`credentialIssue`、恢复动作编排 |
| `T-1208-05` | `change` | `CMP-APP` | 已完成（2026-12-08） | 密码 sheet、状态栏入口、只读字段 |
| `T-1208-06` | `verify` | — | 已完成（2026-12-08） | `T-SCN-0032-01…06` + 四个受影响场景回归 |
| `T-1208-07` | `doc` | — | 已完成（2026-12-08） | 场景卡、组件增量、roadmap、README |
| `T-1208-08` | `release` | — | 已完成（2026-12-08） | `make-app.sh` |

## 10. 未决问题

1. 主窗口不在前台时，弹窗是否抢焦点（`NSApp.activate`）。
2. 浮窗（`ReaderWindowView`）打开时 sheet 归属：主窗口 vs 浮窗。
3. 密码输错次数是否限制（防 AD 锁定）与提示节奏。
4. 恢复后补发是否也要处理 `failed_retryable` 的行（它们本来会自己重试，倾向不动）。

已关闭：`CredentialBox` 与 dotenv 的优先级按 D3 定——启动仍以 dotenv 为先（既有行为），重认证只写 Keychain 并提示文件未更新。
