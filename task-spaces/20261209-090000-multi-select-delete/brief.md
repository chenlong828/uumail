---
layer: works
module: mail
scope: project:uumail
status: active
updated: 2026-12-09
---

# W-M3-28 邮件列表多选与 Backspace 批量删除

## 需求

`REQ-0046`：邮件列表支持 ⌘/⇧ 多选，焦点在列表时按 Backspace 批量删除；阅读区显示主选中；部分失败即停、已删保留、失败及其后恢复并保持选中可重试。

三项交互已于 2026-12-09 人工确认：

1. 多选方式：macOS 标准 ⌘ 单击切换、⇧ 单击连选（不加复选框列）。
2. 部分失败：遇错即停，已删保留、失败及其后恢复并可重试（不改批量删除协议）。
3. 多选时阅读区：显示主选中那一封（不是「已选 N 封」占位）。

## 验收

- `SCN-0033` 的 `T-SCN-0033-01..04`（3 正 1 反）全绿并转 `verified`。
- `SCN-0009` 单封删除用例回归不退化。
- `REQ-0046` 约束逐条无违反；`REQ-0046` 转 `delivered`。
- P2 门：新 public 面（`selectedListKeys`、`setSelection`、`toggleSelection`、`extendSelection`）已随本次交互确认落规格；合并前需人最终确认。

## 任务表

| 任务 | 类型 | 组件 | 依赖 | 状态 | 出口 / 装载清单 |
|---|---|---|---|---|---|
| `T-1209-01` | `change` | `CMP-PRES` | `T-1209-00` | 已完成（2026-12-09） | 多选状态机、批量删除与失败恢复；`MailboxViewModelTests` 回归 + 新 `MailboxMultiSelectTests`。装载：`CMP-PRES/spec.md`、`MailboxViewModel*.swift`、`PresentationTests/Support.swift`、`SCN-0009`/`SCN-0033` |
| `T-1209-02` | `change` | `CMP-APP` | `T-1209-01` | 已完成（2026-12-09） | `Set` 选择绑定、⌘/⇧ 单击映射、状态栏已选数、`ClickModifiersProbe`。装载：`CMP-APP/spec.md`、`MailboxView.swift`、`CalendarSelection.swift`、`MessageRowClick.swift`、`SCN-0033` |
| `T-1209-03` | `verify` | — | `T-1209-02` | 已完成（2026-12-09） | `T-SCN-0033-01..04` 逐条执行；全量测试、架构 4/4；`SCN-0033`/`REQ-0046` 状态翻转 |
| `T-1209-04` | `doc` | — | `T-1209-03` | 已完成（2026-12-09） | 组件规格增量、architecture、roadmap、result/review 收口 |
| `T-1209-05` | `release` | — | `T-1209-04` | 已完成（2026-12-09） | `make-app.sh`、`dist/build-info.txt` 重写并提交 |

## 装载清单

- 需求：`doc/requirements/REQ-0046-mail-list-multi-select-delete.md`
- 场景：`doc/design/scenarios/mail/read/multi-select-delete/scenario.md`、`.../keyboard-delete/scenario.md`
- 组件：`doc/design/components/CMP-PRES/spec.md`、`doc/design/components/CMP-APP/spec.md`
- 代码：`Sources/Presentation/MailboxViewModel{,+Delete,+List}.swift`、`Sources/Presentation/MailboxDeletion.swift`、`Sources/uumail/{MailboxView,MailboxView+Status,CalendarSelection,MessageRowClick}.swift`
- 测试：`Tests/PresentationTests/{Support,MailboxViewModelTests}.swift`，新增 `MailboxMultiSelectTests.swift`

## 未决 / 风险

- 系统 `List` 的原生多选与行上的 AppKit 点击捕获并存：普通/⌘/⇧ 单击由 `ClickCatcherView` 截获并按修饰键分派；键盘选择仍走 `List` 的 `Set` 绑定，经 `setSelection` 收敛。需探针确认修饰键提取。
- `⌘A` 等系统列表行为若产生多选，按 `setSelection` 语义处理，不在本需求另做显式入口。
- P2 人工最终确认未签；不合并到远端，本地提交与打包先落。
