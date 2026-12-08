---
layer: history
module: mail
status: frozen
updated: 2026-12-08
---

# 密码变更后的自动重认证（2026-12-08）

## 背景

`REQ-0045` 录入前，现状是：服务器改密后，读同步 401 → `authFailed`，`SyncScene` 把自动刷新一停到底；写 401（标记已读/删除/草稿写）被映射成 `deviceNotRegistered`，给出「设备未登记」的错误指引且不暂停；`SendMail` 401 → `authFailed`，发件落成 `failed_permanent` 且无入口重投；应用内没有重配页，只能改 Keychain/`~/.uumail.env` 后重启，而运行期配置只在启动时读一次。`REQ-0045` 要求认证失效时自动弹密码框并恢复。

用户 2026-12-08 分两轮确认口径：

1. 弹窗只补密码，服务器地址/账号/设备 ID 只读。
2. 取消/稍后后本轮不再自动弹，状态栏保留「重新输入密码…」入口；手动刷新可再触发。
3. 认证成功后自动补发因认证失败的永久失败发件，并立即补一轮草稿同步。
4. 运行期凭据热更新走**凭据盒**（D1=A）。
5. 写命令 401 的归类走**失败后探测**（D2=A）。
6. 只写 Keychain，不自动改写 `~/.uumail.env`（D3=B）；用户本人维护该开发文件，发布版只走 Keychain。

## 决定

### D1 运行期凭据更新：凭据盒

组合根持有 `CredentialBox`（actor，当前密码的唯一运行期真源）；`EASClient` 增加可选的异步密码提供者，每次请求从盒里读；重认证成功后写盒并更新组合根配置，不重建 mailbox 对象图。

- 否决「重建对象图」：会丢选中/滚动/草稿编辑器状态，浮窗与投递泵需重连，测试面更大。
- 否决「存后提示重启」：不满足自动恢复。
- 校验用的网关不注入凭据盒（直接用候选配置的密码），避免用旧密码做校验。

### D2 写操作 401：失败后探测

写命令遇 401 时用当前凭据发一次 `OPTIONS`：探测也 401 → `authFailed`；探测成功 → 维持 `deviceNotRegistered`。

- 否决「统一 authFailed」：设备真实未激活时得到「密码错」指引，丢失 playbook §6 的登记路径。
- 否决「维持现状」：改密期间写操作文案错误且不触发暂停。

### D3 凭据写回：只写 Keychain + dotenv 提示

重认证成功后只更新 Keychain（DEBUG 进程内来源写进程内存储）；若启动来源是 `~/.uumail.env`，界面提示该文件仍是旧密码，App 不写它。启动优先级不变（dotenv 先于 Keychain）。

- 否决「写回生效来源」：应用自动改写明文密码文件，与既有「永不自写该文件」约定冲突，且用户明确不需要。

## 影响

- 新建场景 `SCN-0032`（`mail/access/credential-recovery`），`SCN-0001`/`SCN-0003`/`SCN-0006`/`SCN-0031` 增量断言。
- `EASClient` 公共初始化新增可选密码提供者（兼容扩展）；`SyncScene` 新增恢复入口；`MailboxViewModel` 新增认证失效状态与动作；`AppComposition` 新增 `reauthenticate`。
- 不改 schema、不新增 target/依赖；`SCN-0001` 的接入顺序与「凭据最后写」不变。
- 定级 **P1**；设计提案过程见 `task-spaces/20261208-093500-reauth-prompt/design.md`。
