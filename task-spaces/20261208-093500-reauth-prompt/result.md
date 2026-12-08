# REQ-0045 认证失效重认证：交付结果

- 日期：2026-12-08
- 需求：`REQ-0045`（`delivered`）
- 场景：`SCN-0032`（`verified`，L1）
- 决策：`doc/history/decisions/2026-12-08-reauth-prompt.md`

## 交付内容

| 任务 | 结果 |
|---|---|
| `T-1208-01` | P1 设计冻结，`SCN-0032` 落卡，任务表入 `W-M3-27` |
| `T-1208-02` | `EASClient` 可选 `passwordProvider`（逐请求取密码）；`classifyWriteFailure` 用 `OPTIONS` 区分密码错与设备未登记 |
| `T-1208-03` | `CredentialBox`、`AppComposition.reauthenticate`（`refreshCredentials` 先验后存、只写 Keychain、不动账号/同步 key）、dotenv 提示；装配拆出 `AppComposition+Credentials.swift` |
| `T-1208-04` | `SyncScene.resumeAutoRefresh`；`MailboxViewModel` 认证失效状态、自动弹一次、取消后状态栏入口、恢复动作；`ComposeScene.retryCredentialFailures` |
| `T-1208-05` | `CredentialRecoveryView` 密码 sheet、状态栏「重新输入密码…」、dotenv 提示 alert |
| `T-1208-06` | `T-SCN-0032-01…06` 全过；502 tests / 86 suites、架构 4/4 |
| `T-1208-07` | 七份组件规格增量、`REQ-0045`、`SCN-0032`、roadmap、README |
| `T-1208-08` | `make-app.sh` 成功，`dist/build-info.txt` 更新 |

## 验收

- `T-SCN-0032-01…06`：`CredentialRecoveryTests`、`AppCompositionTests`、`EASCredentialTests`、`EASAdapterTests`、`SyncSceneTests`。
- 全量 `./Scripts/swiftw test`：**502 tests / 86 suites 全绿**。
- `Scripts/check-architecture.sh`：4/4。`Scripts/check-lint.sh`：基线之外无新违规。
- `make-app.sh`：成功（release，ad-hoc 签名）。

## 已知偏差与遗留

1. `Scripts/swiftlint-baseline.json` 对 `EASClient` 的两条尺寸记录（`1193→1226` 行、`696→722` 行）做了计数更新：该文件早已超 400 行基线，本次新增凭据通道必然改变计数；拆文件属独立重构，未在本次夹带。`Scripts/project-rules.json` 把新文件 `EASClient+WriteClassification.swift` 登记进 `CMP-EAS` 文件清单。
2. `check-all.sh --full` 仍报 `CMP-HTML 439/420`（U-02）：该超预算在本次改动前的 `HEAD` 即为 439 行（`T-1130-02` 引入），与 REQ-0045 无关，未在本任务修复。
3. 发布前人工项未执行：真实服务器改密后的弹窗、错误密码一次、取消后状态栏入口、浮窗打开时 sheet 归属与焦点、浅色/深色、VoiceOver。真实验证有 AD 锁定风险，未擅自用生产账号试错。
