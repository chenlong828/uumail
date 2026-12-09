---
layer: works
module: mail
scope: project:uumail
status: active
updated: 2026-12-09
---

# 设计：列表多选与批量删除（REQ-0046 / SCN-0033）

## 1. 现状与落点

- 选择状态在 `CMP-PRES#MailboxViewModel`：`selectedListKey: String?` 是唯一选中，`Selection.messageID` 是它的兼容镜像；`List(selection: Binding<String?>)` 驱动高亮。
- 删除在 `MailboxViewModel+Delete.swift` + `MailboxDeletion`：单 ref 隐藏、单飞、`ReadScene.deleteMessage` 逐封提交（本需求不改其下层）。
- 行点击由 `CMP-APP#ClickCatcherView` 截获（为了双击打开浮窗，2026-11-24 实测 SwiftUI 双击不触发），当前只分单击/双击，不读修饰键。
- 改动只落在 `CMP-PRES` 与 `CMP-APP` 两个既有组件；不新增组件、target、schema、依赖。下层 `Scenes`/`SyncEngine`/`MailStore`/`EAS*` 零改动。

## 2. 组件与契约 diff

### CMP-PRES `MailboxViewModel`（additive，P2）

```swift
// 新增存储：全部选中行；selectedListKey 仍是主选中
public internal(set) var selectedListKeys: Set<String>

// 新增公开操作
public func setSelection(_ keys: Set<String>)      // List 绑定/键盘/无障碍入口
public func toggleSelection(listKey: String)        // ⌘ 单击
public func extendSelection(to listKey: String)     // ⇧ 单击

// 行为变化（签名不变）
public func select(listKey: String)                 // 替换为单选
public func deleteSelected() async                  // 删除全部选中，逐封提交
```

不变量：

- `selectedListKey == nil` 或 `selectedListKeys.contains(selectedListKey!)`；`selection.messageID` 恒等于主选中行的 `serverID`。
- 只有可见（未被隐藏）的行可进入选择；主选中变化才重置远程放行/错误/代际。
- `deleteSelected` 单飞；在飞期间再调用直接返回。
- 选择集合的顺序不承载语义，删除顺序取自 `visibleMessages`。

`MailboxDeletion` 仍为模块内类型，新增批量重载：

```swift
func begin(_ refs: [MessageRef]) -> Bool
func commit(_ refs: [MessageRef]) async -> Outcome   // .deleted / .failed(ref) / .ignored
```

### CMP-APP

- `MailboxView` 的 `List(selection:)` 绑定从 `String?` 改为 `Set<String>`；getter 读 `selectedListKeys`，setter 调 `setSelection`。行 overlay 把 `ClickModifiers` 映射到 `select`/`toggleSelection`/`extendSelection`。
- `ClickCatcherView`/`ClickCatcher` 的单击回调带 `ClickModifiers`（`.command`/`.shift`）；日历两个调用点改为忽略参数，行为不变。
- 状态栏在多选时显示「已选 N 封 / M 封」；单选用现有「M 封」。
- 焦点规则不变：`.onDeleteCommand` + `.onKeyPress(.delete)` 只在列表聚焦时生效；搜索框/正文/撰写/配置/草稿/日历不进入。

## 3. 状态机

```
select(k):   keys = [k], primary = k, anchor = k
toggle(k):   keys ±= k；加入 → primary/anchor = k；移除 primary → primary = 剩余中最近（后优先）
             移除非 primary → primary 不变；移除 anchor → anchor = primary
extend(k):   keys = visible[anchor...k]，primary = k；anchor 不变
setSelection(s): keys = s ∩ visible；primary = 旧 primary ∈ s ? 旧 primary : s 中列表最前者
delete:      refs = visible ∩ keys（列表顺序）
             begin(refs) 隐藏全部；next = 删除块后第一封 / 前最后一封 / nil
             选择推进到 next；逐封 commit
             成功：reload + 清隐藏；保留 next
             失败：reload；失败及其后未提交恢复并保持选中，primary=失败封；错误文案
```

主选中变化时统一走 `applySelection`：同步 `selectedListKeys`/`selectedListKey`/`selection.messageID`，刷新会议卡、dwell，按需加载正文或清空。

## 4. 数据所有权与失败

- 选择是视图状态，真源在 `MailboxViewModel`，不持久化；删除真源仍是 `MailStore`（`deleted_at` 软删），唯一写入口仍是 `SyncEngine.deleteMessage`。
- 批量删除不是事务：逐封服务器确认 + 本地软删；已成功的不可回滚，失败及其后恢复显示。失败不推进 key、不半删。
- `MailboxDeletion.hidden` 只服务乐观隐藏与选中保护；成功后由 VM 清空，失败时由 `commit` 移除失败/未提交项。

## 5. 测试计划

- 新增 `Tests/PresentationTests/MailboxMultiSelectTests.swift`（≤800 行）：⌘/⇧ 选择与主选中、多选删除顺序与推进、末尾块/全选、跨文件夹搜索多选、部分失败即停与恢复、失败后重试、在飞忽略、切文件夹不恢复。
- 既有 `MailboxViewModelTests` 的 `SCN-0009` 删除用例全部回归。
- `ClickModifiersProbe`：用合成 `NSEvent` 验证无修饰/⌘/⇧/⌘+⇧ 映射；证据入本目录 `evidence/`。
- 全量 `./Scripts/swiftw test`、`./Scripts/check-architecture.sh`、`./Scripts/check-project.py`。

## 6. 预算

- `MailboxViewModel.swift` 293 → 约 301（新增 2 个存储属性，方法移入新 `MailboxViewModel+Selection.swift`）；新文件约 120 行。
- `MailboxViewModel+Delete.swift` 60 → 约 110；`MailboxDeletion.swift` 约 95 → 130。
- `MailboxView.swift` 251 → 约 270（≤300）；`CalendarSelection.swift` 78 → 约 95；`MessageRowClick.swift` 21 → 24。
- `MailboxMultiSelectTests.swift` 新增约 300 行（<800）。

## 7. 候选与否决

- **复选框列**：否决——用户确认 ⌘/⇧；复选框要改行布局与点击命中，且与双击打开冲突更多。
- **原生 `List` 多选独占**：否决——行 overlay 已截获鼠标，且 Set 绑定不带「最后点击」信息，无法稳定实现主选中。
- **批量删除协议**：否决——需改 `SyncEngine`/网关写契约，爆炸半径与工作量远超本次；逐封串行已满足「遇错即停」。
- **多选时清空阅读区占位**：否决——用户确认显示主选中；占位还会让工具栏动作需要额外禁用规则。

## 8. 定级与确认

- 定级 **P2**：跨 `CMP-PRES`/`CMP-APP` 两组件、additive public 面（`selectedListKeys` 与三个选择方法）、行为兼容性变更；不触碰模块切分、核心 schema、数据所有权、热路径依赖或失败语义。
- 确认：2026-12-09 三项交互人工确认（brief §需求）。P2 最终确认在合并前由人签；本次只落本地提交与 `dist`。
- 回滚：删除新增方法与视图绑定即可回到单选；无 schema/数据迁移。
