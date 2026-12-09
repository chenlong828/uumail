---
layer: works
module: mail
scope: project:uumail
status: closed
updated: 2026-12-09
---

# 评审与裁决：W-M3-28（P2）

## 结论

**有条件通过**。无条件 blocker；两项 decision 已落 pinning test 与规格；hold 项已转发布前人工清单。

## 四档

### Blocker

- 无。删除路径的下层（`ReadScene`/`SyncEngine`/`MailStore`/EAS）未改；已成功的删除不回滚，失败即停，无半删/丢信路径。

### Decision now（已定，落测试与规格）

- **D1 失败恢复集合**：首败后恢复「失败那封 + 其后未提交」并保持选中，主选中为失败封，Backspace 可直接重试。理由：符合「遇错即停、已删保留」的确认口径；若只恢复失败一封，重试会漏掉其后邮件。Pinning：`partialFailureStopsAndRestoresRemaining`。
- **D2 主选中被 ⌘ 取消**：主选中后移到剩余选中里列表顺序最近的一封（后优先、前兜底），全空则清空正文；锚点被取消时改为新主选中。理由：避免阅读区跳远；⇧ 后续从可见锚点扩展。Pinning：`commandClickTogglesAndMovesPrimary`、`shiftClickExtendsFromAnchor`。
- **D3 鼠标选择路径**：行 overlay 显式携带 `ClickModifiers`，由 VM 的 `select/toggleSelection/extendSelection` 处理；原生 `List` 的 `Set` 绑定只服务键盘/无障碍，经 `setSelection` 收敛。理由：overlay 已为双击存在且截获鼠标；Set 绑定不含「最后点击」信息，无法稳定实现主选中。Pinning：`ClickModifiersProbe` + VM 用例。

### Verified sound（已查）

- `SCN-0009` 单封删除 16 例全绿：隐藏/推进/失败恢复/搜索/跨文件夹/慢正文/not-found/连按去重。
- `selectedListKey` 仍是唯一主选中；阅读区/工具栏/附件/dwell 的输入面未扩成「作用于全部选中」。
- 列表身份继续用 `(folderID, serverID)` 复合键；跨文件夹搜索结果多选删除按各自 folder 提交（`multiDeleteAcrossFoldersUsesEachFolder`）。
- 单飞、同步返回时的隐藏集优先、切文件夹不跨列表恢复均有用例。
- 预算：`MailboxViewModel` 290、`+Selection` 162、`+Delete` 113、`MailboxView` 261、`CalendarSelection` 99，均 ≤ 单文件上限；无新 target/依赖/schema。
- 架构 4/4、lint 基线外 0、全量 511/87。

### Hold（不阻塞，发布前/后续）

- 真实鼠标点击与修饰键的完整 SwiftUI List + AppKit overlay 链路未做自动化 UI 探针；需人工冒烟。
- 深色/225%/VoiceOver 的视觉与无障碍验收。
- P2 人类最终确认在合并前完成。
- `check-project.py` 的 CMP-HTML 超预算 439/420 与 U-20 漂移是上一批遗留，本批按范围纪律未顺手修。
