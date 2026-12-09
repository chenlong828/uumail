---
layer: history
module: mail
scope: project:uumail
status: frozen
updated: 2026-12-09
---

# 2026-12-09 邮件列表多选与批量删除的交互口径

来源：`REQ-0046` / `SCN-0033`。P2 变更（跨 `CMP-PRES`/`CMP-APP`，additive public 面 + 删除行为兼容性变化）。

## 人工确认（2026-12-09）

1. **多选方式**：macOS 标准 ⌘ 单击切换、⇧ 单击连选；普通单击仍是单选；不加复选框列。
2. **部分失败**：遇错即停；已成功删除的保持删除，失败那封及其后未提交的恢复显示并可重试；不做「跳过失败继续删」，不改服务器批量删除协议。
3. **多选时阅读区**：显示主选中（最后点击/⇧ 落点）那一封；不做「已选 N 封」占位，工具栏/附件/已读计时仍只作用于主选中。

## 实现取舍

- **D1 失败恢复集合**：恢复「失败那封 + 其后未提交」并保持选中，主选中为失败封，Backspace 可直接重试。理由：只恢复失败一封会让重试漏掉其后邮件。Pinning：`MailboxMultiSelectTests.partialFailureStopsAndRestoresRemaining`。
- **D2 主选中被 ⌘ 取消**：后移到剩余选中里列表顺序最近的一封（后优先、前兜底）；全空清空正文；锚点被取消时改为主选中。Pinning：`commandClickTogglesAndMovesPrimary`、`shiftClickExtendsFromAnchor`。
- **D3 鼠标选择路径**：行 AppKit overlay 显式携带 `ClickModifiers`，由 `select`/`toggleSelection`/`extendSelection` 处理；`List` 的 `Set` 绑定服务于键盘/无障碍，经 `setSelection` 收敛。理由：overlay 已为双击存在且截获鼠标，Set 绑定不含「最后点击」信息。Pinning：`ClickModifiersProbe` + VM 用例。

## 未签

- P2 最终确认（合并到远端前）尚未由人签字；本地提交、测试与 `dist` 已落。
- 真实鼠标 ⌘/⇧ 点击、多选高亮、批量 Backspace、失败恢复、深色/225%/VoiceOver 仍为发布前人工冒烟项。

## 影响

见 `doc/design/components/CMP-PRES/spec.md` 与 `CMP-APP/spec.md` 的 2026-12-09 增量、`doc/design/scenarios/mail/read/multi-select-delete/scenario.md`、`doc/requirements/REQ-0046-mail-list-multi-select-delete.md`。
