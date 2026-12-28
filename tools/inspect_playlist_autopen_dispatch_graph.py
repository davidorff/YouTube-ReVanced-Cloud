#!/usr/bin/env python3
"""Trace playlist engagement-panel dispatch and active-panel controller paths."""
from __future__ import annotations
import re
import sys
from pathlib import Path

if len(sys.argv) != 3:
    raise SystemExit("Usage: inspect_playlist_autopen_dispatch_graph.py <decoded-root> <report>")
root = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted(root.glob("smali*/**/*.smali"))
if not files:
    raise SystemExit("PLAYLIST_DISPATCH_GRAPH=FAIL_NO_SMALI")

owners_wanted = {"Lajrz;", "Lqwy;", "Lajur;", "Lqma;", "Lqmq;", "Lajtg;", "Lanzb;", "Liyn;", "Lajur;"}
targets = (
    "Lqwy;->d()V",
    "Lqwy;->l()V",
    "Liyn;-><init>",
    "Lajrz;->B(",
    "Lajrz;->A(",
    "Lajrz;->K(",
    "Lajrz;->f(Lbcxo;Lajrj;Z)Lajrl;",
    "Lajrz;->e(Lbcxo;Lajrj;)Lajrl;",
    "Lanzb;->bU(",
    "Lajrz;->U(",
    "Lakbk;->a(Lbcxo;)V",
)
classes = {}
callsites = {t: [] for t in targets}
call_records = {}
method_total = 0

for path in files:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        continue
    cls_line = next((x for x in lines if x.startswith(".class ")), "")
    m = re.search(r"(L[^ ]+;)$", cls_line)
    owner = m.group(1) if m else "UNKNOWN"
    methods = []
    i = 0
    while i < len(lines):
        if not lines[i].startswith(".method "):
            i += 1
            continue
        start = i
        end = next((j for j in range(start + 1, len(lines)) if lines[j] == ".end method"), start)
        decl = lines[start]
        body = lines[start:end + 1]
        method_total += 1
        record = (path.relative_to(root).as_posix(), owner, decl, body)
        if owner in owners_wanted:
            methods.append(record)
        matched_targets = []
        for n, line in enumerate(body, start + 1):
            for target in targets:
                if target in line:
                    callsites[target].append((path.relative_to(root).as_posix(), owner, decl, n, line.strip()))
                    matched_targets.append(target)
        if matched_targets:
            key = (path.relative_to(root).as_posix(), owner, decl)
            call_records[key] = body
        i = end + 1
    if owner in owners_wanted:
        classes[owner] = (path.relative_to(root).as_posix(), methods, lines)

report = []
def add(x=""): report.append(str(x))
add("PLAYLIST_DISPATCH_GRAPH=START")
add(f"SMALI_FILE_COUNT={len(files)}")
add(f"METHOD_TOTAL={method_total}")
for owner in sorted(owners_wanted):
    rec = classes.get(owner)
    add(f"\nOWNER={owner} FOUND={rec is not None}")
    if not rec:
        continue
    rel, methods, class_lines = rec
    add(f"FILE={rel}")
    add(f"CLASS_METHOD_COUNT={len(methods)}")
    if owner == "Lajrz;":
        # Include all methods in this controller class.
        selected = methods
    elif owner in {"Lqwy;", "Lanzb;"}:
        selected = methods
    else:
        selected = [m for m in methods if any(t in "\n".join(m[3]) for t in targets)]
    add(f"EMITTED_METHOD_COUNT={len(selected)}")
    for n, (mrel, mowner, decl, body) in enumerate(selected, 1):
        add(f"\n=== {owner}_METHOD_{n} ===")
        add(f"FILE={mrel}")
        add(f"METHOD={decl}")
        add("\n".join(body))
        add(f"=== END_{owner}_METHOD_{n} ===")

for target, entries in callsites.items():
    add(f"\n=== CALLSITES {target} COUNT={len(entries)} ===")
    for rel, owner, decl, n, line in entries:
        add(f"{rel}:{n} OWNER={owner} METHOD={decl} INS={line}")

add(f"\nCALLER_METHOD_BODY_COUNT={len(call_records)}")
for n, ((rel, owner, decl), body) in enumerate(sorted(call_records.items()), 1):
    add(f"\n=== CALLER_METHOD_{n} ===")
    add(f"FILE={rel}")
    add(f"OWNER={owner}")
    add(f"METHOD={decl}")
    add("\n".join(body))
    add(f"=== END_CALLER_METHOD_{n} ===")

add("\nPLAYLIST_DISPATCH_GRAPH=COMPLETE")
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text("\n".join(report) + "\n", encoding="utf-8")
print(f"PLAYLIST_DISPATCH_GRAPH=COMPLETE")
print(f"SMALI_FILE_COUNT={len(files)}")
for owner in sorted(owners_wanted):
    add_rec = classes.get(owner)
    print(f"{owner}_METHOD_COUNT={len(add_rec[1]) if add_rec else 0}")
for target, entries in callsites.items():
    print(f"CALLSITE_COUNT[{target}]={len(entries)}")
print(f"PLAYLIST_DISPATCH_GRAPH_REPORT={out}")
