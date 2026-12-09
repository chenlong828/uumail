---
layer: plan
module: global
scope: project:uumail
status: current
updated: 2026-12-09
---

# 路线图

只记里程碑、工序与依赖。需求状态看 `requirements/`，设计真相看 `design/`。

当前计划看「当前状态 / 里程碑 / 工序 / 批次纪律 / 排序约束」；历史任务表已归档，见文末链接。

## 当前状态（2026-12-09）

- **最新发布**：`v0.9.0`（首个公开版，2026-12-09）。GitHub Releases 提供 `.app` 下载；构建记录见 `dist/build-info.txt`。
- **代码基线**：521 tests / 89 suites 通过；架构 4 门通过；SwiftLint 基线外 0；`check-project.py --full` 仍有 1 个存量 error（`CMP-HTML` 439/420，2026-12-09 实测，未收口）。
- **文档证据**：34 张场景卡中 28 张 `verified`，6 张仍是 `designed`（`SCN-0001…0006`）；47 张需求卡中 36 张 `delivered`，其余为早期核心卡的 `accepted`/`draft`。
- **2026-12-09 收口**：`REQ-0047` + `W-REFACTOR-02`。账号/文件夹存储拆到 `CMP-ACCOUNT-STORE`（`CMP-STORE` 1083→996，`U-02` 出清）；`resetCollection` 级联删除搜索索引、打开库时清孤儿并按空闲页阈值 `VACUUM`。本机真实库 69.34 MB → 8.26 MB（自动清理，空闲页 3.9 MB 未及阈值未 VACUUM）→ 4.76 MB（一次手工 VACUUM）。过程记录 `task-spaces/20261209-1510-storage-leak/`。
- **下一优先级**：① R73 场景证据收口（补 `SCN-0001…0006` 的 3 正 1 反与真机冒烟）→ ② R13 待发/失败角标 → ③ M4 延后项（`PendingOps`、`mail.lock`、Exchange 日历集合）。
- **发布前人工项**：真实鼠标多选/批量删除、深色/225%/VoiceOver、日历像素与 `NSWorkspace`、真实改密后的重认证；详见各场景卡与发布记录。

## 里程碑

| 里程碑 | 范围 | 状态 |
|---|---|---|
| M0 协议探针 | EAS 通道、线格式、设备身份与命令覆盖 | 已完成（`history/works/2026-11-09-eas-probe/`） |
| M1 只读客户端 | 账号接入、文件夹树、收件箱同步、列表/正文、附件、离线缓存 | 功能已完成并在真实网关使用；`SCN-0001…0005` 仍 `designed`，证据待 R73 收口 |
| M2 发送与草稿 | Outbox、`SendMail`、回复/转发、全部回复、草稿与 Sent | 功能已完成（含服务器 Drafts 双向同步）；`SCN-0006` 仍 `designed`，证据待 R73 收口 |
| M3 体验 | 通知、搜索、已读/删除、主题/字号、日历、浮窗、草稿箱、多选删除 | 已完成；场景卡与发布前人工项见 `design/scenarios/` |
| M4 加固 | 限流退避、附件缓存、安全基线、5k 性能 | 基线已完成（`history/works/2026-11-09-m4-hardening/`）；`PendingOps` 等延后项见 `risks.md` |

## 工序

### 在飞 / 待办

| 事项 | 里程碑 | 依赖 | 下一步 |
|---|---|---|---|
| R73 核心场景证据收口 | M1/M2 | 功能已交付 | 补 `SCN-0001…0006` 的 3 正 1 反与人工冒烟，逐张转 `verified`；不改功能 |
| R13 outbox 待发/失败角标 | M3 | W-M3-17 已完成 | 列表/状态栏显示 pending/failed 数；见 `risks.md` R13 |
| M4 延后项 | M4 | 各设计门 | `PendingOps`（P1）、`mail.lock` 进程租约、Exchange 日历集合（新需求）；见 `open-questions.md` |

### 已完成（索引）

- **文档与结构**：W-DOC-01、W-SCN-REFACTOR、W-REFACTOR-02、W-REFACTOR-03、W-REFACTOR-04（过程记录见 `task-spaces/` 与文末[历史任务表](../history/works/2026-12-09-roadmap-task-tables/task-tables.md)）。
- **M1**：W-M1-01 账号接入（`history/works/2026-11-09-m1-account-access/`）、W-M1-02 文件夹树、W-M1-03 收件箱同步、W-M1-04 正文/附件（功能已完成；场景证据归 R73）。
- **M2**：W-M2-01 Outbox/发信、W-M2-02 回复/转发/草稿、W-M2-03 全部回复（任务表见文末[历史任务表](../history/works/2026-12-09-roadmap-task-tables/task-tables.md) §W-M2-03）。
- **M3**：W-M3-01 Ping/通知、W-M3-02 本地搜索、W-M3-03 已读/删除、W-M3-04 主题、W-M3-05 信封头、W-M3-06 远程开关/手动置读、W-M3-07 字号、W-M3-08 HTML 回复、W-M3-09 收件人联想、W-M3-10 候选宽度、W-M3-11 ATS、W-M3-12 内联图、W-M3-13 附件交互、W-M3-14 ContentId、W-M3-15 宽表/附件条、W-M3-16 日历、W-M3-17 浮窗、W-M3-18 列宽/双击、W-M3-19 顶部切换/Sent、W-M3-20 日历两栏、W-M3-21 撰写顶栏、W-M3-22 顶栏分组、W-M3-23 草稿箱、W-M3-24 草稿同步、W-M3-25 姓名宽度、W-M3-26 转发卡死、W-M3-27 重认证、W-M3-28 多选删除、W-M3-29 本地库空间回收。
  - 每项的任务表与验收记录：见文末[历史任务表](../history/works/2026-12-09-roadmap-task-tables/task-tables.md)对应 `§W-M3-xx`；W-M3-29 的过程记录在 `task-spaces/20261209-1510-storage-leak/`。

## 批次纪律

- 每个工序一次立一个 `task-spaces/<run>/` 目录（历史工序在 `history/works/`）；任务表、brief、result、review 都放该目录，路线图只保留索引与状态。
- 组件级 WIP=1：同一时刻只有一个在飞任务改同一组件；共享 CMP-SYNC 的任务错峰。
- 证据收口优先于新功能：R73 的场景证据与人工冒烟未收口前，不把对应里程碑标为完成。

## 排序约束（2026-12-09 复核）

- **R73 仍欠证据**：`SCN-0001…0006` 仍未 `verified`。`v0.9.0` 已按实际能力发布；补齐 3 正 1 反与人工冒烟前，不把 M1/M2 标为完成。
- **R13 下一批**：outbox 待发/失败角标，位于列表/状态栏。
- **M4 延后项**：Q2 `PendingOps`（P1）、Q3 `mail.lock`、Q6 Exchange 日历集合（新需求，先 P1）。
- **结构**：W-REFACTOR-02/03/04 已完成；`CMP-STORE` 回到预算内（996/1000），`CMP-HTML` 439/420 仍是存量债务。
- **继续延后**：R49/R53/R54/R55/R60/R61（技术欠账，不排下一批）。
- 历史拍板依据：`history/decisions/2026-11-24-risk-review-decisions.md`；仍未关闭的风险见 `risks.md`。

## 历史任务表

已完成工序的任务表、验收记录与过程记录缺口已归档到 [2026-12-09-roadmap-task-tables/task-tables.md](../history/works/2026-12-09-roadmap-task-tables/task-tables.md)（`W-M2-03`…`W-M3-28`）。该文件只读，不参与现行排期。

当前计划以本页「当前状态 / 里程碑 / 工序 / 批次纪律 / 排序约束」为准。
