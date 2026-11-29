#!/usr/bin/env python3
"""Read-only measurement of the uumail Swift tree, to calibrate review thresholds.

Approximations are deliberate: this is a calibration probe, not the gate itself.
It strips comments and string literals, then counts braces to size functions.
"""
import json
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"],
                      cwd=os.path.dirname(os.path.abspath(__file__)),
                      capture_output=True, text=True).stdout.strip()
SRC = os.path.join(ROOT, "Sources")
TEST = os.path.join(ROOT, "Tests")


def swift_files(base):
    out = []
    for dirpath, _dirnames, filenames in os.walk(base):
        for name in sorted(filenames):
            if name.endswith(".swift"):
                out.append(os.path.join(dirpath, name))
    return out


def rel(path):
    return os.path.relpath(path, ROOT)


def strip_code(text):
    """Blank out comments and string literals, keep newlines and offsets."""
    out = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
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


DECL = re.compile(r"^([ \t]*)(?:@\w+[^\n]*\n[ \t]*)*((?:(?:public|internal|private|fileprivate|open|static|final|override|mutating|nonisolated|@\w+)\s+)*)"
                  r"(func|init|subscript)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
BRANCH = re.compile(r"\b(if|guard|for|while|repeat|catch)\b|&&|\|\||\?\?|\bcase\b")


def function_stats(path, text):
    clean = strip_code(text)
    lines = clean.split("\n")
    line_starts = []
    pos = 0
    for line in lines:
        line_starts.append(pos)
        pos += len(line) + 1

    def lineno(offset):
        lo, hi = 0, len(line_starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if line_starts[mid] <= offset:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    results = []
    for m in DECL.finditer(clean):
        brace = clean.find("{", m.end())
        if brace == -1:
            continue
        # declaration body must start before any `;` / newline-only statement weirdness
        head = clean[m.end():brace]
        if "\n\n" in head:
            continue
        depth = 0
        end = None
        for idx in range(brace, len(clean)):
            if clean[idx] == "{":
                depth += 1
            elif clean[idx] == "}":
                depth -= 1
                if depth == 0:
                    end = idx
                    break
        if end is None:
            continue
        body = clean[brace:end]
        start_line = lineno(m.start())
        end_line = lineno(end)
        length = end_line - start_line + 1
        # nesting depth of control-flow blocks inside the function body
        depth_c = 0
        max_depth = 0
        for token in re.finditer(r"[{}]", body):
            if token.group() == "{":
                depth_c += 1
                max_depth = max(max_depth, depth_c)
            else:
                depth_c -= 1
        complexity = 1 + len(BRANCH.findall(body))
        results.append({
            "file": rel(path),
            "name": m.group(4),
            "line": start_line,
            "lines": length,
            "complexity": complexity,
            "nesting": max_depth,
        })
    return results


def distribution(values, cuts):
    total = len(values)
    out = []
    for cut in cuts:
        over = [v for v in values if v > cut]
        out.append({"over": cut, "count": len(over)})
    return {"total": total, "buckets": out}


def main():
    files = swift_files(SRC)
    tests = swift_files(TEST)
    file_lines = {}
    all_funcs = []
    for path in files + tests:
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
        file_lines[rel(path)] = text.count("\n") + (0 if text.endswith("\n") else 1)
        all_funcs.extend(function_stats(path, text))

    src_files = {k: v for k, v in file_lines.items() if k.startswith("Sources/")}
    test_files = {k: v for k, v in file_lines.items() if k.startswith("Tests/")}

    # per-target rollup
    per_target = defaultdict(lambda: {"files": 0, "lines": 0})
    for name, lines in src_files.items():
        target = name.split("/")[1]
        per_target[target]["files"] += 1
        per_target[target]["lines"] += lines

    print("== files ==")
    print(json.dumps({
        "sources": {"files": len(src_files), "lines": sum(src_files.values())},
        "tests": {"files": len(test_files), "lines": sum(test_files.values())},
        "per_target": per_target,
    }, ensure_ascii=False, indent=1, sort_keys=True))

    print("== top 20 source files by lines ==")
    for name, lines in sorted(src_files.items(), key=lambda kv: -kv[1])[:20]:
        print(f"{lines:5d}  {name}")
    print("== distribution ==")
    print(json.dumps(distribution(list(src_files.values()), [100, 200, 300, 400, 500, 600]),
                     ensure_ascii=False))

    src_funcs = [f for f in all_funcs if f["file"].startswith("Sources/")]
    print("== functions ==")
    print(json.dumps(distribution([f["lines"] for f in src_funcs], [40, 60, 80, 100, 120, 150, 200]),
                     ensure_ascii=False))
    print(json.dumps(distribution([f["complexity"] for f in src_funcs], [10, 15, 20, 25, 30]),
                     ensure_ascii=False))
    print(json.dumps(distribution([f["nesting"] for f in src_funcs], [3, 4, 5, 6]), ensure_ascii=False))
    print("-- longest 15 functions --")
    for f in sorted(src_funcs, key=lambda f: -f["lines"])[:15]:
        print(f'{f["lines"]:4d} lines  cx={f["complexity"]:3d} nest={f["nesting"]}  {f["file"]}:{f["line"]} {f["name"]}')

    # target-level fan-out from Package.swift dependencies
    print("== package fan-out ==")
    pkg = open(os.path.join(ROOT, "Package.swift"), encoding="utf-8").read()

    # crude scans
    scans = {}
    for pattern, label in [
        (r"\bprint\(", "print("),
        (r"\bNSLog\(", "NSLog("),
        (r"\bos_log\(", "os_log("),
        (r"ProcessInfo\.processInfo\.environment", "env reads"),
        (r"\btry!\b", "try!"),
        (r"\bas!\b", "as!"),
        (r"\.wait\(\)", ".wait()"),
        (r"\bDispatchSemaphore\b", "semaphore"),
    ]:
        hits = []
        for path in files:
            text = open(path, encoding="utf-8").read()
            clean = strip_code(text)
            for m in re.finditer(pattern, clean):
                hits.append(rel(path))
        scans[label] = Counter(hits).most_common(8)
    print("== scans (source files, comments/strings stripped) ==")
    print(json.dumps(scans, ensure_ascii=False, indent=1))

    # forced unwrap: identifier or ) or ] followed by ! not part of != or !!
    forced = Counter()
    for path in files:
        clean = strip_code(open(path, encoding="utf-8").read())
        for m in re.finditer(r"[A-Za-z0-9_\)\]]!(?!=)", clean):
            forced[rel(path)] += 1
    print("== forced unwraps (approx) ==")
    print(json.dumps({"total": sum(forced.values()), "top": forced.most_common(10)}, ensure_ascii=False))

    # tests
    test_count = 0
    weak = Counter()
    skip = Counter()
    for path in tests:
        clean = strip_code(open(path, encoding="utf-8").read())
        test_count += len(re.findall(r"\bfunc test", clean))
        for name in ["XCTAssertNotNil", "XCTAssertTrue(", "XCTAssert("]:
            c = clean.count(name)
            if c:
                weak[name] += c
        if re.search(r"XCTSkip|\.skip", clean):
            skip[rel(path)] += 1
    print("== tests ==")
    print(json.dumps({"test functions": test_count, "weakish": weak, "files with skip": skip},
                     ensure_ascii=False))

    # migrations table shape
    mig = open(os.path.join(ROOT, "Sources/MailStore/Migrations.swift"), encoding="utf-8").read()
    print("== migration file ==")
    print(json.dumps({"lines": mig.count("\n"), "tables": re.findall(r"create\(table:\s*\"([a-z_]+)\"", mig),
                      "createTableSQL": len(re.findall(r"create\(table:", mig))}, ensure_ascii=False))

    # duplicate 8-line windows across source files, normalized
    windows = defaultdict(list)
    for path in files:
        clean = strip_code(open(path, encoding="utf-8").read())
        lines = [re.sub(r"\s+", "", ln) for ln in clean.split("\n")]
        lines = [ln for ln in lines if ln]
        name = rel(path)
        for i in range(len(lines) - 7):
            key = "\n".join(lines[i:i + 8])
            windows[key].append(name)
    dup = {k: v for k, v in windows.items() if len(set(v)) > 1}
    print("== duplicate 8-line blocks across files ==")
    print(json.dumps({"distinct_blocks": len(dup),
                      "sample": [sorted(set(v)) for v in list(dup.values())[:10]]}, ensure_ascii=False))

    # TODO ages
    print("== TODO/FIXME ==")
    todos = []
    for path in files + tests:
        for num, line in enumerate(open(path, encoding="utf-8"), 1):
            if re.search(r"TODO|FIXME|HACK", line):
                todos.append(f"{rel(path)}:{num}")
    print(json.dumps({"count": len(todos), "items": todos[:20]}, ensure_ascii=False))

    # git churn
    print("== git churn (last 100 commits) ==")
    log = subprocess.run(["git", "-C", ROOT, "log", "--since=60.days", "--name-only", "--pretty=format:__C__%s"],
                         capture_output=True, text=True).stdout
    commits = [block for block in log.split("__C__") if block.strip()]
    file_churn = Counter()
    for block in commits:
        lines = [ln.strip() for ln in block.split("\n") if ln.strip()]
        for name in lines[1:]:
            file_churn[name] += 1
    print(json.dumps({"commits": len(commits), "top": file_churn.most_common(15)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
