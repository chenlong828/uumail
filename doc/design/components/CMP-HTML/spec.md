---
layer: design
module: global
scope: project:uumail
status: active
updated: 2026-11-24
component: CMP-HTML
---

# CMP-HTML 文本 ↔ HTML 纯工具

- **单元 / 层**：组件 / L1 工具（无状态、无 I/O）
- **业务价值**：为阅读与撰写提供同一套「纯文本 → 可读 HTML」「引用原文」「清理可编辑文档」「`cid:` 内联图替换」规则。
  没有它，两处会各写一套转义/清理规则，正文与引用就会走样或带进脚本。
- **负责 / 不负责**：
  - 负责：HTML 转义与 `pre-wrap` 换行、纯文本转 HTML、引用原文拼装、撰写文档清理与空文档、`cid:` 源收集与 `data:` 替换规则、
    「正文已内联引用的附件集合」判定。
  - 不负责：附件下载/缓存（`CMP-SCN-READ`/`AttachmentFiles`）、CSP/渲染（`CMP-APP`）、正文持久化（`CMP-STORE`）。
- **数据所有权**：无。纯函数，无持久化、无缓存。
- **公开契约**：
  - `HTMLText`：`escape` / `fromPlainText` / `plainText(from:)` / `quotedEmail` / `sanitizedForCompose` / `emptyEmailDocument`。
  - `InlineImageHTML`：`sources(inHTML:)` / `normalizedCID(_:)` / `matches(inHTML:attachments:)` / `dataURL(for:)` /
    `replacingSources(inHTML:with:)`；`Match` 公开 `source` 与 `attachment`。
  - `InlineImageReferences.attachmentIDs(inHTML:attachments:)`：正文已内联引用的附件集合（附件条过滤用）。
- **依赖**：`Foundation`、`MailDomain`（只用 `Attachment` 值类型）。不依赖任何其它组件。
- **尺寸预算**：唯一权威见 `Scripts/project-rules.json`（组件 `CMP-HTML`）；2026-11-29 实测 391 行（`HTMLText` 221 + `InlineImageHTML` 170）；
  单文件 ≤250。
- **单独运行**：`./Scripts/swiftw test --filter HTMLSupportTests`；构建 `./Scripts/swiftw build`。
- **验证计划**：
  - `HTMLSupportTests/InlineImageHTMLTests`：`cid:` 大小写/`CID:` 前缀、引号与未加引号属性、注释/其它属性不误扫、
    唯一匹配替换、`data:` URL 与 MIME。
  - 既有阅读/撰写断言经 `ScenesTests`/`PresentationTests` 回归（转义、引用、编辑文档）。
- **删除测试**：删掉后阅读与撰写的转义/引用/内联图规则要在两个上层组件各写一份，且很快分叉 → 真边界。
- **来源**：`history/decisions/2026-11-24-risk-review-decisions.md` D1（`Scenes` 超 1200 且已有两个 HTML 纯工具，拆到纯工具组件）；
  原文件在 `Sources/Scenes/{HTMLText,InlineImageHTML}.swift`，2026-11-24 迁至新 target `HTMLSupport`。

## 设计增量：大正文 plainText 线性化（SCN-0016 回归，2026-11-30，P3，已实现）

- 现象：2 MB HTML 周报点「转发」时应用无响应。`ComposeScene.forwardSeed` 在主线程调用 `HTMLText.plainText`；`decodeEntities` 对每个数字实体做整串 `replacingCharacters`（O(k·n)），标签剥离用 `removeSubrange` 循环（O(n²)），单封正文 >15s。
- 修复：`decodeEntities` 改为单次左到右扫描（命名实体查表、数字实体当场解析、未知实体/裸 `&` 原样保留）；标签剥离改为单次构建输出串；行尾空白改为 `removeLast` 循环，不再逐行编译正则。语义不变，`HTMLText` 公开契约不变。
- 预算/验证：真实 2,013,830 字节正文 `plainText` 0.54s（修复前 >15s）；`quotedEmail` 0.63s；新增 `HTMLSupportTests/HTMLTextTests.largeBodyIsLinear`（1.5 MB+、70k 标签，<3s，实测 0.80s）与 `.plainTextBasics` 实体/标签语义；全量 488 tests / 84 suites、架构 4/4。证据 `task-spaces/20261130-0030-forward-hang/`。
- 定级：**P3**（单组件纯函数实现；无 public 契约/schema/依赖/热路径失败语义变化）。
