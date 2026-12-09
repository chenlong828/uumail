---
layer: works
module: mail
scope: project:uumail
status: active
updated: 2026-12-09
---

# 结果：W-REFACTOR-02 + REQ-0047

## 验收

| 项 | 结果 |
|---|---|
| `SCN-0034` 3 正 1 反 | `T-SCN-0034-01..04` 全绿（`StorageMaintenanceTests`，4 例） |
| 全量测试 | **521 tests / 89 suites** 全绿（本次新增 8 例：4 场景 + 4 组件） |
| 架构门 | 4/4（import 白名单、场景互调、`AppComposition` 193/200、组合根无业务 switch） |
| SwiftLint | 基线外 0；基线 46→43（收窄，逐条 diff 无新增） |
| 项目规则 | `check-project.py --changed`：新增 error 0；全量仅剩存量 `CMP-HTML` 439/420（非本工序） |
| 预算 | `CMP-STORE` **996/1000**（原 1083，`U-02` 出清）；`CMP-ACCOUNT-STORE` **239/250** |
| 真实库 | 新构建首次打开自动清理（索引 4 850 → 144、`messages`=索引=144、无孤儿）后 69.34 MB → 8.26 MB；空闲页 3.9 MB 未及 4 MB 阈值，手工 `VACUUM` 到 **4.76 MB**，`integrity_check = ok`，搜索照常命中；备份 `mail.sqlite.bak-20261209`（8.26 MB，清理后状态） |

## 结论落点

| 结论 | 落点 |
|---|---|
| 任务与过程记录 | `task-spaces/20261209-1510-storage-leak/{brief,design,review,result}.md` |
| 需求 | `doc/requirements/REQ-0047-local-store-hygiene.md`（`delivered`） |
| 场景 | `doc/design/scenarios/mail/receive/storage-hygiene/scenario.md`（`SCN-0034`，`verified`） |
| 新组件 | `doc/design/components/CMP-ACCOUNT-STORE/spec.md`（模块卡、契约卡、数据所有权、验证计划） |
| 存量组件增量 | `doc/design/components/CMP-STORE/spec.md`（预算 996、复位级联、启动维护、回收顺序） |
| 架构 | `doc/design/architecture.md` §2.1 入口、§2 组件清单、§5 数据所有权、§7 债务、§8.5 决策 |
| 排期 | `doc/plan/roadmap.md`：`W-REFACTOR-02` 完成、`W-M3-29` 完成、当前状态与索引 |
| 风险 | `doc/plan/risks.md` R45 更新为 996/1000、R76 补级联样板 |
| 规则与基线 | `Scripts/project-rules.json`（新组件 + 维护文件）、`Scripts/project-baseline.json`（`U-02\|CMP-STORE` 996）、`Scripts/swiftlint-baseline.json`（收窄） |
| 构建 | `dist/uumail.app`（`make-app.sh`）与 `dist/build-info.txt` |

## 未决 / 残项

- `CMP-HTML` 439/420 存量 `U-02` error（本工序未触碰，保持红）。
- 附件缓存 86 个孤儿文件（19.9 MB）不回收：2 GB 上限内，文件级 GC 未引入。
- 首次压缩大库的启动耗时只在本机 69 MB 样本上测过，未做人工冒烟。
- Q1 三个月保留期清理未实现；本次的级联清理可作其样板（R76）。
