#!/usr/bin/env python3
"""Second calibration probe: contracts, tests, schema, concurrency hazards, duplicates."""
import os
import re
import json
from collections import Counter, defaultdict

ROOT = os.popen("git -C " + os.path.dirname(os.path.abspath(__file__)) + " rev-parse --show-toplevel").read().strip()
SRC = os.path.join(ROOT, "Sources")
TEST = os.path.join(ROOT, "Tests")


def rel(p):
    return os.path.relpath(p, ROOT)


def files(base):
    out = []
    for dirpath, _d, names in os.walk(base):
        for n in sorted(names):
            if n.endswith(".swift"):
                out.append(os.path.join(dirpath, n))
    return out


def blank_comments(text):
    return re.sub(r"//[^\n]*|/\*.*?\*/", "", text, flags=re.S)


src = files(SRC)
tst = files(TEST)

# 1. public surface per file
pub = Counter()
imports = Counter()
for p in src:
    text = blank_comments(open(p, encoding="utf-8").read())
    pub[rel(p)] = len(re.findall(r"\b(?:public|open)\s+(?:struct|class|enum|protocol|actor|func|var|let|init|subscript|typealias|static)\b", text))
    imports[rel(p)] = len(re.findall(r"^\s*import\s+\w+", text, flags=re.M))
print("== public declarations top 8 ==")
print(json.dumps(pub.most_common(8), ensure_ascii=False))
print("== imports per file top 6 ==")
print(json.dumps(imports.most_common(6), ensure_ascii=False))

# 2. concurrency / unsafe hazards
hazards = ["@unchecked Sendable", "nonisolated(unsafe)", "Task.detached", "withUnsafe", "unsafeBitCast",
           "MainActor.assumeIsolated", "DispatchQueue.main.sync", "fatalError(", "preconditionFailure(",
           "assertionFailure(", "@preconcurrency", "static var ", "static let shared"]
counts = {}
for h in hazards:
    hits = []
    for p in src:
        text = blank_comments(open(p, encoding="utf-8").read())
        for m in re.finditer(re.escape(h) if h != "static var " else r"\bstatic\s+var\b", text):
            hits.append(rel(p))
    counts[h] = {"total": len(hits), "top": Counter(hits).most_common(5)}
print("== hazards ==")
print(json.dumps(counts, ensure_ascii=False, indent=1))

# 3. fallback operators in sources (?? and || default)
fb = Counter()
for p in src:
    text = blank_comments(open(p, encoding="utf-8").read())
    n = len(re.findall(r"\?\?", text))
    if n:
        fb[rel(p)] = n
print("== ?? fallback ==")
print(json.dumps({"total": sum(fb.values()), "top": fb.most_common(10)}, ensure_ascii=False))

# 4. test suite sizes + assertion density
rows = []
for p in tst:
    text = blank_comments(open(p, encoding="utf-8").read())
    tests = len(re.findall(r"@Test", text))
    expects = len(re.findall(r"#expect\(", text))
    reqs = len(re.findall(r"#require\(", text))
    rows.append({"file": rel(p), "lines": text.count("\n"), "tests": tests,
                 "expects": expects, "require": reqs,
                 "expects_per_test": round(expects / tests, 1) if tests else 0})
rows.sort(key=lambda r: -r["lines"])
print("== test files (top 10 by lines) ==")
print(json.dumps(rows[:10], ensure_ascii=False, indent=1))
print("== tests with 0-1 expectations ==")
print(json.dumps([r["file"] for r in rows if r["tests"] and r["expects"] / max(r["tests"], 1) <= 1],
                 ensure_ascii=False))

# 5. schema tables: width and nullable ratio from raw SQL
sql = open(os.path.join(ROOT, "Sources/MailStore/Migrations.swift"), encoding="utf-8").read() \
    + open(os.path.join(ROOT, "Sources/MailStore/OutboxStore.swift"), encoding="utf-8").read()
tables = {}
for m in re.finditer(r"CREATE TABLE(?: IF NOT EXISTS)?\s+(\w+)\s*\((.*?)\n\s*\);", sql, flags=re.S):
    name, body = m.group(1), m.group(2)
    cols = []
    for line in body.split("\n"):
        line = line.strip().rstrip(",")
        if not line or re.match(r"(PRIMARY|UNIQUE|FOREIGN|CHECK|CONSTRAINT)\b", line):
            continue
        cols.append(line)
    nullable = [c for c in cols if "NOT NULL" not in c and "PRIMARY KEY" not in c]
    tables[name] = {"columns": len(cols), "nullable": len(nullable),
                    "nullable_ratio": round(len(nullable) / len(cols), 3) if cols else 0}
print("== tables ==")
print(json.dumps(tables, ensure_ascii=False, indent=1))

# 6. duplicate 8-line windows with locations
windows = defaultdict(list)
for p in src:
    text = blank_comments(open(p, encoding="utf-8").read())
    lines = text.split("\n")
    norm = [(i + 1, re.sub(r"\s+", "", ln)) for i, ln in enumerate(lines) if ln.strip()]
    for i in range(len(norm) - 7):
        key = "\n".join(n for _ln, n in norm[i:i + 8])
        windows[key].append((rel(p), norm[i][0]))
dups = []
for key, where in windows.items():
    distinct = {w[0] for w in where}
    if len(distinct) > 1:
        dups.append({"files": sorted(distinct), "at": where[:3], "sample": key.split("\n")[0][:60]})
print("== duplicate blocks (cross-file) ==")
print(json.dumps({"count": len(dups), "items": dups[:12]}, ensure_ascii=False, indent=1))

# 7. long lines / file-level stats per target
long_lines = Counter()
for p in src + tst:
    for i, line in enumerate(open(p, encoding="utf-8"), 1):
        if len(line.rstrip("\n")) > 140:
            long_lines[rel(p)] += 1
print("== lines > 140 chars ==")
print(json.dumps({"files": len(long_lines), "total": sum(long_lines.values()),
                  "top": long_lines.most_common(5)}, ensure_ascii=False))
