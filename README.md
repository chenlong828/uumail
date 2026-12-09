# uumail

macOS 原生邮件客户端，只走 **Exchange ActiveSync（EAS）**：以一台已在公司网关登记的移动设备身份接入 Exchange，直接读写邮箱、草稿与收到的会议邀请。

[下载最新版本](https://github.com/chenlong828/uumail/releases/latest) · [文档](doc/README.md) · [问题反馈](https://github.com/chenlong828/uumail/issues)

> **v0.9.0 是首个公开版本。** 之前的 0.1.0 / 0.8.0 只有版本标签；从 v0.9.0 起在 GitHub Releases 提供版本说明与 `.app` 下载包。

## 为什么是 EAS

很多公司的外网只开放 Exchange ActiveSync，并按「已登记的移动设备」放行。uumail 不绕过认证，也不依赖 OAuth / Graph，只使用官方移动端通道：

- 用 `Provision` 完成策略握手，用 `FolderSync` / `Sync` 增量同步邮件；
- 用 `ItemOperations` 取正文与附件，用 `SendMail` 发信；
- 凭据只存 macOS Keychain，网络只走 TLS 443。

它不适用于 Gmail、IMAP、Exchange Online 的现代认证，也不做多账号、日历写回或邀请答复。

## 主要功能

### 邮件

- 账号接入、文件夹树、收件箱增量同步；批次与 `SyncKey` 同事务提交，失败保留旧数据。
- 后台每 5 分钟轮询（公司网关通常不支持 Ping 长轮询）；新邮件系统通知。
- 发件箱按需同步服务器 Sent Items 最近 30 天；邮件列表默认显示最近 30 天。
- 离线可用：已缓存的列表、正文、附件可读；草稿、发送、已读标记先落本地，联网后补同步 / 补投递。
- 本地搜索（主题、发件人、正文摘要，离线可用）。
- 列表支持 ⌘ 单击逐封加选、⇧ 单击连选，Backspace / Delete 批量删除。删除逐封提交，中途失败即停：已删的保留，失败及其后未提交的恢复显示并保持选中，可直接重试。
- 选中未读邮件并保持 3 秒（应用在前台）自动标为已读，也可手动「标记为已读」；多选时这些动作只作用于主选中那一封。
- 密码变更后自动弹出重认证窗口；更新后恢复刷新、补投失败发件并补一轮草稿同步。

### 阅读

- HTML 正文渲染：WebView **禁用 JavaScript**，CSP 限制资源；主窗口远程图片默认阻止，点工具栏「加载远程图片」后放行。
- 正文内联图片（`cid:`）直接显示；宽表格按阅读区适配；附件条只列正文未引用的附件。
- 阅读页显示发件人、收件人、抄送、日期与主题等信封头信息。
- 深色主题下阅读正文保持白底；界面与正文共用 100% / 120% / 145% / 175% / 225% 五档字号。
- 浮动阅读窗：双击、Enter 或空格打开，可移动、缩放并记住位置尺寸；同一时刻只有一个。浮窗内可**就地回复 / 全部回复 / 转发**，打开即标已读。
- 浮窗阅读态默认显示远程图片，并在顶部提示图片来自发件人服务器；主窗口阅读区与撰写编辑器仍默认阻止远程资源。

### 附件

- 下载到本地缓存，双击用系统默认程序打开，右键「另存为…」保存副本。
- 附件缓存上限 2 GB，按最旧优先淘汰；同一附件单飞下载，失败可重试。
- 暂不支持撰写时添加附件；大附件上限与断点续传尚未实现。

### 撰写、发送与草稿

- 新建、回复、全部回复、转发；HTML 富文本编辑，支持加粗、斜体、下划线、删除线、字号、对齐、项目符号 / 编号列表与清除格式。
- 回复预填收件人与引文；收件人输入联想基于本机已收邮件历史（会话内，不查 GAL）。
- 撰写页顶栏：左侧关闭、右上「发送」；关闭且有改动时询问是否存草稿。
- 发送只入队，由 Outbox 冷投递；离线可写，失败退避重试，永久失败保留内容。
- 草稿箱 tab 与右侧就地继续编辑；本机草稿与服务器 Drafts **双向合并同步**：本机新增 / 修改 / 删除 / 发送推到服务器，服务器变更拉回；两边都改过的同一封草稿两份都保留，由人决定删哪一份。
- 草稿同步触发点：进入草稿箱、保存、删除、发送、手动刷新；同步失败不阻塞本地读写。
- 暂不支持草稿附件、内联图同步，以及签名、密送。

### 日历（会议邀请）

- 解析收到的会议邀请（`MeetingRequest` / 重复规则 / 时区），提供月视图与周视图。
- 日历页保留两栏：左列按时间倒序列出邀请邮件，右侧月 / 周网格；可跳回来源邮件或打开浮窗。
- 阅读页会议卡展示时间、地点、组织者与重复说明；「在日历中打开」导出 `.ics`（`METHOD:PUBLISH`）。
- 只展示**升级后新收到的**会议邀请，不回填历史邀请。
- 不支持接受 / 暂定 / 拒绝邀请；不同步 Exchange 日历集合；不新建 / 编辑 / 删除日程；不做提醒、冲突检测与空闲忙碌查询。
- 重复会议按固定时区偏移展开，跨夏令时可能偏一小时。

### 外观与交互

- 主题：跟随系统 / 浅色 / 深色；深色下阅读正文仍白底。
- 字号五档同时作用于界面文字与阅读正文。
- 主窗口顶栏：左侧收件箱 / 发件箱 / 日历 / 草稿箱切换，右侧邮件动作贴右排布，图标带中文 tooltip。
- 原生 macOS 列表、菜单、快捷键与可移动浮窗。

## 系统要求

- macOS 14 或更高；
- Apple Silicon（arm64）；
- 公司 Exchange 网关允许登记一个设备 ID，且外网只开放 EAS；
- 首次配置需要服务器地址、账号、密码、设备 ID 与账号邮箱地址。

## 安装

1. 从 [Releases](https://github.com/chenlong828/uumail/releases/latest) 下载 `uumail-<版本>-macos-arm64.zip`。
2. 解压得到 `uumail.app`，拖入「应用程序」文件夹。
3. 首次打开若被 Gatekeeper 拦截：在 Finder 中右键 `uumail.app` →「打开」→ 确认打开。当前构建为 **ad-hoc 签名，未做 Apple 公证**。
4. 首次启动按配置页填写服务器地址、账号、密码、设备 ID 与账号邮箱地址。

应用数据在 `~/Library/Application Support/uumail/mail.sqlite`。升级或试用前，建议关闭应用后备份该文件及同目录的 `-wal` / `-shm`。没有自动更新，新版本需手动下载替换。

## 安全与隐私

- 账号密码只存 macOS Keychain；邮件、草稿与附件缓存保存在本机。
- 不做遥测、不上传邮件内容到第三方；除你主动放行的远程图片外，只与配置的 Exchange 服务器通信。
- 正文禁 JS、CSP 限制、远程图片默认阻止（浮窗阅读态例外并明确提示）。
- 本地数据库未加密（依赖 FileVault）；未做 certificate pinning；构建为 ad-hoc 签名，未公证。

## 从源码构建

需要 Swift 6 工具链（Xcode 16 或更新）。本机开发统一用仓库的包装脚本，避免 SwiftPM 缓存与嵌套 sandbox 问题：

```bash
./Scripts/swiftw build                    # 构建
./Scripts/swiftw test                     # 全量测试
./Scripts/check-all.sh --full             # 架构 + SwiftLint + 项目规则
./Scripts/make-app.sh && open dist/uumail.app   # release 构建并发布到 dist/
```

`Scripts/swiftw` 只做三件事：把 SwiftPM 缓存放进 `.build/`、关闭嵌套 sandbox、固定 scratch 路径。直接用 `swift build` 会让 clang 模块缓存写到工作区外而被系统拒绝。

发布物是 `dist/uumail.app`，构建记录写入 `dist/build-info.txt`（commit、构建时间、配置）。`dist/` 是构建产物，不入库。

### 开发机免配置（可选）

首次配置也可以走命令行，把账号写进登录 Keychain。环境变量只在本机 shell 或未入库的 `.env` 中提供，不要提交：

```bash
set -a; . ./.env; set +a    # EAS_HOST / EAS_USER / EAS_PASS / EAS_DOMAIN / EAS_DEVICE_ID / EAS_EMAIL
./Scripts/swiftw run uumailctl seed
```

之后 `dist/uumail.app` 启动即自动同步。撤销：

```bash
security delete-generic-password -s com.uumail.account
```

调试启动（仅 DEBUG 构建，不写 Keychain）：

```bash
UUMAIL_DEBUG_ENV=1 UUMAIL_DB_PATH="$PWD/.build/app.sqlite" .build/debug/uumail
```

`uumailctl` 还提供 `diagnose`（只读：`OPTIONS → Provision → FolderSync`）、`sync`、`sync-sent` 等命令，适合排查网关与同步问题。凭据与设备 ID 一律不入库。

## 项目结构

```
Package.swift        Swift 6 包定义
Sources/
  EASClient/         EAS 协议与 WBXML 线格式
  EASAdapter/        协议结果到领域值的适配
  MailDomain/        值类型、端口、错误
  MeetingDomain/     会议值类型
  SyncContract/      同步/写端口契约
  MailStore/         SQLite 存储与 schema 迁移
  SyncEngine/        同步编排与 FIFO 写门
  Outbox/            发件队列、MIME 构建与冷投递
  Scenes/            账号、同步、阅读、撰写、日历场景
  Presentation/      视图模型与展示类型
  Composition/       组合根、平台适配、凭据
  uumail/            SwiftUI/AppKit 应用
  uumailctl/         命令行诊断与同步工具
Tests/               与各 target 对应的测试
doc/                 文档根：需求、计划、设计、历史
Scripts/             构建、检查、发布脚本
Resources/           Info.plist 与图标
dist/                构建产物（不入库）
```

## 文档

- [文档入口](doc/README.md) —— 阅读顺序与当前状态
- [架构](doc/design/architecture.md) —— 分层、target、核心契约、冷热路径
- [需求卡](doc/requirements/) —— 每个用户可感知动作一张卡
- [路线图](doc/plan/roadmap.md) / [风险](doc/plan/risks.md) / [开放问题](doc/plan/open-questions.md)
- [场景卡](doc/design/scenarios/) —— 业务功能树的运行序与验收
- [决策记录](doc/history/decisions/)

## 已知限制

- 只支持 EAS；需要公司网关允许登记设备；不支持 OAuth / 现代认证 / Gmail / IMAP。
- 单账号；不支持多账号或账号间切换。
- 邮件列表只同步收件箱与发件箱（Sent Items）；草稿箱单独与服务器 Drafts 双向同步；其他文件夹（已删除、垃圾邮件、归档等）不显示、不同步。
- 5 分钟轮询，无推送；新邮件可能有最多约 5 分钟延迟。
- 日历只读收到的邀请；不接受 / 拒绝、不与 Exchange 日历双向同步；重复会议跨 DST 可能偏一小时。
- 撰写暂不支持添加附件、签名、密送；没有会话聚合、规则、标签、归档。
- 没有自动更新；新版本需手动下载替换。
- 部分真实鼠标交互、深色模式细节、VoiceOver 与日历视觉仍待更多真机验证。

## 贡献

问题与建议请开 [Issue](https://github.com/chenlong828/uumail/issues)。外部改动请先开 Issue 对齐范围，再读 [AGENTS.md](AGENTS.md) 与 [路线图](doc/plan/roadmap.md)；仓库按「需求卡 → 场景卡 → 任务」推进，一个任务一次提交，message 末尾带 `T-` 与 `SCN-` 标识。

## License

仓库当前没有 `LICENSE` 文件；源码公开用于查看与问题反馈。如需在其它项目中使用或再分发，请先通过 Issue 联系作者确认授权。
