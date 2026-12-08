---
layer: design
module: eas
status: active
updated: 2026-12-08
component: CMP-EAS
---

# CMP-EAS EASClient 组件规格

## 模块卡

- 状态：`active`（协议命令已落地；只经 `EASAdapter` 暴露给上层）
- 单元：组件
- 层 / 类型：L0；技术边界（协议实现）
- 业务价值：把 EAS 的 WBXML、HTTP、状态码、版本差异与网关怪癖收在一层。没有它，协议细节会渗进适配层与场景。
- 负责 X：HTTP 传输与超时、查询参数与身份头、WBXML 编解码、命令组装、状态码 → `EASError`、协议版本与 PolicyKey 生命周期、限流前置判断。
- 不负责 Y：业务状态机、存储、UI、重试预算与退避策略（调用方决定）；不直接实现 `MailGateway`（由 `EASAdapter` 负责）。
- 内部逻辑：每次调用固定拼 `Cmd/User/DeviceId/DeviceType` 与 `X-MS-PolicyKey`；`OPTIONS` 走裸 URL；空 `200` 视为网关吞请求，**按命令分义**：`Sync` 的空响应/缺 `Collection/Status` 视为同步状态不可用（`syncKeyInvalid`，由调用方重建），无状态的读（`FolderSync`/`ItemOperations`）仍映射为设备未登记；`Provision` 为两步握手，策略项不解析（T9）。
- 拥有的数据：`device_profiles`（设备身份，由组合根/配置构造）；PolicyKey 只存在 `EASClient` 实例内（`private var policyKey`），**不持久化**，新进程首命令前重新握手。
- 变化轴：服务器实现（Exchange 2016/2019、第三方网关）、协议版本（16.1 → 14.1 → 14.0）。认证固定 Basic + TLS，不做 OAuth/Graph 抽象（T13）。
- 公开契约：`EASClient` 的协议方法（见能力清单）；上层只通过 `EASAdapter` 的 `MailGateway` 使用。
- 入口：`Sources/EASClient/EASClient.swift#EASClient`、`URLSessionTransport.swift#URLSessionTransport`（`WBXMLCodec` 住在 `CMP-WBXML`）
- 依赖：Foundation（URLSession）、WBXML 编解码、传输层。扇出 0 本仓 target。
- 冷热：冷；独立 URLSession、连接数受限。
- 尺寸预算：唯一权威见 `Scripts/project-rules.json`（组件 `CMP-EAS`）；2026-12-08 实测 1331 行（`EASClient` 1226 + `URLSessionTransport` 85 + `EASClient+WriteClassification` 20）。`WBXML.swift`（363 行）已于 2026-11-24 析出到 `CMP-WBXML`（同 target、独立测试），本组件因此回到预算内。
- 单独运行：`./Scripts/swiftw test --filter EASClientTests`；协议探活另有命令行入口，见 playbook §7。
- 删除测试：删掉后 `EASAdapter` 要自己拼 HTTP 与 WBXML，版本降级复制两份 → 复杂度集中，是真边界。

## 能力清单

| 能力 ID | 命令 | 代码 | 备注 |
|---|---|---|---|
| `CMP-EAS#options` | `OPTIONS` | ✅ | 必须裸 URL，返回协议版本、命令列表与 `Set-Cookie` |
| `CMP-EAS#provision` | `Provision` | ✅ | 两步；PolicyKey 常驻 header，只在实例内存 |
| `CMP-EAS#folderSync` | `FolderSync` | ✅ | 每次取全量树；增量 key 只用于监测变更 |
| `CMP-EAS#sync` | `Sync` | ✅ | 请求体最小化；窗口 25；附件元数据解析 `DisplayName`/`FileReference`/`EstimatedDataSize`/`ContentId`（2026-11-21） |
| `CMP-EAS#syncWrite` | `Sync` + `Commands` | ✅ 已实现并真机取证（T-1114-12，2026-11-14） | `Change/Read=1` 与 `Delete`；网关接受并返回新 key（R16 已关闭，证据见任务证据 `r16-real-gateway.txt`） |
| `CMP-EAS#fetchBody` | `ItemOperations`/`Fetch` | ✅ | 先取 20 万字符 HTML；`Truncated=1` 才免上限重取；返回 `FetchedBody{text,isHTML,isTruncated}` |
| `CMP-EAS#fetchAttachment` | `ItemOperations` | ✅ | `FileReference` 直取，base64 解码；payload 在 `Response/Fetch/Properties/Data`（playbook §5.5） |
| `CMP-EAS#send` | `SendMail` | ✅ | MIME 为 opaque 原始字节；返回 `200` + 0B 判成功 |
| `CMP-EAS#ping` | `Ping` | ✅ 方法存在 / ❌ 网关不支持长轮询 | 三档心跳均 `Status=4`（playbook §5.2）；方法仅作复测 |
| `CMP-EAS#moveItems` | `MoveItems` | ⬜ 未实现 | 移动留 `PendingOps` 工序；本批删除走 Sync `Delete`，不用 `MoveItems` |
| `CMP-EAS#search` | `Search`/`Find` | ❌ 不可用 | GAL `Store Status=2`；降级本地搜索 |

实测环境与线格式见 `design/components/CMP-EAS/playbook.md`（同目录）。

## 契约卡：EASClient v1（协议层）

- 签名（摘要）：

  ```swift
  public struct EASConfiguration: Sendable { host, account, password, domain, deviceID, deviceType, protocolVersion, allowInsecureTLS }
  public struct EASClient {
      public init(configuration: EASConfiguration, transport: any EASHTTPTransport)
      public func options() async throws -> EASServerCapabilities
      public func provision() async throws -> String
      public func currentPolicyKey() -> String?
      public func folderSync(syncKey: String = "0") async throws -> FolderSyncResult
      public func sync(collectionID:syncKey:window:filterType:bodyPreviewCharacters:change:) async throws -> SyncResult
      public func fetchBody(collectionID:serverID:truncationSize:) async throws -> FetchedBody
      public func fetchAttachment(fileReference:) async throws -> Data
      public func send(mime:clientID:) async throws -> String
      public func ping(collectionID:heartbeatSeconds:) async throws -> PingResult
  }
  ```

- 不变量：所有请求带 `DeviceId` 与协议版本头；`PolicyKey` 缺失时先 `provision()`；WBXML 以真实样本为准（NUL 结尾字符串、opaque blob）；`fetchBody` 必须读 `Truncated` 与 `Type`。
- 错误映射（`EASError`，实测）：

  | 现象 | `EASError` | 可重试 |
  |---|---|---|
  | HTTP 401（读） | `authFailed` | 否 |
  | Sync 写命令 401 | `deviceNotRegistered` | 否 |
  | `SendMail` 401 | `authFailed` | 否（既有 pinned 行为，本批不改） |
  | `200` 空 body（`FolderSync`/`ItemOperations`） | `deviceNotRegistered` | 否 |
  | `200` 空 body（`Sync` 读或写） | `syncKeyInvalid` | 是（重建，2026-11-17 实测） |
  | Sync 响应缺 `Collection/Status` | `syncKeyInvalid` | 是（重建，2026-11-17 实测） |
  | HTTP 449 / 策略拒绝 | `policyRequired` | 否（先 Provision） |
  | Sync `Status=3/4` | `syncKeyInvalid` | 是（重建） |
  | HTTP 503 + `Retry-After` | `throttled` | 是 |
  | HTTP 502（约 20s 后） | `protocolRejected` | 否 |
  | HTTP 444 | `gatewayRejected` | 否 |
  | `ItemOperations` 的 `Fetch/Status≠1`（如 6=引用失效） | `permanent`（detail 带状态码） | 否 |
  | 网络超时 | `transient` | 是 |
  | 其它 4xx/5xx | `permanent` / `malformedResponse` | 视码 |

- 幂等 / 顺序 / 并发：`send` 带 `ClientId`；同账号串行由调用方保证；本层不做跨账号并发假设。
- 超时 / 取消 / 背压：命令级 60s；附件请求单独 600s 资源预算（`EASClient.attachmentResourceTimeout`，2026-11-21）；取消传播到 URLSession；附件整包读取（未流式落盘）。
- 一致性 / 可见性：只做单次请求语义。
- 兼容性：协议版本按 `16.1 → 14.1 → 14.0` 降级并持久化；PolicyKey 不持久化（见模块卡）。
- 契约测试：`EASClientTests` 21 例 + `WBXMLTests` 6 例（golden 字节、错误映射表、401/449/503/空 200/坏 body、截断重取）。

## 设计增量（2026-11-17，T-1117-02）

真机实测（`Sync` 与 `FolderSync` 同会话同一 PolicyKey）：`FolderSync` 回 `200`/699B，紧随其后的 `Sync` 回 **`200`/0B**，而用同一 PolicyKey 的 `ItemOperations` 正常；同一 key 数分钟后再发，回 `200`/35B、`Collection/Status=3`。即「0 字节 200」在本网关上同时是「请求被吞（含 sync 状态不可用）」与「设备未放行」的答案，客户端无法从响应本身区分。

据此收窄判定（不改网关）：

- `EASClient.sync` 的 `200` 空 body 与「缺 `Collection/Status`」都抛 `syncKeyInvalid`，走 `SyncEngine` 既有的 `resetCollection` → key `0` 重建；`FolderSync`/`ItemOperations`/`Provision` 的空 body 仍抛 `deviceNotRegistered`，设备级信号由每次 `syncOnce` 的第一条命令 `FolderSync` 保证先后顺序。
- 同一设备并发两条 `Sync` 时实测一条正常、另一条回 12 字节残缺体（无 `Collection/Status`）；该残缺体的归类同上，由重建吸收。

## 设计增量（2026-11-21，附件下载修复）

真机（`mail.hundsun.com`，直接跑生产 `EASClient.fetchAttachment`）取证：网关把附件内容放在
`ItemOperations/Response/Fetch/Properties/Data`；客户端此前只读直挂 `ItemOperations/Data`，于是所有附件都抛
`malformedResponse`（经 `EASAdapter` → `.unsupported` →「网关返回了暂不支持的结果」），而数据其实已完整返回。

改动：

- `fetchAttachment` 先判 `ItemOperations/Status` 与 `Response/Fetch/Status`（`≠1` 抛 `permanent`，detail 带状态码；
  `6` = `FileReference` 失效），再取 `Response/Fetch/Properties/Data`；直挂 `ItemOperations/Data` 保留为兼容路径。
- 附件请求携带 `EASHTTPRequest.resourceTimeout = EASClient.attachmentResourceTimeout`（600 秒）；`URLSessionTransport`
  按预算缓存会话，其它命令仍是 120 秒。依据：网关约 6 s/MB、整包 base64，28.7MB 在旧 120s 预算下会被切断。
- 25MB 上限（`T-SCN-0005-02`）本批**不实现**，维持既有欠账；`AttachmentName` 回退与断点续传同样未动（网关不支持 `Range`）。

证据：`history/works/2026-11-21-attachment-fetch/evidence/`（原始 WBXML、解码后的 xlsx、耗时与失效引用响应）。

## 设计增量（2026-11-21，附件 ContentId）

`Sync` 的 `<Attachment>` 实测还带 `<ContentId>`（与正文 `cid:` 逐字一致）与 `<IsInline>`（内联附件为 1）；
首版只解析 `DisplayName`/`FileReference`/`EstimatedDataSize`，Foxmail 这类不透明 `cid:` 因此无法定位附件。

- `EASAttachment` 增加 `contentID`，`parseMessage` 读 `ContentId`；`IsInline` 暂不解析、不落库。
- 由 `EASAdapter` 映射到 `MailDomain.Attachment.contentID`，`MailStore` v11 持久化；
  匹配规则见 `CMP-SCN-READ`，决策见 `history/decisions/2026-11-21-inline-image-content-id.md`。
- 不改命令形状、不增加请求；网关不返回 `ContentId` 时保持 `nil`，旧匹配规则照旧。

## 实现进度（2026-11-14）

| 能力 | 代码 | 测试 |
|---|---|---|
| 编解码（NUL 字符串/opaque/code page） | ✅ `WBXML.swift` | golden 字节 + 回环 6 例 |
| `options/provision/folderSync` | ✅ | stub 传输 + 真机 |
| `sync`（信封、key、status 3/4、MoreAvailable） | ✅ | 5 例（含 `To`/`Cc` 回放、空白归一；Collection 内与顶层两种 `MoreAvailable`） |
| Sync 写命令（`Change/Read=1`、`Delete`） | ✅ 已实现并真机取证（T-1114-12，2026-11-14） | golden 请求 + 写 401/3/4 测试绿；真机 `Read=1`/`Delete` 均 `Collection/Status=1` 并返回新 key；删除目标进入「已删除邮件」 |
| `fetchBody`（HTML/纯文本/截断重取） | ✅ | 3 例 |
| `fetchAttachment` / `send` | ✅（2026-11-21 真机取证：`Response/Fetch/Properties/Data`） | 4 例（嵌套/直挂/`Fetch/Status=6`/600s 预算）+ 3 例 |
| `ping` | ✅ 方法 | 真机三档均 `Status=4` |
| `moveItems` / `search` | ⬜ / ❌ | — |

## 验证计划

| 维度 | 证明方式 |
|---|---|
| 编解码 | 每命令 XML → 字节 → XML round-trip；样本来自探针脱敏件 |
| 错误映射 | stub 传输回放 401/449/444/502/503/空 200 与 Sync 3/4 |
| 协议降级 | 模拟 16.1 失败后降 14.1，断言请求头（按需补） |
| 超时/限流 | 慢响应与 `Retry-After`；不在本层重试 |
| 安全 | 凭据只走 TLS、不落日志；`X-MS-PolicyKey` 不进普通日志 |

## 依赖与禁止边

- 禁止：`EASClient` → `MailStore`/`SyncEngine`/`Scenes`；契约里出现 WBXML 元素名、HTTP 头、URLQuery（`EASAdapter` 转换后不泄漏）。
- 允许：`EASAdapter` 构造并使用；`uumailctl` 诊断命令直连（D8 例外）；只有组合根构造具体类型。

## 设计增量：Sync Cc（T-1114-02，已实现 2026-11-14）

- 网关可达性已证（2026-11-14 真机 Sync 回放，收件箱窗口 25 封）：抽样邮件的 `ApplicationData` 同时返回 `To` 与 `Cc`，`Cc` 为可选字符串；因此按 REQ-0012 继续实现，不触发「不返回则停止」分支。证据见 `CMP-EAS/playbook.md` §5.3。
- `EASMessage` 增 `cc: String?`，放在初始化参数尾部、默认 `nil`；`parseMessage` 从 `ApplicationData/Cc` 读取，去掉首尾空白，空字符串/纯空白归一为 `nil`。
- `EASClientTests.syncResponse` fixture 已补 `To`/`Cc`：`parsesEnvelopes` 同时断言 `EASMessage.to`、`EASMessage.cc`；`blankCcIsNil` 钉住空白与缺失都归一为 `nil`。
- 线格式 token 已具备（`Sources/EASClient/Resources/eas_tokens.json` 的 Email page 2 `Cc` token 23）；不在场景层拼 WBXML，不改错误映射与协议命令。

## 设计增量：Sync 写命令（T-1114-10，2026-11-14 设计；T-1114-12 已实现）

- 新增值类型与可选参数（读请求默认 `nil`，既有调用点不变）：

  ```swift
  public enum EASSyncChange: Equatable, Sendable {
      case read(serverID: String)
      case delete(serverID: String)
  }
  public func sync(collectionID: String, syncKey: String = "0", window: Int = 25,
                   filterType: Int = 5, bodyPreviewCharacters: Int = 500,
                   change: EASSyncChange? = nil) async throws -> SyncResult
  ```

- 写请求（`change != nil`）只发最小体：
  `Sync/Collections/Collection/{SyncKey, CollectionId, Commands}`；不带 `WindowSize`、`Options`、`BodyPreference`。
  - `.read`：`<Commands><Change><ServerId>…</ServerId><ApplicationData><Read>1</Read></ApplicationData></Change></Commands>`
  - `.delete`：`<Commands><Delete><ServerId>…</ServerId></Delete></Commands>`
  - 元素顺序与 token 页以 playbook §3/§4 与 golden fixture 为准；一次只发一条命令。
  - 删除语义：不显式带 `DeletesAsMoves`，按 EAS 默认（移到「已删除邮件」）处理；T-1114-12 探针必须确认目标进入「已删除邮件」而非被永久删除。若网关默认是永久删除，停下并补 `DeletesAsMoves=1` 或重议 REQ-0014 的「不永久删除」约束。
- 响应沿用现有解析：`Collection/Status=1`、`SyncKey` 必须存在；`Commands` 里的 `Add/Change/Delete` 照常解析；`MoreAvailable` 原样返回（实测在 `Collection` 内，`Sync` 顶层形状兼容）。写响应会携带整页 `Add`/`Change`/`Delete` delta 与 `MoreAvailable`（真机样本 25 条/页），这是正常分页信号：由上层 `commit*` 与本地效果、新 key 同事务应用，剩余页由下一轮增量同步继续消费，**不拒绝提交**。
- **R16 真机结论（2026-11-14）**：`Change/ApplicationData/Read=1` 与 `Delete/ServerId` 均被网关接受（HTTP 200，`Collection/Status=1`，返回新 `SyncKey`，无逐条命令 `Status`）；读回确认 `Read=1` 生效；删除后收件箱不再返回该 `ServerId`，在「已删除邮件」（`Type=4`）中可查到同一封，未永久删除。重复删除同一 `ServerId` 仍返回 `Status=1` 与新 key（not-found 视为成功，无独立状态）。证据：`task-spaces/20261114-232232/evidence/r16-real-gateway.txt`、`r16-write-responses.txt`、`r16-probe.swift`。
- 错误：写命令 HTTP 401 → `EASError.deviceNotRegistered`（playbook §6）；读 401 仍 `authFailed`；`SendMail` 既有 401 → `authFailed` 不改（pinned test）。`Status=3/4` → `syncKeyInvalid`；缺失 `SyncKey`/坏 body → `malformedResponse`。
- 前置门（R16，T-1114-12）：**已通过（2026-11-14 真机）**。一条 `Change/Read=1` 与一条 `Delete` 均被接受并返回新 key；响应携带整页 delta 与 `MoreAvailable`；删除进入「已删除邮件」；重复删除同 `ServerId` 为 `Status=1`。证据与探针见任务证据目录。
- 测试：`EASClientTests` 补两条 golden 请求字节、写响应新 key、写 401、读 401 不回归、`Status=3/4`、缺失 key；既有 27 例不回归。
- 尺寸：实现后 `EASClient` 803 行、组件 1227 行（预算 1500）。

**实现（2026-11-14）**：`EASClient.sync(change:)` 支持 `.read`（`Change/ApplicationData/Read=1`）与 `.delete`（`Delete/ServerId`），写请求只带 `SyncKey/CollectionId/Commands`；写 401 → `deviceNotRegistered`，读 401 仍 `authFailed`。`EASClientTests` 32 例绿，含两条 golden 请求体、写 key、写 401/3/4、`Collection` 内与顶层 `MoreAvailable`。**R16 已取证（2026-11-14 真机）**：两命令均被接受并返回新 key；`MoreAvailable` 在写响应中是正常分页；not-found 为成功 no-op；删除进入「已删除邮件」。证据见 `task-spaces/20261114-232232/evidence/r16-real-gateway.txt`。

## 设计增量：会议邀请与重复规则解析（REQ-0029 / REQ-0030，2026-11-24，已实现）

- 来源：2026-11-24 实测（`ItemOperations/Fetch`，临时探针，未入库）：本网关在邮件信封里返回 `MessageClass=IPM.Schedule.Meeting.Request`、`ContentClass=urn:content-classes:calendarmessage` 与完整 `MeetingRequest` 子树；同一响应里 `Body/Type=2`（HTML），**要 MIME（`BodyPreference Type=4`）也只回 HTML**，所以 ICS 原文拿不到，必须按结构化字段重建（与 `REQ-0030` 的 `.ics` 自生成口径一致）。
- `EASMessage` 新增（additive，`public`）：

  ```swift
  public var messageClass: String?
  public var meeting: EASMeeting?

  public struct EASMeeting: Equatable, Sendable {
      public var uid: String?
      public var start: Date?
      public var end: Date?
      public var allDay: Bool
      public var dtstamp: Date?
      public var location: String?
      public var organizer: String?
      public var reminderMinutes: Int?
      public var responseRequested: Bool
      public var busyStatus: Int?
      public var messageType: Int?          // 1 初始 / 2 更新 / 3 信息 / 4 过期 / 5/6 委派
      public var instanceType: Int?         // 0 单次 / 1 主系列 / 2 单次实例 / 3 例外 / 4 孤儿
      public var recurrenceId: Date?        // 例外实例的原始开始时间（UTC）
      public var timeZone: EASMeetingTimeZone?
      public var recurrence: EASRecurrence?
  }

  public struct EASMeetingTimeZone: Equatable, Sendable {
      public var name: String?          // "China Standard Time"
      public var biasMinutes: Int       // -480 = UTC+8
  }

  public struct EASRecurrence: Equatable, Sendable {
      public var type: Int              // 0/1/2/3/5/6；4 不存在
      public var interval: Int?
      public var until: Date?           // Compact DateTime "YYYYMMDDTHHMMSSZ"，UTC
      public var occurrences: Int?
      public var daysOfWeek: Int?       // 位掩码 1=日 2=一 4=二 8=三 16=四 32=五 64=六
      public var dayOfMonth: Int?
      public var weekOfMonth: Int?      // 1-4，5 = 最后
      public var monthOfYear: Int?
      public var firstDayOfWeek: Int?   // 0=周日 … 6=周六
  }
  ```

- `parseMessage` 增读：`MessageClass`；`MeetingRequest` 子树（`AllDayEvent/StartTime/EndTime/DtStamp/Location/DisplayName/Organizer/Reminder/ResponseRequested/BusyStatus/MeetingMessageType/InstanceType/RecurrenceId/TimeZone/UID`）；重复规则在邮件里是 **`Recurrences` 包装下的单个 `Recurrence`**（不是 `Recurrence` 直属），按 `Recurrences/Recurrence` 取；`Recurrence` 的 `Until` 用 Compact DateTime 解析（`YYYYMMDDTHHMMSSZ`），其它时间用 ISO-8601（`2026-11-19T01:30:00.000Z`）。
- **`TimeZone` blob 只解析前两段**（2026-11-24 用真实样本 base64 解码确认）：前 4 字节 int32 小端 = `Bias`（分钟，`-480` 表示 UTC+8，即 `offset = -bias`），偏移 4 起 64 字节为标准时区名（32 个 UTF-16LE 字符，`"China Standard Time"`，NUL 截断；规范 `[MS-ASDTYPE] 2.7.6` 的 172 字节定长结构，**无版本头**）。其后的 `StandardBias/DaylightBias/StandardDate/DaylightDate` 不解析——本部署在 `Asia/Shanghai`（无夏令时），跨时区/夏令时的展开精度登记为限制（`plan/risks.md` R56 与 `plan/open-questions.md` Q5）。
- 错误模式：`MeetingRequest` 缺 `StartTime`/`UID` 时 `meeting` 仍返回（字段可空），不抛；`Until`/时间解析失败置 `nil` 并保留原串于 `EASError.malformedResponse` 之外——本层不因单个坏字段让整批 Sync 失败（与 `parseMessage` 既有「坏附件只跳过该条」口径一致）。
- 不改：`Sync` 请求体（`Options` 最小化，playbook §3）、`BodyPreference`、`fetchBody`/`fetchAttachment`、`send`；不新增 EAS 命令；不调 `MeetingResponse`（后续 B 方案）。
- 测试（`EASClientTests`）：样本 XML（脱敏）覆盖：单次会议、每周重复（`Type=1`+`DayOfWeek=2`）、每月第 N 个周一（`Type=3`+`WeekOfMonth`+`DayOfWeek`）、`Until` compact 解析、`TimeZone` blob 解码（-480 / China Standard Time）、缺字段容错、非会议邮件（无 `MeetingRequest`）。

## 实现（2026-11-24，T-1124-05）

- `EASMeeting`/`EASRecurrence`/`EASMeetingTimeZone` 与 `EASMessage.messageClass`/`meeting` 落在
  `Sources/EASClient/EASClient.swift`；`MeetingRequest` 子树、`Recurrences/Recurrence`、Compact `Until`、
  `TimeZone` blob（`Bias` + 名称）均按设计解析，坏字段只丢该字段。
- 测试：`Tests/EASClientTests/EASClientTests.swift` 新增 3 例（完整请求、普通邮件、畸形时区块）。
## 设计增量：Drafts 文件夹写命令（REQ-0044，2026-11-27，P3，已实现）

- 新增 `EASDraft`/`EASDraftWriteResult` 与 `createDraft/updateDraft/deleteDraft`：同一 `Sync` 命令的 `Commands/Add|Change|Delete`，Add 带 `ClientId`、`ApplicationData`（`To`/`Cc`/`Subject`/`Body`（Type=2 HTML））；响应解析 `Collection/SyncKey` 与 `Responses`（`ServerId`/`Status`）。
- 错误映射沿用：collection status 3/4 → `syncKeyInvalid`，其它非 1 → `permanent`；空 body 仍按既有写路径处理。
- 真实网关实测（2026-11-27，临时库）：`Sync Add`/`Sync Delete` 在 Drafts 文件夹可用；`Add`/`Delete` 响应返回的 `SyncKey` 被下一次 `Sync` 以 status 3/4 拒绝（写后需重新 `SyncKey=0` 引导）；Drafts 文件夹**为空**时窗口 `Sync` 也返回 3/4，而有草稿时正常。证据 `task-spaces/20261127-152500-draft-smoke/probe/{smoke4.txt,keyprobe2.txt,emptytest.txt}`。

## 设计增量：运行期凭据与写 401 归类（REQ-0045 / SCN-0032，2026-12-08，P1，已实现）

- `EASClient` 新增可选 `passwordProvider: @Sendable () async -> String?`（init 默认 nil，旧调用不变）：每次请求取当前密码拼 `Authorization`，为 nil 时仍用 `configuration.password`。运行期真源是组合根的 `CredentialBox`（见 `CMP-ROOT`）。
- 新增 `EASClient+WriteClassification.swift`：`classifyWriteFailure(_:)` 在写命令 401（`deviceNotRegistered`）后用同凭据发一次 `OPTIONS`；探测 401 → `authFailed`，探测成功 → 保持 `deviceNotRegistered`。错误类型仍是 `EASError`，不进入 adapter。
- 401 语义更新：写 `Sync` 的 401 不再无条件 `deviceNotRegistered`，最终结果由探测决定；读 401 与 `SendMail` 401 不变。
- 尺寸：`EASClient` 1226 行、`EASClient+WriteClassification` 20 行（组件 1331/1500）。`EASClient` 超出 SwiftLint 400 行基线，本次按新增行数更新基线计数；拆文件另立工序。
- 测试：`Tests/EASClientTests/EASCredentialTests.swift`（provider 逐请求生效、无 provider 时静态密码）；`EASAdapterTests`（写 401 + 探测 401 → `authFailed`；探测 200 → `deviceNotRegistered`）。
