---
layer: design
module: mail
scope: project:uumail
status: verified
updated: 2026-12-09
flow: mail/read
scenario: SCN-0033
---

# SCN-0033 列表多选与 Backspace 批量删除

**结果**：焦点在邮件列表时，用户用 ⌘ 单击逐封加选/取消、⇧ 单击连续选一段（普通单击仍单选），阅读区显示最后点击的主选中邮件；按 Backspace（或 Delete）后，全部选中邮件立即从当前列表（含跨文件夹搜索结果）消失，按列表顺序逐封提交服务器删除；成功后本地软删、选中推进到删除块之后的第一封（没有则前移）。中途失败即停止后续提交：已成功删除的保持删除，失败及其后未提交的恢复显示并保持选中，状态栏显示中文错误，可直接再按 Backspace 重试。无选中或焦点不在列表时按键不删除、不发网络。

## 入口

- `CMP-APP#MailboxView`（`List(selection:)` 改为 `Set<String>` 绑定、行点击把 ⌘/⇧ 修饰键映射到三个选择方法、状态栏已选数、列表焦点下的 `.onDeleteCommand`/`.onKeyPress(.delete)`；视图不判业务；REQ-0046）
- `CMP-APP#ClickCatcherView`（单击事件附带 `ClickModifiers`；未按修饰键时与日历共用同一实现）
- `CMP-PRES#MailboxViewModel.select(listKey:)`、`#selectedListKeys`、`#setSelection(_:)`、`#toggleSelection(listKey:)`、`#extendSelection(to:)`（选择状态机；REQ-0046）
- `CMP-PRES#MailboxViewModel.deleteSelected()`、`MailboxDeletion.begin(_:)`/`commit(_:)`（批量隐藏、逐封提交、失败即停；REQ-0046）
- `CMP-SCN-READ#deleteMessage`（逐封删除编排；本场景不改）
- `CMP-SYNC#deleteMessage`、`CMP-STORE#commitDelete`、`CMP-EASADAPTER#delete`（逐封串行门与原子软删；本场景不改）

## 运行序

流程 `F-READ-03`（删除）与 `F-READ-04`（多选）：

1. 焦点在邮件列表且有选中项。普通单击某行：`MailboxViewModel.select(listKey:)` 把选择替换为这一封，主选中、锚点、正文都指向它。`SCN-0009` 的单封路径不变。
2. ⌘ 单击某行：`toggleSelection` 在 `selectedListKeys` 中加入/移除该复合键；加入时主选中与锚点移到该行；移除的是主选中时，主选中移到剩余选中里列表顺序最近的一封（后优先、前兜底），全部移除则清空正文。
3. ⇧ 单击某行：`extendSelection(to:)` 以锚点到该行的 `visibleMessages` 连续区间替换选择，主选中为落点行；锚点不变。跨文件夹搜索结果按当前结果顺序取区间。
4. 主选中变化时：阅读区按主选中加载正文（缓存优先），附件、`canAllowRemoteContent`、`canMarkSelectedRead`、dwell 计时都只按主选中计算；工具栏动作语义不变。状态栏在多选时显示「已选 N 封」。
5. 按 Backspace/Delete：`deleteSelected` 取 `visibleMessages` 中所有选中行（保持列表顺序），记下当时 `folderID`/`searchQuery`；`MailboxDeletion.begin(refs)` 一次性隐藏全部选中行，置单飞，取消 dwell；选择推进到删除块之后第一封未删邮件（没有则之前最后一封，空则清空正文）。
6. 逐封提交：`MailboxDeletion.commit(refs)` 按顺序 `await ReadScene.deleteMessage(ref)`。每封成功走既有 `SyncEngine.deleteMessage` → 服务器 delta + 新 key + 本地软删；只有全部成功才返回 `.deleted`。
7. 全部成功：按当前列表模式（文件夹或当前搜索词）重载，清空隐藏集，保留推进后的选中；后续增量同步不复活。
8. 某封失败：`commit` 记下失败 ref、移除失败及其后未提交的隐藏（已成功的不动），返回 `.failed(ref)`；VM 重载后，若当前文件夹/搜索/选中仍是删除后的推进值，则把「失败及其后未提交」的可见行恢复为选中（主选中为失败那封）并打开其正文；状态栏显示 `ErrorText` 的中文文案。已成功删除的不回滚，失败后不再提交剩余邮件。
9. 失败后再次按 Backspace：按第 5 步重试当前选中的「失败及其后」邮件；用户也可先改选再删。

失败路径：

- 离线/超时/`503`/`authFailed`/`deviceNotRegistered`/`policyBlocked` → 当封失败即停；已成功的保持删除；失败及其后恢复显示并保持选中；不排队、不自动重试。
- 服务器已无该邮件 → 逐封 not-found 语义沿用 `SCN-0009`，视为成功；其余邮件继续提交。
- 本地软删提交失败而服务器已成功 → 该封抛 `storage`，按失败处理；下一次同步的 `removedServerIDs` 负责收敛，不丢邮件。
- 删除等待期间同步返回被删邮件 → 隐藏集优先，不闪回；失败恢复后按服务器事实显示。
- 等待期间用户切换文件夹/搜索/改选 → 完成回调只在 `folderID`/`searchQuery` 未变且主选中仍是推进值时恢复选中与正文；不跨列表强行插入。行仍按隐藏集/服务器事实收敛。
- 等待期间再次按键 → 单飞拒绝，不重复发网络。
- 无选中、选中行全被隐藏、焦点在搜索框/正文/撰写页/配置页/草稿列表/日历列表 → 不删除、不发网络。

## 不可变引用

- `SCN-0009` 的单封删除语义：服务器确认后原子软删、失败恢复并提示、单飞、服务器已无该邮件视为成功、不物理删正文/附件。
- 删除命令仍逐封 `Delete/ServerId`；同一账号同一集合同一时刻只有一个 `Sync` 在飞；写结果与 `SyncKey` 同事务；失败不推进 key、不半删。
- 列表排序（`received_raw DESC, server_id DESC`）、软删过滤、搜索 FTS、列表 30 天窗口、复合 `listKey` 身份不变。
- 阅读区/工具栏/附件/dwell 的动作面仍以单一主选中为输入；不新增「批量回复」「批量置读」等语义。
- `ReadScene` 的本地读方法仍零网络；`MailboxViewModel` 不 import `MailStore`/`SyncEngine`，不直接写库。
- 不新增 schema、target、依赖；不改 `Selection` 的公开类型（`messageID` 仍是主选中）。

## 测试

| ID | 类型 | 方案 | 可执行 ID（拟） |
|---|---|---|---|
| `T-SCN-0033-01` | 正 | 普通单击单选；⌘ 单击加选两封、主选中与正文跟到最后点击；⌘ 取消非主选中不动正文，取消主选中后主选中后移；⇧ 从锚点连选区间并在 ⌘ 取消锚点后仍从新锚点扩展。 | `PresentationTests/MailboxMultiSelectTests.commandClickTogglesAndMovesPrimary` + `...shiftClickExtendsFromAnchor` + `ClickModifiersProbe`（修饰键映射） |
| `T-SCN-0033-02` | 正 | 选中两封（含跨文件夹搜索结果）按 Backspace → 两行立即消失；服务器按列表顺序逐封删除、带各自 folder 与当前 key；成功后本地软删、选中推进到删除块之后第一封并打开正文；删末尾块/全选时按前移/空态规则。 | `PresentationTests/MailboxMultiSelectTests.multiDeleteDeletesInListOrderAndAdvances` + `...multiDeleteLastBlockFallsBack` + `...multiDeleteAcrossFoldersUsesEachFolder` |
| `T-SCN-0033-03` | 正 | 部分失败即停：第二封失败时只提交到第二封；第一封保持软删；第二、三封恢复显示且保持选中（主选中为第二封）、正文打开第二封；状态栏中文错误；再次 Backspace 只重试恢复的两封并最终成功。 | `PresentationTests/MailboxMultiSelectTests.partialFailureStopsAndRestoresRemaining` + `...retryAfterPartialFailureDeletesRemaining` |
| `T-SCN-0033-04` | 反 | 无选中按 Backspace 不发网络；焦点在搜索框时按键不进入删除路径（沿用 `SCN-0009` 的焦点探针）；删除在飞时再按只发一轮请求；等待期间切换文件夹不跨列表恢复选中。 | `PresentationTests/MailboxMultiSelectTests.deleteWithoutSelectionDoesNothing` + `...deleteDuringFlightIsIgnored` + `...switchFolderDuringDeleteDoesNotRestore` + `task-spaces/<run>/evidence/click-modifiers.txt`（修饰键探针） |

支撑测试（不属于 3+1 断言）：

- `PresentationTests` 既有 `SCN-0009` 删除用例全部保持绿（单封隐藏/推进/失败恢复/搜索/跨文件夹/慢正文/not-found）。
- `ClickModifiersProbe`：构造 ⌘、⇧、⌘+⇧、无修饰键的 `NSEvent`，断言 `ClickCatcherView` 回调拿到的 `ClickModifiers` 正确；无修饰键时日历路径行为不变。
- 行数预算：`MailboxViewModel` 主文件 ≤400、`MailboxView` ≤300、`Sources/Presentation/*` 单文件 ≤400、`Sources/uumail/*` 单文件 ≤300（`Scripts/check-project.py`）。
- 架构门：`./Scripts/check-architecture.sh` 4/4；不新增 import/target。

## 状态

`verified`（2026-12-09，T-1209-03）。四元素齐；3 正 1 反全部通过：

- `T-SCN-0033-01`：`MailboxMultiSelectTests.commandClickTogglesAndMovesPrimary`、`shiftClickExtendsFromAnchor`；`ClickModifiersProbe` 6 组修饰键 + 双击路径 PASS（`task-spaces/20261209-090000-multi-select-delete/evidence/click-modifiers.txt`）。
- `T-SCN-0033-02`：`multiDeleteDeletesInListOrderAndAdvances`、`multiDeleteTailAndAll`、`multiDeleteAcrossFoldersUsesEachFolder`。
- `T-SCN-0033-03`：`partialFailureStopsAndRestoresRemaining`（含失败后重试）。
- `T-SCN-0033-04`：`deleteWithoutSelectionDoesNothing`、`deleteDuringFlightIsIgnored`、`switchFolderDuringDeleteDoesNotRestore`；焦点排他沿用 `SCN-0009` 的既有探针。
- `SCN-0009` 既有 16 例删除测试全部回归；全量 511 tests / 87 suites、架构 4/4、lint 基线外 0。
