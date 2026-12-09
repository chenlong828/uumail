---
layer: works
module: mail
scope: project:uumail
status: closed
updated: 2026-12-09
---

# 结果：W-M3-28 邮件列表多选与 Backspace 批量删除

## 验收

- `SCN-0033` 的 3 正 1 反全部通过并转 `verified`：
  - `T-SCN-0033-01`：`MailboxMultiSelectTests.commandClickTogglesAndMovesPrimary`、`shiftClickExtendsFromAnchor`；`ClickModifiersProbe` 6 组修饰键 + 双击路径 PASS。
  - `T-SCN-0033-02`：`multiDeleteDeletesInListOrderAndAdvances`、`multiDeleteTailAndAll`、`multiDeleteAcrossFoldersUsesEachFolder`。
  - `T-SCN-0033-03`：`partialFailureStopsAndRestoresRemaining`（含失败后重试）。
  - `T-SCN-0033-04`：`deleteWithoutSelectionDoesNothing`、`deleteDuringFlightIsIgnored`、`switchFolderDuringDeleteDoesNotRestore`。
- `SCN-0009` 单封删除既有用例全部回归；全量 **513 tests / 87 suites** 通过。
- 架构门 **4/4**；`check-lint.sh` 基线外 **0**；`check-project.py` 的 CMP-PRES/U-20 漂移已消除。
- `REQ-0046` 转 `delivered`；`SCN-0033` 转 `verified`；`SCN-0009` 的「不做多选」旧引用改为指向 `SCN-0033`。
- `make-app.sh` 成功，`dist/uumail.app` 重新发布，`dist/build-info.txt` 重写。

## 证据

- `evidence/click-modifiers.txt`：`ClickModifiersProbe` 原始输出（plain/command/shift/command+shift/option/control + 双击）。
- 定向测试：`./Scripts/swiftw test --filter MailboxMultiSelectTests` → 9 tests / 1 suite pass。
- 全量：`./Scripts/swiftw test` → 513 tests / 87 suites pass。
- 架构：`./Scripts/check-architecture.sh` → 4/4。
- lint：`./Scripts/check-lint.sh` → 基线外无新违规。
- 项目规则：`python3 Scripts/check-project.py` → 仅剩 CMP-HTML 基线外 1 error + 1 warning（本批未触碰该组件，属上一批遗留）。

## 结论落点

| 落点 | 内容 |
|---|---|
| `doc/requirements/REQ-0046-mail-list-multi-select-delete.md` | 需求卡 `delivered`；三项交互确认记录 |
| `doc/design/scenarios/mail/read/multi-select-delete/scenario.md` | `SCN-0033` `verified`（3 正 1 反 + 证据） |
| `doc/design/scenarios/mail/read/keyboard-delete/scenario.md` | 单封语义不变；多选指向 `SCN-0033` |
| `doc/design/components/CMP-PRES/spec.md` | 新 public 面、批量删除/失败恢复、文件与实测行数 |
| `doc/design/components/CMP-APP/spec.md` | `Set` 绑定、修饰键映射、状态栏、探针与预算 |
| `doc/design/architecture.md` | 键盘删除能力行与 §3.7 更新 |
| `doc/plan/roadmap.md` | W-M3-28 工序行与任务表 |

## 未决 / 发布前人工项

- 真实鼠标 ⌘/⇧ 点击、多选高亮、Backspace 批量删除、失败恢复后的选中/正文：需要人工在 `dist/uumail.app` 上冒烟（L2 只覆盖修饰键提取，不覆盖 SwiftUI List 与 AppKit overlay 的完整点击链）。
- 深色主题、225% 字号下「已选 N 封 / M 封」与多选高亮的视觉验收。
- VoiceOver 对多选行与批量删除结果的朗读。
- P2 人工最终确认：三项交互已确认；合并到远端前需人对 additive public 面与交付结果签字。
