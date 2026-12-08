---
layer: design
module: mail
status: designed
updated: 2026-12-08
flow: mail/access
scenario: SCN-0032
---

# SCN-0032 密码变更后的自动重认证

**结果**：服务器侧改了邮件密码后，App 在下一次同步发现认证失效并自动弹出密码框；用户只补密码，校验通过后凭据被更新，自动刷新、通知、待发邮件与草稿同步在一次操作后全部恢复；取消则本轮不再打扰，状态栏保留入口。

## 入口

- `CMP-PRES/MailboxViewModel.swift#credentialFailureText`（状态栏文案与错误态）
- `CMP-PRES/MailboxViewModel+Credential.swift#submitPassword`、`#dismissCredentialPrompt`、`#presentCredentialPrompt`
- `CMP-APP/CredentialRecoveryView.swift#CredentialRecoveryView`（密码 sheet）
- `CMP-APP/MailboxView+Status.swift#statusBar`（「重新输入密码…」入口）
- `CMP-ROOT/AppComposition+Credentials.swift#reauthenticate`、`#attachMailbox`
- `CMP-SCN-ACCOUNT/AccountSetupScene.swift#refreshCredentials`（先验后存，只换凭据）
- `CMP-SCN-SYNC/SyncScene.swift#resumeAutoRefresh`
- `CMP-EAS/EASClient.swift#passwordProvider`
- `CMP-EAS/EASClient+WriteClassification.swift#classifyWriteFailure`

## 运行序

流程 `F-AUTH-01`：

1. 自动刷新或手动刷新得到 `RefreshOutcome.error == .authFailed`（读路径），或写路径经探测归类为 `authFailed` → `MailboxViewModel` 置 `credentialIssue`（文案来自 `ErrorText`）。
2. 本轮未 `suppressed` 时自动呈现密码 sheet：服务器地址、账号、设备 ID 只读，密码为空输入框；置 `suppressed`，同一运行周期不再自动弹。
3. 提交 → `AppComposition.reauthenticate(password:)`：以当前配置 + 新密码构造 `AccountInput`，用**候选配置的网关**（不带凭据盒）执行 `AccountSetupScene.refreshCredentials`：probe → provision → `credentials.save`（Keychain；DEBUG 进程内来源写进程内存储）。账号行、文件夹快照与同步 key 都不动，避免恢复后整箱重拉。
4. 成功 → 写 `CredentialBox`（运行期密码真源）→ 更新 `AppComposition.configuration` → `MailboxViewModel` 清 `credentialIssue`/`suppressed`、关闭 sheet → `SyncScene.resumeAutoRefresh()` 并重新挂自动刷新流 → 对 `outbox` 中 `failed_permanent` 且 `lastError == authFailed` 的行调用 `ComposeScene.retry` → `syncDrafts()`。来源为 `~/.uumail.env` 时额外显示一次「文件仍是旧密码」提示，不写该文件。
5. 失败：新密码被拒 → sheet 内「密码不正确，请重新输入」，旧 Keychain 与运行时凭据不变、自动刷新仍暂停；离线/其他错误 → 对应 `ErrorText`；`credentials.save` 失败 → `storage` 文案，不更新凭据盒与配置。
6. 取消 → 关闭 sheet、置 `suppressed`；状态栏错误行显示「重新输入密码…」按钮，可再次打开；工具栏手动刷新仍可再次触发认证（成功则同样走第 4 步）。

失败路径与边界：

- 重认证期间自动刷新已停，不存在并发同步；提交与手动刷新由 `SyncScene` actor 串行。
- 输入错误不自动重试：每次提交只发一次请求，避免连续 401 触发 AD 锁定。
- 弹窗状态只存在 `MailboxViewModel`（浮窗与主窗共享同一实例），不得两处各弹一个。
- 未登记设备的写 401 仍为 `deviceNotRegistered`：探测（`OPTIONS`）成功即维持原分类，不弹密码框、不暂停自动刷新。

## 不可变引用

- `SCN-0001`：接入顺序与「凭据最后写、账号只在本次新建时回滚」；本场景的 `refreshCredentials` 沿用「先验后存」，不新建/回滚账号。
- `SCN-0003`：`authFailed` 暂停自动刷新的规则；本场景只新增「恢复入口」，不改变暂停条件。
- `SCN-0006`：发送入队与 Outbox 状态机；补发只复用 `retry`，不改退避、租约与永久失败分类。
- `SCN-0031`：草稿同步单飞；恢复时补跑的仍是 `syncDrafts()`，不新增触发点。
- `CMP-EAS` 的 401 语义（读 401 → `authFailed`；`SendMail` 401 → `authFailed`）与 playbook §6 的设备登记排障顺序。
- `ErrorText` 是 `MailError` 到中文文案的唯一映射；本场景只新增「密码不正确，请重新输入」这一条弹窗级文案。
- 不新增 schema、target、依赖；不改多账号、换号、OAuth 与服务器协议。

## 测试

| ID | 类型 | 方案 |
|---|---|---|
| `T-SCN-0032-01` | 正 | 刷新返回 `authFailed` → 自动弹窗一次、只读字段与当前配置一致；提交正确密码 → 凭据盒与 Keychain（替身）被更新、`credentialIssue` 清除、自动刷新重新挂流并成功一次（L1 `CredentialRecoveryTests` + `AppCompositionTests`；真窗口 sheet 呈现为发布前人工项） |
| `T-SCN-0032-02` | 正 | 取消后本轮不再自动弹（再次刷新不弹）；状态栏入口可打开、手动刷新可再触发；成功后 `suppressed` 与 `autoPrompted` 重置（L1 `CredentialRecoveryTests`；手动打开入口的界面行为为发布前人工项） |
| `T-SCN-0032-03` | 正 | 成功后仅补发 `failed_permanent` 且 `lastError == authFailed` 的行一次，其他永久失败与 `failed_retryable` 不动；`syncDrafts` 被补跑一次（L1，Outbox 替身） |
| `T-SCN-0032-04` | 反 | 新密码错误 → 弹窗内错误文案、`credentials.save` 未被调用、旧凭据与 `autoRefreshPaused` 不变；离线 → 网络文案且不覆盖（L1，替身网关） |
| `T-SCN-0032-05` | 反 | 写命令 401 + 探测 401 → `authFailed` 并触发弹窗；写命令 401 + 探测 200 → 维持 `deviceNotRegistered`、不弹窗、不暂停（L1 `EASAdapterTests` + `MailboxViewModelTests`） |
| `T-SCN-0032-06` | 正 | 启动来源为 `~/.uumail.env` → 重认证只更新 Keychain、文件内容不变、界面出现「文件仍是旧密码」提示；来源为 Keychain 时无该提示（L1 `AppCompositionTests`，临时 dotenv 文件） |

## 状态

`verified`（2026-12-08 实现并验证，L1）。

- 实现：`T-1208-02…05`（`EASClient` 密码提供者与 `classifyWriteFailure`、`CredentialBox` + `AppComposition.reauthenticate`、`SyncScene.resumeAutoRefresh`、`MailboxViewModel+Credential`、`ComposeScene.retryCredentialFailures`、密码 sheet 与状态栏入口）。
- 测试：`T-SCN-0032-01…06` 均通过（`Tests/PresentationTests/CredentialRecoveryTests.swift`、`Tests/CompositionTests/AppCompositionTests.swift`、`Tests/EASClientTests/EASCredentialTests.swift`、`Tests/EASAdapterTests/EASAdapterTests.swift`、`Tests/ScenesTests/SyncSceneTests.swift`）；全量 502 tests / 86 suites、架构 4/4、SwiftLint 基线之外无新违规。
- 发布前人工项：真实改密后的 sheet 呈现与焦点（主窗/浮窗）、取消后状态栏入口的点击、错误密码一次的文案、浅色/深色与 VoiceOver；未执行，不声称已通过。
