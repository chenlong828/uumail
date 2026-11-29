#!/usr/bin/env python3
"""项目级规则检查（U-xx 中除语言级之外的部分）。

分工：语言级规则（文件/函数/类型/闭包体量、复杂度、嵌套、参数、强制解包）由
`Scripts/check-lint.sh` + SwiftLint 执行；本脚本只管「这个仓库的结构有没有失守」：

  U-02 组件预算与单文件预算     U-07 跨文件克隆块          U-09 sendability/unsafe 逃逸
  U-10 架构门禁（转调）          U-11 表宽                  U-12 可空列比例
  U-13 命令分派分支              U-14 配置外 env            U-15 非入口输出
  U-17 密钥/凭据字面量           U-18 TODO 年龄             U-19 文档符号引用
  U-20 规格页实测漂移            U-21 弱断言                U-22 skip 测试
  U-23 测试入口覆盖              U-24 单测试文件行数        U-25 编译（--build）
  U-26 提交信号（INFO）          U-29 目标扇出              U-30 依赖与目标白名单
  U-31 规格页入口引用            U-32 单独运行命令          U-33 数据所有权（SQL 落点）
  U-34 规格字段完整性           U-35 文档契约（frontmatter 与路径一致）

判定口径与来源（agent-flow-orchaster js-backend-code-review）一致：
  HARD 规则新增即 FAIL；WARN 规则 report 不阻塞、gate 阻塞；
  ERROR 表示工具/输入不可信，不许当 PASS，退出码 2；
  存量由 baseline 吸收，只降不升；基线只允许「改之前就已存在」的问题进入。

用法：
  python3 Scripts/check-project.py                 # report：全量，只列出基线之外的新问题
  python3 Scripts/check-project.py --gate          # gate：WARN 也算失败
  python3 Scripts/check-project.py --changed       # precheck：只看本次改动，<10s
  python3 Scripts/check-project.py --build         # 追加编译检查（U-25，分钟级）
  python3 Scripts/check-project.py --json          # 机器可读输出
  python3 Scripts/check-project.py --write-baseline  # 管理态：把当前问题写进基线（只降不升）
"""

import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONFIG_PATH = os.path.join(ROOT, "Scripts", "project-rules.json")
BASELINE_PATH = os.path.join(ROOT, "Scripts", "project-baseline.json")

# 由 SwiftLint 执行的规则：本脚本只报 SKIP，不重复实现（避免两套阈值打架）
DELEGATED = [
    ("U-01", "文件行数", "check-lint.sh / file_length"),
    ("U-03", "函数行数", "check-lint.sh / function_body_length"),
    ("U-04", "参数个数", "check-lint.sh / function_parameter_count"),
    ("U-05", "圈复杂度", "check-lint.sh / cyclomatic_complexity"),
    ("U-06", "嵌套深度", "check-lint.sh / nesting"),
    ("U-08", "强制解包 / try! / as!", "check-lint.sh / force_unwrapping·force_try·force_cast"),
    ("U-27", "单类型体量", "check-lint.sh / type_body_length"),
    ("U-28", "单闭包体量", "check-lint.sh / closure_body_length"),
]


# ---------------------------------------------------------------- 基础设施


def read_json(path):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


def rel(path):
    return os.path.relpath(path, ROOT)


def run(cmd, timeout=240):
    try:
        proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout)
        return proc.returncode, proc.stdout, proc.stderr
    except (OSError, subprocess.TimeoutExpired) as exc:
        return None, "", str(exc)


def walk_swift(rel_dir, ignore=()):
    base = os.path.join(ROOT, rel_dir)
    out = []
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = [d for d in dirnames if d not in (".build", ".git")]
        for name in sorted(filenames):
            if not name.endswith(".swift"):
                continue
            full = os.path.join(dirpath, name)
            relpath = rel(full)
            if any(fnmatch.fnmatch(relpath, pat) for pat in ignore):
                continue
            out.append(relpath)
    return sorted(out)


def read_text(relpath):
    with open(os.path.join(ROOT, relpath), "r", encoding="utf-8", errors="replace") as handle:
        return handle.read()


def line_count(relpath):
    return read_text(relpath).count("\n")


def under(path, prefixes):
    return any(path.startswith(prefix) for prefix in prefixes)


def strip_code(text):
    """注释与字符串字面量置空、保留偏移与换行；用于括号/关键字扫描。"""
    out = []
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
        elif ch == "/" and nxt == "*":
            depth = 1
            out.append("  ")
            i += 2
            while i < n and depth:
                if text.startswith("/*", i):
                    depth += 1
                    out.append("  ")
                    i += 2
                elif text.startswith("*/", i):
                    depth -= 1
                    out.append("  ")
                    i += 2
                else:
                    out.append("\n" if text[i] == "\n" else " ")
                    i += 1
        elif text.startswith('"""', i):
            out.append("   ")
            i += 3
            while i < n and not text.startswith('"""', i):
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
            out.append("   ")
            i += 3
        elif ch == '"':
            out.append(" ")
            i += 1
            while i < n:
                if text[i] == "\\":
                    out.append(" ")
                    i += 1
                    if i < n:
                        out.append("\n" if text[i] == "\n" else " ")
                        i += 1
                    continue
                if text[i] == '"':
                    out.append(" ")
                    i += 1
                    break
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


class Finding:
    __slots__ = ("rule", "level", "key", "file", "line", "message", "value")

    def __init__(self, rule, level, key, file, line, message, value=1):
        self.rule = rule
        self.level = level
        self.key = key
        self.file = file
        self.line = line
        self.message = message
        self.value = value  # 实测值：基线存的是它，当前值 <= 基线值才放行（只降不升）

    def as_dict(self):
        return {"ruleId": self.rule, "level": self.level, "file": self.file,
                "line": self.line, "message": self.message, "value": self.value}


class Metric:
    __slots__ = ("rule", "name", "level", "status", "detail")

    def __init__(self, rule, name, level, status, detail=""):
        self.rule = rule
        self.name = name
        self.level = level
        self.status = status
        self.detail = detail

    def as_dict(self):
        return {"id": self.rule, "name": self.name, "level": self.level,
                "status": self.status, "detail": self.detail}


class Context:
    def __init__(self, config, changed):
        self.config = config
        self.changed = changed
        self.thresholds = config["thresholds"]
        self.components = config["components"]
        self.source_files = walk_swift(config["paths"]["source"], config["paths"]["ignore"])
        self.test_files = walk_swift(config["paths"]["tests"])
        self._lines = {}
        self._text = {}

    def lines(self, relpath):
        if relpath not in self._lines:
            self._lines[relpath] = line_count(relpath)
        return self._lines[relpath]

    def text(self, relpath):
        if relpath not in self._text:
            self._text[relpath] = read_text(relpath)
        return self._text[relpath]

    def touched(self, relpath):
        return self.changed is None or relpath in self.changed

    def component_files(self, spec):
        patterns = self.components[spec]["files"]
        out = []
        for relpath in self.source_files:
            if any(fnmatch.fnmatch(relpath, pat) for pat in patterns):
                out.append(relpath)
        return out


def component_of(ctx, relpath):
    for name, spec in ctx.components.items():
        if any(fnmatch.fnmatch(relpath, pat) for pat in spec["files"]):
            return name
    return None


def count_sites(ctx, files, pattern):
    """按文件统计关键词出现次数（注释/字符串已剥离）。"""
    regex = re.compile(pattern)
    sites = {}
    for relpath in files:
        hits = len(regex.findall(strip_code(ctx.text(relpath))))
        if hits:
            sites[relpath] = sites.get(relpath, 0) + hits
    return sites


# ---------------------------------------------------------------- 规则实现


def rule_u02_budgets(ctx):
    """组件预算 + 单文件预算 + 未归属文件。"""
    findings = []
    details = []
    for name, spec in sorted(ctx.components.items()):
        files = ctx.component_files(name)
        total = sum(ctx.lines(f) for f in files)
        budget = spec.get("budget")
        if budget and total > budget:
            if any(ctx.touched(f) for f in files):
                findings.append(Finding("U-02", "error", "U-02|" + name, "", 0,
                                        "组件 %s 实测 %d 行，超预算 %d（%s）" % (name, total, budget, spec.get("spec", "")),
                                        value=total))
        details.append("%s %d/%s" % (name, total, budget if budget else "-"))

    for entry in ctx.config.get("fileBudgets", []):
        for relpath in ctx.source_files:
            if not fnmatch.fnmatch(relpath, entry["pattern"]):
                continue
            limit = entry["max"]
            lines = ctx.lines(relpath)
            if lines > limit and ctx.touched(relpath):
                findings.append(Finding("U-02", "error", "U-02|" + relpath, relpath, 0,
                                        "%d 行，超单文件预算 %d（%s）" % (lines, limit, entry.get("spec", "")),
                                        value=lines))

    for relpath in ctx.source_files:
        if component_of(ctx, relpath) is None and ctx.touched(relpath):
            findings.append(Finding("U-02", "warning", "U-02|unmapped|" + relpath, relpath, 0,
                                    "未归属任何组件（Scripts/project-rules.json 的 components 未覆盖）"))

    return findings, Metric("U-02", "组件预算", "HARD", "", "；".join(details[:6]) + ("…" if len(details) > 6 else ""))


def rule_u03_scenes_target(ctx):
    """target 级预算（Scenes 由多个组件共享）。"""
    findings = []
    for target, spec in ctx.config.get("targets", {}).items():
        files = [f for f in ctx.source_files if f.startswith("Sources/%s/" % target)]
        total = sum(ctx.lines(f) for f in files)
        budget = spec.get("budget")
        if budget and total > budget and any(ctx.touched(f) for f in files):
            findings.append(Finding("U-02", "error", "U-02|target:" + target, "", 0,
                                    "target %s 实测 %d 行，超预算 %d（%s）" % (target, total, budget, spec.get("spec", ""))))
    return findings, None


def rule_u07_duplicates(ctx):
    """跨文件克隆块：归一化 N 行窗口 → 按文件对把相邻窗口合并成一个区域，按对计数。"""
    min_lines = ctx.thresholds["duplicateBlockLines"]
    windows = {}
    for relpath in ctx.source_files:
        lines = [re.sub(r"\s+", "", ln) for ln in strip_code(ctx.text(relpath)).split("\n")]
        kept = [ln for ln in lines if ln]
        for start in range(len(kept) - min_lines + 1):
            key = "\n".join(kept[start:start + min_lines])
            windows.setdefault(key, set()).add((relpath, start))

    starts_by_pair = {}
    for places in windows.values():
        files = sorted({p[0] for p in places})
        if len(files) < 2:
            continue
        anchor = files[0]
        for other in files[1:]:
            pair = (anchor, other)
            starts_by_pair.setdefault(pair, set()).update(
                p[1] for p in places if p[0] == anchor
            )

    findings = []
    for (file_a, file_b), starts in sorted(starts_by_pair.items()):
        ordered = sorted(starts)
        regions = []
        for start in ordered:
            if regions and start - regions[-1][-1] <= 1:
                regions[-1].append(start)
            else:
                regions.append([start])
        lines_at = ", ".join(str(r[0] + 1) for r in regions[:3])
        findings.append(Finding("U-07", "error", "U-07|%s|%s" % (file_a, file_b), file_a, regions[0][0] + 1,
                                "与 %s 有 %d 处 %d 行重复（%s:%s）"
                                % (file_b, len(regions), min_lines, file_a, lines_at),
                                value=len(regions)))
    return findings, Metric("U-07", "跨文件克隆块", "HARD", "", "%d 个文件对存在重复" % len(findings))


ESCAPE_PATTERNS = [
    r"@unchecked\s+Sendable",
    r"nonisolated\(unsafe\)",
    r"\bwithUnsafe\w*\b",
    r"\bunsafeBitCast\b",
    r"\bTask\.detached\b",
    r"@preconcurrency",
    r"DispatchQueue\.main\.sync",
]


def rule_u09_escapes(ctx):
    findings = []
    allowed = ctx.config["allow"].get("escapes", [])
    total = 0
    for pattern in ESCAPE_PATTERNS:
        for relpath, count in count_sites(ctx, ctx.source_files, pattern).items():
            if under(relpath, allowed):
                continue
            total += count
            if ctx.touched(relpath):
                findings.append(Finding("U-09", "error", "U-09|%s|%s" % (relpath, pattern),
                                        relpath, 0, "%s 出现 %d 处（逃逸构造）" % (pattern, count),
                                        value=count))
    return findings, Metric("U-09", "sendability / unsafe 逃逸", "HARD", "", "共 %d 处" % total)


def rule_u10_architecture(ctx):
    if ctx.changed is not None:
        return [], Metric("U-10", "架构门禁", "HARD", "SKIP", "precheck 不跑全仓架构门")
    cmd = ctx.config["contracts"]["architecture"]
    code, out, err = run(cmd)
    if code is None:
        return [], Metric("U-10", "架构门禁", "HARD", "ERROR", "无法执行 %s：%s" % (" ".join(cmd), err))
    if code != 0:
        first = [ln for ln in (out + err).splitlines() if ln.strip().startswith("FAIL")]
        return ([Finding("U-10", "error", "U-10|architecture", cmd[-1], 0,
                         "架构门禁失败：" + ("；".join(first) if first else "exit=%d" % code))],
                Metric("U-10", "架构门禁", "HARD", "", "转调 " + " ".join(cmd)))
    return [], Metric("U-10", "架构门禁", "HARD", "", "4 门通过")


def parse_tables(ctx):
    """从 Migrations.swift / OutboxStore.swift 的原始 SQL 解析表结构。"""
    tables = {}
    sources = [f for f in ctx.source_files if f.endswith("Migrations.swift") or f.endswith("OutboxStore.swift")]
    pattern = re.compile(r"CREATE\s+TABLE(?:\s+IF\s+NOT\s+EXISTS)?\s+(\w+)\s*\((.*?)\n\s*\);", re.S)
    for relpath in sources:
        raw = ctx.text(relpath)
        for match in pattern.finditer(raw):
            name, body = match.group(1), match.group(2)
            columns = []
            for line in body.split("\n"):
                line = line.strip().rstrip(",")
                if not line or re.match(r"(PRIMARY|UNIQUE|FOREIGN|CHECK|CONSTRAINT)\b", line):
                    continue
                columns.append(line)
            nullable = [c for c in columns if "NOT NULL" not in c and "PRIMARY KEY" not in c]
            tables[name] = {
                "file": relpath,
                "columns": len(columns),
                "nullable": len(nullable),
                "ratio": (len(nullable) / len(columns)) if columns else 0.0,
            }
    return tables


def rule_u11_tables(ctx):
    tables = parse_tables(ctx)
    if not tables:
        return [], Metric("U-11", "表宽", "WARN", "ERROR", "未解析到任何 CREATE TABLE（输入缺失，不能当 PASS）")
    findings = []
    limit = ctx.thresholds["tableMaxColumns"]
    for name, info in sorted(tables.items()):
        if info["columns"] > limit:
            findings.append(Finding("U-11", "warning", "U-11|" + name, info["file"], 0,
                                    "表 %s 宽 %d 列，超过 %d" % (name, info["columns"], limit),
                                    value=info["columns"]))
    widest = max(tables.items(), key=lambda kv: kv[1]["columns"])
    return findings, Metric("U-11", "表宽", "WARN", "", "%d 张表，最宽 %s %d 列" % (len(tables), widest[0], widest[1]["columns"]))


def rule_u12_nullable(ctx):
    tables = parse_tables(ctx)
    if not tables:
        return [], Metric("U-12", "可空列比例", "WARN", "ERROR", "未解析到任何 CREATE TABLE")
    findings = []
    limit = ctx.thresholds["tableMaxNullableRatio"]
    for name, info in sorted(tables.items()):
        if info["ratio"] > limit:
            findings.append(Finding("U-12", "warning", "U-12|" + name, info["file"], 0,
                                    "表 %s 可空 %d/%d=%.1f%%，超过 %.0f%%"
                                    % (name, info["nullable"], info["columns"], info["ratio"] * 100, limit * 100),
                                    value=info["nullable"]))
    worst = max(tables.items(), key=lambda kv: kv[1]["ratio"])
    return findings, Metric("U-12", "可空列比例", "WARN", "", "最高 %s %.1f%%" % (worst[0], worst[1]["ratio"] * 100))


def rule_u13_dispatch(ctx):
    """命令分派：uumailctl 里的 case 标签数（HTTP 路由在本仓的等价物）。"""
    limit = ctx.thresholds["cliMaxDispatchCases"]
    findings = []
    for relpath in ctx.source_files:
        if not relpath.startswith("Sources/uumailctl/"):
            continue
        labels = len(re.findall(r"^\s*case\s", strip_code(ctx.text(relpath)), re.M))
        if labels > limit and ctx.touched(relpath):
            findings.append(Finding("U-13", "error", "U-13|" + relpath, relpath, 0,
                                    "命令分派 %d 个 case，超过 %d；应拆到独立命令函数" % (labels, limit),
                                    value=labels))
    return findings, Metric("U-13", "命令分派分支", "HARD", "", "阈值 %d" % limit)


def rule_u14_env(ctx):
    sources = count_sites(ctx, ctx.source_files, r"ProcessInfo\.processInfo\.environment|\bgetenv\(")
    allowed = ctx.config["allow"]["envRead"]
    findings = []
    total = 0
    for relpath, count in sorted(sources.items()):
        total += count
        if under(relpath, allowed):
            continue
        if ctx.touched(relpath):
            findings.append(Finding("U-14", "error", "U-14|" + relpath, relpath, 0,
                                    "配置外读取环境变量 %d 处（白名单：%s）" % (count, "、".join(allowed)),
                                    value=count))
    return findings, Metric("U-14", "配置外 env 读取", "HARD", "",
                            "共 %d 处，白名单外 %d 处" % (total, len(findings)))


def rule_u15_stdout(ctx):
    sources = count_sites(ctx, ctx.source_files, r"\b(?:print|debugPrint|NSLog|os_log)\(")
    allowed = ctx.config["allow"]["stdout"]
    findings = []
    total = 0
    for relpath, count in sorted(sources.items()):
        total += count
        if under(relpath, allowed):
            continue
        if ctx.touched(relpath):
            findings.append(Finding("U-15", "error", "U-15|" + relpath, relpath, 0,
                                    "非入口输出 %d 处（只允许 %s）" % (count, "、".join(allowed)),
                                    value=count))
    return findings, Metric("U-15", "非入口输出", "HARD", "",
                            "共 %d 处，白名单外 %d 处" % (total, len(findings)))


SECRET_PATTERNS = [
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
    r"\bAKIA[0-9A-Z]{16}\b",
    r"\bghp_[A-Za-z0-9]{36}\b",
    r"(?i)\b(?:password|passwd|secret|api[_-]?key|access[_-]?token)\s*[:=]\s*\"[^\"]{8,}\"",
]


def rule_u17_secrets(ctx):
    allowed = ctx.config["allow"].get("secrets", [])
    findings = []
    for relpath in ctx.source_files + ctx.test_files:
        if under(relpath, allowed):
            continue
        text = ctx.text(relpath)
        for pattern in SECRET_PATTERNS:
            matches = re.findall(pattern, text)
            if not matches:
                continue
            line = text[:text.find(matches[0])].count("\n") + 1
            findings.append(Finding("U-17", "error", "U-17|%s|%s" % (relpath, pattern), relpath, line,
                                    "疑似密钥/凭据字面量（%d 处），应只放 .env 或 Keychain" % len(matches),
                                    value=len(matches)))
    return findings, Metric("U-17", "密钥/凭据字面量", "HARD", "", "%d 处" % len(findings))


def rule_u18_todo(ctx):
    max_age = ctx.thresholds["todoMaxAgeDays"]
    cutoff = datetime.now(timezone.utc) - timedelta(days=max_age)
    findings = []
    todos = []
    for relpath in ctx.source_files + ctx.test_files:
        for number, line in enumerate(ctx.text(relpath).split("\n"), 1):
            if re.search(r"\b(TODO|FIXME|HACK)\b", line):
                todos.append((relpath, number, line.strip()[:80]))
    for relpath, number, text in todos[:200]:
        code, out, _err = run(["git", "blame", "-L", "%d,%d" % (number, number), "--porcelain", relpath])
        if code != 0 or not out:
            continue
        stamp = re.search(r"^committer-time (\d+)$", out, re.M)
        if not stamp:
            continue
        age = (cutoff - datetime.fromtimestamp(int(stamp.group(1)), timezone.utc)).days
        if age > 0:
            findings.append(Finding("U-18", "warning", "U-18|%s|%s" % (relpath, hashlib.sha1(text.encode()).hexdigest()[:10]),
                                    relpath, number, "TODO 已存在 %d 天：%s" % (age, text)))
    return findings, Metric("U-18", "TODO/FIXME 年龄", "WARN", "", "%d 处，超期 %d" % (len(todos), len(findings)))


DOC_REF = re.compile(r"\b(CMP-[A-Z0-9-]+)/([A-Za-z0-9_+.\-]+\.swift)#([A-Za-z0-9_.]+)")


def rule_u19_doc_refs(ctx):
    findings = []
    refs = 0
    for rel_dir in ctx.config["paths"]["docs"]:
        base = os.path.join(ROOT, rel_dir)
        for dirpath, _dirnames, filenames in os.walk(base):
            for name in sorted(filenames):
                if not name.endswith(".md"):
                    continue
                path = os.path.join(dirpath, name)
                relpath = rel(path)
                for match in DOC_REF.finditer(open(path, encoding="utf-8").read()):
                    refs += 1
                    component, filename, symbol = match.groups()
                    target = resolve_component_file(ctx, component, filename)
                    if target is None:
                        findings.append(Finding("U-19", "error", "U-19|%s|%s|%s" % (relpath, component, filename),
                                                relpath, 0, "引用了不存在的文件 %s/%s" % (component, filename)))
                        continue
                    if not symbol_defined(ctx.text(target), symbol):
                        findings.append(Finding("U-19", "error", "U-19|%s|%s|%s" % (relpath, target, symbol),
                                                relpath, 0, "%s 中找不到符号 %s" % (target, symbol)))
    return findings, Metric("U-19", "文档符号引用", "HARD", "", "%d 处引用" % refs)


def resolve_component_file(ctx, component, filename):
    spec = ctx.components.get(component)
    if not spec:
        return None
    for relpath in ctx.source_files:
        if any(fnmatch.fnmatch(relpath, pat) for pat in spec["files"]) and os.path.basename(relpath) == filename:
            return relpath
    return None


def symbol_defined(text, symbol):
    name = re.split(r"[.(]", symbol)[0]
    pattern = r"\b(?:struct|class|enum|actor|protocol|extension|func|var|let|case|typealias)\s+" + re.escape(name) + r"\b"
    return re.search(pattern, text) is not None


def rule_u20_spec_drift(ctx):
    """规格页只写「实测快照」；预算数字的权威在 project-rules.json。

    三条判定：缺预算行、预算数字被写回规格页（回退到双源）、实测快照过期。
    """
    findings = []
    for name, spec in sorted(ctx.components.items()):
        spec_id = spec.get("spec")
        if not spec_id or spec.get("specDrift") is False:
            continue
        relpath = "doc/design/components/%s/spec.md" % spec_id
        path = os.path.join(ROOT, relpath)
        if not os.path.exists(path):
            findings.append(Finding("U-20", "warning", "U-20|missing|" + name, relpath, 0,
                                    "规格页不存在，预算与实测都无从核对"))
            continue
        line = next((ln for ln in open(path, encoding="utf-8")
                     if "尺寸预算" in ln or "尺寸/预算" in ln), "")
        if not line:
            findings.append(Finding("U-20", "warning", "U-20|missing-line|" + name, relpath, 0,
                                    "规格页缺「尺寸预算」行（doc-layout-spec 要求组件规格带预算）"))
            continue
        if re.search(r"(?:≤|<=|硬上限|目标)\s*\**\s*\d+\s*\**\s*行|单文件\s*≤\s*\d+", line):
            findings.append(Finding("U-20", "warning", "U-20|duplicate|" + name, relpath, 0,
                                    "预算数字写回了规格页；唯一权威是 Scripts/project-rules.json"))
        match = re.search(r"实测\s*\**\s*([\d,]+)\s*\**\s*行", line)
        if not match:
            continue
        declared = int(match.group(1).replace(",", ""))
        measured = sum(ctx.lines(f) for f in ctx.component_files(name))
        tolerance = max(ctx.thresholds["specDriftAbsoluteLines"],
                        int(declared * ctx.thresholds["specDriftPercent"]))
        if abs(measured - declared) > tolerance:
            findings.append(Finding("U-20", "warning", "U-20|" + name, relpath, 0,
                                    "%s 规格写实测 %d 行，现值 %d 行（差 %+d）；改完代码顺手更新快照"
                                    % (name, declared, measured, measured - declared),
                                    value=measured))
    return findings, Metric("U-20", "规格页实测漂移", "WARN", "", "%d 处需要核对" % len(findings))


WEAK_PATTERNS = [
    r"#expect\s*\([^)\n]*!=\s*nil",
    r"#expect\s*\(\s*true\s*\)",
    r"XCTAssertNotNil\s*\(",
]


def rule_u21_weak_assertions(ctx):
    findings = []
    total = 0
    for relpath in ctx.test_files:
        clean = strip_code(ctx.text(relpath))
        hits = sum(len(re.findall(p, clean)) for p in WEAK_PATTERNS)
        if not hits:
            continue
        total += hits
        if ctx.touched(relpath):
            findings.append(Finding("U-21", "error", "U-21|" + relpath, relpath, 0,
                                    "弱断言 %d 处（存在性/恒真），应断言具体值或状态" % hits,
                                    value=hits))
    return findings, Metric("U-21", "弱断言", "RATCHET", "", "共 %d 处" % total)


def rule_u22_skip(ctx):
    findings = []
    for relpath in ctx.test_files:
        clean = strip_code(ctx.text(relpath))
        hits = re.findall(r"\.disabled\s*\(|withKnownIssue\s*\(|XCTSkip", clean)
        if hits and ctx.touched(relpath):
            findings.append(Finding("U-22", "error", "U-22|" + relpath, relpath, 0,
                                    "skip/已知问题 %d 处；必须有替身并登记" % len(hits),
                                    value=len(hits)))
    return findings, Metric("U-22", "skip 测试", "HARD", "", "0 处")


def rule_u23_test_coverage(ctx):
    text = ctx.text("Package.swift")
    libraries = set(re.findall(r"\.target\(\s*name:\s*\"([A-Za-z0-9_]+)\"", text))
    executables = set(re.findall(r"\.executableTarget\(\s*name:\s*\"([A-Za-z0-9_]+)\"", text))
    covered = set()
    for block in re.findall(r"\.testTarget\(\s*name:\s*\"[A-Za-z0-9_]+\"\s*,\s*dependencies:\s*\[(.*?)\]", text, re.S):
        covered.update(re.findall(r"\"([A-Za-z0-9_]+)\"", block))
    missing = sorted(libraries - covered)
    findings = [Finding("U-23", "info", "U-23|" + name, "Package.swift", 0,
                        "库 target %s 没有测试 target 依赖" % name) for name in missing]
    return findings, Metric("U-23", "测试入口覆盖", "INFO", "",
                            "未覆盖：%s" % ("、".join(missing) if missing else "无"))


def rule_u24_test_file_size(ctx):
    limit = ctx.thresholds["testFileMaxLines"]
    findings = []
    for relpath in ctx.test_files:
        lines = ctx.lines(relpath)
        if lines > limit:
            findings.append(Finding("U-24", "warning", "U-24|" + relpath, relpath, 0,
                                    "测试文件 %d 行，超过 %d；按套件拆分" % (lines, limit),
                                    value=lines))
    return findings, Metric("U-24", "单测试文件行数", "WARN", "", "阈值 %d" % limit)


def rule_u25_build(ctx, enabled):
    if not enabled:
        return [], Metric("U-25", "编译", "HARD", "SKIP", "未加 --build")
    cmd = ctx.config["contracts"]["build"]
    code, out, err = run(cmd, timeout=600)
    if code is None:
        return [], Metric("U-25", "编译", "HARD", "ERROR", "无法执行 %s：%s" % (" ".join(cmd), err))
    if code != 0:
        tail = "\n".join((out + err).strip().splitlines()[-5:])
        return ([Finding("U-25", "error", "U-25|build", "", 0, "编译失败：\n" + tail)],
                Metric("U-25", "编译", "HARD", "", "swiftw build"))
    return [], Metric("U-25", "编译", "HARD", "", "swiftw build 通过")


def rule_u26_commits(ctx):
    lookback = ctx.config["commitSignal"]["lookback"]
    marker = ctx.config["commitSignal"]["requireMarker"]
    code, out, _err = run(["git", "log", "-%d" % lookback, "--format=%s" % "%s"])
    if code != 0:
        return [], Metric("U-26", "提交信号", "INFO", "SKIP", "无 git 历史")
    subjects = [s for s in out.splitlines() if s.strip()]
    missing = [s for s in subjects if marker not in s]
    findings = [Finding("U-26", "info", "U-26|" + s[:40], "", 0, "commit 未绑 %s：%s" % (marker, s[:60]))
                for s in missing]
    return findings, Metric("U-26", "提交信号", "INFO", "",
                            "最近 %d 条中 %d 条无 %s 标记" % (len(subjects), len(missing), marker))



def parse_package(ctx):
    """解析 Package.swift：target 列表、依赖、外部包。只做括号配对，不执行 Swift。"""
    text = ctx.text("Package.swift")
    targets = []
    cursor = 0
    while True:
        match = re.search(r"\.(target|executableTarget|testTarget)\(", text[cursor:])
        if not match:
            break
        start = cursor + match.end() - 1
        depth = 0
        end = None
        for index in range(start, len(text)):
            if text[index] == "(":
                depth += 1
            elif text[index] == ")":
                depth -= 1
                if depth == 0:
                    end = index
                    break
        if end is None:
            break
        call = text[start:end + 1]
        name_match = re.search(r'name:\s*"([^"]+)"', call)
        deps = []
        array = re.search(r"dependencies:\s*\[(.*?)\]", call, re.S)
        if array:
            inner = re.sub(r"\.product\([^)]*\)", "", array.group(1))
            deps = re.findall(r'"([A-Za-z0-9_]+)"', inner)
            deps += [name for name, _pkg in re.findall(r'\.product\(name:\s*"([^"]+)"\s*,\s*package:\s*"([^"]+)"', call)]
        targets.append({"kind": match.group(1), "name": name_match.group(1) if name_match else "?",
                        "deps": sorted(set(deps))})
        cursor = end
    packages = re.findall(r'\.package\(url:\s*"([^"]+)"\s*,\s*(exact|from):\s*"([^"]+)"', text)
    return targets, packages


def test_type_exists(ctx, name):
    """--filter 也接受 Swift Testing 的套件类型名（例如 WBXMLTests 住在 EASClientTests 里）。"""
    pattern = re.compile(r"\b(?:struct|final\s+class|class|actor|enum)\s+" + re.escape(name) + r"\b")
    for relpath in ctx.test_files:
        if pattern.search(ctx.text(relpath)):
            return True
    return False


def rule_u29_fanout(ctx):
    """扇出预算：architecture §2.5 的「预算」列，落到 target 的声明依赖数。"""
    targets, _packages = parse_package(ctx)
    budgets = ctx.config.get("targets", {})
    findings = []
    detail = []
    for entry in targets:
        if entry["kind"] == "testTarget":
            continue
        spec = budgets.get(entry["name"], {})
        if spec.get("exempt"):
            detail.append("%s 豁免" % entry["name"])
            continue
        limit = spec.get("fanout")
        count = len(entry["deps"])
        if limit is None:
            detail.append("%s %d/-" % (entry["name"], count))
            continue
        detail.append("%s %d/%d" % (entry["name"], count, limit))
        if count > limit:
            findings.append(Finding("U-29", "error", "U-29|" + entry["name"], "Package.swift", 0,
                                    "target %s 直接依赖 %d 个，超扇出预算 %d（architecture §2.5）"
                                    % (entry["name"], count, limit), value=count))
    return findings, Metric("U-29", "目标扇出", "HARD", "", "；".join(detail[:5]) + ("…" if len(detail) > 5 else ""))


def rule_u30_package(ctx):
    """依赖与目标白名单：新增 target 或外部依赖必须先登记（P2 的人工确认留痕）。"""
    targets, packages = parse_package(ctx)
    configured = ctx.config.get("targets", {})
    findings = []
    libraries = [t["name"] for t in targets if t["kind"] in ("target", "executableTarget")]
    for name in libraries:
        if name not in configured and ctx.touched("Package.swift"):
            findings.append(Finding("U-30", "error", "U-30|target|" + name, "Package.swift", 0,
                                    "新 target %s 未在 Scripts/project-rules.json 登记（新增 target 属 P2）" % name))
    for name in configured:
        if name not in libraries:
            findings.append(Finding("U-30", "warning", "U-30|stale|" + name, "Package.swift", 0,
                                    "配置登记了 target %s，但 Package.swift 里没有（配置过期）" % name))

    allowed = ctx.config.get("package", {}).get("externalPackages", {})
    for url, kind, version in packages:
        name = url.rsplit("/", 1)[-1].replace(".git", "")
        spec = allowed.get(name)
        if spec is None:
            findings.append(Finding("U-30", "error", "U-30|dep|" + name, "Package.swift", 0,
                                    "外部依赖 %s 未登记；新增依赖属 P2，需先登记再引入" % name))
            continue
        if spec.get("url") != url or spec.get("version") != version or (spec.get("pin") or "exact") != kind:
            findings.append(Finding("U-30", "error", "U-30|dep-version|" + name, "Package.swift", 0,
                                    "%s 声明为 %s %s，与登记的 %s %s 不一致"
                                    % (name, kind, version, spec.get("pin") or "exact", spec.get("version"))))
    return findings, Metric("U-30", "依赖与目标白名单", "HARD", "",
                            "%d 个库 target、%d 个外部依赖" % (len(libraries), len(packages)))


def _split_refs(token):
    for segment in token.split("/"):
        segment = segment.strip()
        if segment:
            yield segment


def rule_u31_spec_entries(ctx):
    """组件规格「入口」行：引用的文件与符号必须真实存在（文档漂移的硬检测）。"""
    findings = []
    refs = 0
    for name, spec in sorted(ctx.components.items()):
        spec_id = spec.get("spec")
        if not spec_id:
            continue
        path = os.path.join(ROOT, "doc", "design", "components", spec_id, "spec.md")
        if not os.path.exists(path):
            continue
        line = next((ln for ln in open(path, encoding="utf-8") if re.match(r"^- \**入口", ln)), None)
        if not line:
            continue
        current_file = None
        for token in re.findall(r"`([^`]+)`", line):
            for segment in _split_refs(token):
                if ".swift" in segment:
                    file_part, _, symbol = segment.partition("#")
                    current_file = file_part.strip()
                    if symbol:
                        refs += 1
                        target = resolve_component_file(ctx, name, os.path.basename(current_file)) or \
                                 next((f for f in ctx.source_files if os.path.basename(f) == os.path.basename(current_file)), None)
                        if target is None:
                            findings.append(Finding("U-31", "error", "U-31|%s|%s" % (spec_id, current_file),
                                                    "doc/design/components/%s/spec.md" % spec_id, 0,
                                                    "入口引用的文件不存在：%s" % current_file))
                        elif not symbol_defined(ctx.text(target), symbol):
                            findings.append(Finding("U-31", "error", "U-31|%s|%s#%s" % (spec_id, target, symbol),
                                                    "doc/design/components/%s/spec.md" % spec_id, 0,
                                                    "%s 里找不到入口符号 %s" % (target, symbol)))
                elif segment.startswith("#") and current_file:
                    refs += 1
                    symbol = segment[1:]
                    target = resolve_component_file(ctx, name, os.path.basename(current_file)) or \
                             next((f for f in ctx.source_files if os.path.basename(f) == os.path.basename(current_file)), None)
                    if target and not symbol_defined(ctx.text(target), symbol):
                        findings.append(Finding("U-31", "error", "U-31|%s|%s#%s" % (spec_id, target, symbol),
                                                "doc/design/components/%s/spec.md" % spec_id, 0,
                                                "%s 里找不到入口符号 %s" % (target, symbol)))
    return findings, Metric("U-31", "规格页入口", "HARD", "", "%d 个符号引用" % refs)


def rule_u32_spec_run(ctx):
    """组件规格「单独运行」：命令里引用的测试 target 与脚本必须存在。"""
    targets, _packages = parse_package(ctx)
    test_targets = {t["name"] for t in targets if t["kind"] == "testTarget"}
    findings = []
    checked = 0
    for name, spec in sorted(ctx.components.items()):
        spec_id = spec.get("spec")
        if not spec_id:
            continue
        path = os.path.join(ROOT, "doc", "design", "components", spec_id, "spec.md")
        if not os.path.exists(path):
            continue
        line = next((ln for ln in open(path, encoding="utf-8") if re.match(r"^- \**单独运行", ln)), None)
        if not line:
            continue
        for script in re.findall(r"Scripts/([A-Za-z0-9_.-]+)", line):
            checked += 1
            if not os.path.exists(os.path.join(ROOT, "Scripts", script)):
                findings.append(Finding("U-32", "error", "U-32|%s|script|%s" % (spec_id, script),
                                        "doc/design/components/%s/spec.md" % spec_id, 0,
                                        "单独运行引用的脚本不存在：Scripts/%s" % script))
        for test in re.findall(r"--filter\s+([A-Za-z0-9_]+)", line):
            checked += 1
            if test in test_targets or test_type_exists(ctx, test):
                continue
            findings.append(Finding("U-32", "error", "U-32|%s|test|%s" % (spec_id, test),
                                    "doc/design/components/%s/spec.md" % spec_id, 0,
                                    "单独运行引用的测试 target/类型不存在：%s（现有 target：%s）"
                                    % (test, "、".join(sorted(test_targets)))))
    return findings, Metric("U-32", "单独运行命令", "HARD", "", "%d 条命令校验" % checked)


def strip_comments_only(text):
    """只置空注释、保留字符串字面量：SQL 正住在 Swift 的多行字符串里。"""
    out = list(text)
    i, n = 0, len(text)
    state = "code"
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if state == "code":
            if ch == "/" and nxt == "/":
                state = "line"
            elif ch == "/" and nxt == "*":
                state = "block"
                out[i] = " "
                i += 1
            elif text.startswith('"""', i):
                i += 2  # 三引号字符串保留原文
            elif ch == '"':
                state = "str"
        elif state == "line":
            if ch == "\n":
                state = "code"
            else:
                out[i] = " "
        elif state == "block":
            if ch == "\n":
                pass
            else:
                out[i] = " "
            if ch == "*" and nxt == "/":
                out[i + 1] = " "
                state = "code"
                i += 1
        elif state == "str":
            if ch == "\\":
                i += 1
            elif ch == '"' or ch == "\n":
                state = "code"
        i += 1
    return "".join(out)


SQL_TOKENS = [
    r"execute\(sql:", r"\bcreate\(table:", r"\bDatabaseQueue\(", r"\bDatabasePool\(",
    r"\bSELECT\s+[A-Za-z_*]", r"\bINSERT\s+INTO\b", r"\bCREATE\s+TABLE\b",
]


def rule_u33_sql_ownership(ctx):
    """数据所有权：SQL 与数据库句柄只允许出现在存储组件（默认 Sources/MailStore/）。"""
    allow = ctx.config.get("dataOwnership", {}).get("sqlAllow", [])
    findings = []
    sites = 0
    for relpath in ctx.source_files:
        if under(relpath, allow):
            continue
        source = strip_comments_only(ctx.text(relpath))
        hits = sum(len(re.findall(token, source)) for token in SQL_TOKENS)
        if hits:
            sites += hits
            findings.append(Finding("U-33", "error", "U-33|" + relpath, relpath, 0,
                                    "存储组件之外出现 SQL/数据库句柄 %d 处（只允许 %s）"
                                    % (hits, "、".join(allow)), value=hits))
    return findings, Metric("U-33", "数据所有权（SQL 落点）", "HARD", "",
                            "%d 处越界" % sites if sites else "0 处越界")


def rule_u34_spec_fields(ctx):
    """组件规格字段完整性：doc-layout-spec 的违规信号（数据所有权 / 预算 / 单独运行）。"""
    required = ctx.config.get("specContract", {}).get("required", [])
    findings = []
    for name, spec in sorted(ctx.components.items()):
        spec_id = spec.get("spec")
        if not spec_id:
            continue
        path = os.path.join(ROOT, "doc", "design", "components", spec_id, "spec.md")
        if not os.path.exists(path):
            continue
        text = open(path, encoding="utf-8").read()
        missing = [item["label"] for item in required
                   if not any(key in text for key in item["any"])]
        if missing:
            findings.append(Finding("U-34", "error", "U-34|%s|%s" % (spec_id, "|".join(missing)),
                                    "doc/design/components/%s/spec.md" % spec_id, 0,
                                    "组件规格缺字段：%s（doc-layout-spec 的违规信号）" % "、".join(missing),
                                    value=len(missing)))
    return findings, Metric("U-34", "规格字段完整性", "HARD", "",
                            "%d 份规格缺字段" % len(findings))



def _frontmatter(text):
    match = re.match(r"^---\n(.*?)\n---", text, re.S)
    if not match:
        return None
    body = match.group(1)
    fields = {}
    for line in body.split("\n"):
        item = re.match(r"^([A-Za-z_]+):\s*(\S*)\s*$", line)
        if item:
            fields[item.group(1)] = item.group(2)
    return fields


def rule_u35_doc_contract(ctx):
    """文档契约：frontmatter 齐全且与路径一致（doc-layout-spec 的强制项）。"""
    findings = []
    checked = 0
    for rel_dir in ctx.config["paths"]["docs"]:
        base = os.path.join(ROOT, rel_dir)
        for dirpath, _dirnames, filenames in os.walk(base):
            for name in sorted(filenames):
                if not name.endswith(".md"):
                    continue
                path = os.path.join(dirpath, name)
                relpath = rel(path)
                checked += 1
                fields = _frontmatter(open(path, encoding="utf-8").read())
                if fields is None:
                    findings.append(Finding("U-35", "error", "U-35|frontmatter|" + relpath, relpath, 0,
                                            "缺 frontmatter（doc-layout-spec 要求 layer/module/status/updated）"))
                    continue
                for key in ("layer", "status", "updated"):
                    if not fields.get(key):
                        findings.append(Finding("U-35", "error", "U-35|%s|%s" % (key, relpath), relpath, 0,
                                                "frontmatter 缺 %s" % key))
                if fields.get("layer") and fields["layer"] != "design":
                    findings.append(Finding("U-35", "error", "U-35|layer|" + relpath, relpath, 0,
                                            "layer 是 %s，放在 doc/design/ 下应为 design" % fields["layer"]))
                if "/components/" in relpath:
                    want = os.path.basename(os.path.dirname(path))
                    if fields.get("component") != want:
                        findings.append(Finding("U-35", "error", "U-35|component|" + relpath, relpath, 0,
                                                "component 字段是 %s，目录是 %s" % (fields.get("component"), want)))
                if "/scenarios/" in relpath and name == "scenario.md":
                    parts = relpath.split("/")
                    want_flow = parts[-4] + "/" + parts[-3]
                    if not fields.get("flow"):
                        findings.append(Finding("U-35", "error", "U-35|flow|" + relpath, relpath, 0,
                                                "场景卡缺 flow 字段"))
                    elif fields["flow"] != want_flow:
                        findings.append(Finding("U-35", "error", "U-35|flow|" + relpath, relpath, 0,
                                                "flow 是 %s，路径是 %s" % (fields["flow"], want_flow)))
                    if not fields.get("scenario"):
                        findings.append(Finding("U-35", "error", "U-35|scenario|" + relpath, relpath, 0,
                                                "场景卡缺 scenario 字段"))
    return findings, Metric("U-35", "文档契约", "HARD", "", "%d 份文档校验" % checked)


# ---------------------------------------------------------------- 主流程


def changed_files():
    code, out, _err = run(["git", "diff", "--name-only", "HEAD"])
    if code != 0:
        return None
    files = set(ln.strip() for ln in out.splitlines() if ln.strip())
    code, out, _err = run(["git", "ls-files", "--others", "--exclude-standard"])
    if code == 0:
        files.update(ln.strip() for ln in out.splitlines() if ln.strip())
    return set(f for f in files if f.endswith(".swift"))


def evaluate(ctx, want_build):
    findings = []
    metrics = []
    for rule_fn in [
        rule_u02_budgets, rule_u03_scenes_target, rule_u07_duplicates, rule_u09_escapes,
        rule_u10_architecture, rule_u11_tables, rule_u12_nullable, rule_u13_dispatch,
        rule_u14_env, rule_u15_stdout, rule_u17_secrets, rule_u18_todo, rule_u19_doc_refs,
        rule_u20_spec_drift, rule_u21_weak_assertions, rule_u22_skip, rule_u23_test_coverage,
        rule_u24_test_file_size, rule_u29_fanout, rule_u30_package, rule_u31_spec_entries,
        rule_u32_spec_run, rule_u33_sql_ownership, rule_u34_spec_fields, rule_u35_doc_contract,
    ]:
        result = rule_fn(ctx)
        rule_findings, metric = result
        findings.extend(rule_findings)
        if metric:
            metrics.append(metric)
    build_findings, build_metric = rule_u25_build(ctx, want_build)
    findings.extend(build_findings)
    metrics.append(build_metric)
    commit_findings, commit_metric = rule_u26_commits(ctx)
    findings.extend(commit_findings)
    metrics.append(commit_metric)
    for rule_id, name, where in DELEGATED:
        metrics.append(Metric(rule_id, name, "-", "SKIP", "由 " + where + " 执行"))
    metrics.append(Metric("U-16", "框架边界", "-", "SKIP", "已由 U-10 架构门 1（import 白名单）覆盖"))
    return findings, metrics


def apply_baseline(findings, baseline):
    """值语义：当前值不超过基线值即放行；超过（或新键）才算新增。"""
    kept = []
    for finding in findings:
        if finding.level == "info":
            kept.append(finding)
            continue
        allowed = baseline.get(finding.rule, {})
        floor = allowed.get(finding.key, 0) if isinstance(allowed, dict) else 0
        if floor and finding.value <= floor:
            continue
        kept.append(finding)
    return kept


def main():
    argv = sys.argv[1:]
    mode = "report"
    want_build = False
    as_json = False
    write_baseline = False
    only_changed = False
    for arg in argv:
        if arg == "--gate":
            mode = "gate"
        elif arg in ("--report",):
            mode = "report"
        elif arg == "--changed":
            only_changed = True
        elif arg == "--build":
            want_build = True
        elif arg == "--json":
            as_json = True
        elif arg == "--write-baseline":
            write_baseline = True
        elif arg in ("-h", "--help"):
            print(__doc__)
            return 0
        else:
            print("ERROR 未知参数：%s" % arg)
            return 2

    config = read_json(CONFIG_PATH)
    if not config:
        print("ERROR 无法读取 %s" % CONFIG_PATH)
        return 2

    ctx = Context(config, changed_files() if only_changed else None)
    if only_changed and ctx.changed is None:
        print("ERROR --changed 需要 git 历史（git diff 不可用）")
        return 2

    if write_baseline:
        findings, _metrics = evaluate(ctx, want_build=False)
        store = {}
        for finding in findings:
            if finding.level == "info":
                continue
            store.setdefault(finding.rule, {})
            store[finding.rule][finding.key] = max(store[finding.rule].get(finding.key, 0), finding.value)
        payload = {"schemaVersion": 1, "updated": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                   "note": "存量基线：只降不升；新增问题不得进入。写入命令 python3 Scripts/check-project.py --write-baseline",
                   "rules": store}
        with open(BASELINE_PATH, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2, sort_keys=True)
            handle.write("\n")
        keys = sum(len(v) for v in store.values())
        print("PASS 基线已写入 %s：%d 个键（%d 类规则）" % (rel(BASELINE_PATH), keys, len(store)))
        return 0

    baseline_payload = read_json(BASELINE_PATH) or {"rules": {}}
    baseline = {rule: dict(values) for rule, values in baseline_payload.get("rules", {}).items()}
    findings, metrics = evaluate(ctx, want_build)
    kept = apply_baseline(findings, baseline)
    suppressed = len(findings) - len(kept)

    errors = [f for f in kept if f.level == "error"]
    warnings = [f for f in kept if f.level == "warning"]
    infos = [f for f in kept if f.level == "info"]

    resolve_status(metrics, errors, warnings, infos)

    if as_json:
        payload = {
            "schemaVersion": 1,
            "reportSchema": "project-check@1",
            "command": "gate" if mode == "gate" else ("precheck" if only_changed else "report"),
            "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "summary": {"pass": len([m for m in metrics if m.status == "PASS"]),
                        "fail": len([m for m in metrics if m.status == "FAIL"]),
                        "warn": len([m for m in metrics if m.status == "WARN"]),
                        "info": len([m for m in metrics if m.status == "INFO"]),
                        "error": len([m for m in metrics if m.status == "ERROR"]),
                        "skip": len([m for m in metrics if m.status == "SKIP"]),
                        "violations": len(kept), "suppressed": suppressed},
            "metrics": [m.as_dict() for m in metrics],
            "violations": [f.as_dict() for f in kept],
        }
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return exit_code(errors, warnings, metrics, mode)

    print("项目级规则检查（%s%s）" % ("gate" if mode == "gate" else "report",
                               "，只看本次改动" if only_changed else ""))
    print("")
    for metric in metrics:
        detail = ("  " + metric.detail) if metric.detail else ""
        print("%-5s %s %s%s" % (metric.status, metric.rule, metric.name, detail))
    if kept:
        print("\n基线之外的问题：")
        shown = 0
        for finding in kept:
            if finding.level == "info" and shown >= 3:
                continue
            where = "%s:%d" % (finding.file, finding.line) if finding.file and finding.line else (finding.file or "")
            print("        [%s] %s%s" % (finding.level, finding.rule, (" " + where) if where else ""))
            print("              %s" % finding.message)
            shown += 1
        hidden = len([f for f in kept if f.level == "info"]) - min(3, len([f for f in kept if f.level == "info"]))
        if hidden > 0:
            print("        … 另有 %d 条 info（用 --json 看全量）" % hidden)
    print("\n汇总：新增 error %d / warning %d / info %d；基线吸收 %d"
          % (len(errors), len(warnings), len(infos), suppressed))
    code = exit_code(errors, warnings, metrics, mode)
    if code == 1:
        print("FAIL  有新增问题：修代码；不要改阈值或基线（校准纪律见提案 §5）")
    return code


def resolve_status(metrics, errors, warnings, infos):
    for metric in metrics:
        if metric.status in ("ERROR", "SKIP"):
            continue
        if any(f.rule == metric.rule for f in errors):
            metric.status = "FAIL"
        elif any(f.rule == metric.rule for f in warnings):
            metric.status = "WARN"
        elif any(f.rule == metric.rule for f in infos):
            metric.status = "INFO"
        else:
            metric.status = "PASS"


def exit_code(errors, warnings, metrics, mode):
    if any(m.status == "ERROR" for m in metrics):
        return 2
    if errors:
        return 1
    if mode == "gate" and warnings:
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # 工具/输入不可信一律退出 2，不许当 PASS
        print("ERROR 检查器异常：%s: %s" % (type(exc).__name__, exc))
        sys.exit(2)
