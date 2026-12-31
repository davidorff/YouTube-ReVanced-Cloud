#!/usr/bin/env python3
"""Inspect YouTube 21.39.525 DEX for playlist engagement-panel auto-open paths."""
from __future__ import annotations

import re
import sys
from pathlib import Path

if len(sys.argv) != 3:
    raise SystemExit("Usage: inspect_playlist_autopen_dex.py <apktool-decoded-root> <report-path>")

root = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted(root.glob("smali*/**/*.smali"))
if not files:
    raise SystemExit(f"PLAYLIST_AUTOPEN_DEX=FAIL no smali files under {root}")

records = []
string_refs = []
call_refs = []
method_count = 0

def owner_from(lines: list[str]) -> str:
    line = next((x for x in lines if x.startswith(".class ")), "")
    m = re.search(r"(L[^ ]+;)$", line)
    return m.group(1) if m else "UNKNOWN"

for path in files:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        continue
    owner = owner_from(lines)
    i = 0
    while i < len(lines):
        if not lines[i].startswith(".method "):
            i += 1
            continue
        start = i
        end = next((j for j in range(start + 1, len(lines)) if lines[j] == ".end method"), start)
        decl = lines[start]
        body = lines[start:end + 1]
        block = "\n".join(body)
        method_count += 1
        markers = []
        for marker, label in (
            ("triggered_on_ui_ready", "UI_READY_KEY"),
            ("engagement-panel-playlist", "PLAYLIST_PANEL_ID"),
            ("engagement-panel-", "ENGAGEMENT_PANEL_ID"),
            ("Lanzb;->bU(", "PRESENTER_CALL"),
            ("Lajrz;->U(", "ENGAGEMENT_CONTROLLER_U_CALL"),
            ("Lajrz;", "ENGAGEMENT_CONTROLLER_REF"),
            ("Lajrl;", "ENGAGEMENT_PANEL_VIEW_REF"),
        ):
            if marker in block:
                markers.append(label)
        if markers:
            records.append((path.relative_to(root).as_posix(), owner, decl, markers, body))
        for n, line in enumerate(body, start + 1):
            if "const-string" in line and re.search(r"(?i)playlist|engagement|triggered_on_ui_ready", line):
                string_refs.append((path.relative_to(root).as_posix(), owner, decl, n, line.strip()))
            if "Lanzb;->bU(" in line or "Lajrz;->U(" in line:
                call_refs.append((path.relative_to(root).as_posix(), owner, decl, n, line.strip()))
        i = end + 1

report = []
def add(s: str = "") -> None:
    report.append(s)

add("PLAYLIST_AUTOPEN_DEX_INSPECTION=START")
add(f"SMALI_FILE_COUNT={len(files)}")
add(f"METHOD_COUNT={method_count}")
add(f"RELEVANT_METHOD_COUNT={len(records)}")
add(f"PLAYLIST_ENGAGEMENT_STRING_REF_COUNT={len(string_refs)}")
add(f"TARGET_PRESENTER_OR_CONTROLLER_CALL_COUNT={len(call_refs)}")

for n, rec in enumerate(records, 1):
    rel, owner, decl, markers, body = rec
    add(f"\n=== RELEVANT_METHOD_{n} ===")
    add(f"FILE={rel}")
    add(f"OWNER={owner}")
    add(f"METHOD={decl}")
    add(f"MARKERS={';'.join(markers)}")
    add("\n".join(body))
    add(f"=== END_RELEVANT_METHOD_{n} ===")

add("\n=== PLAYLIST_ENGAGEMENT_STRING_REFERENCES ===")
for rel, owner, decl, line_no, line in string_refs:
    add(f"{rel}:{line_no} OWNER={owner} METHOD={decl} INSTRUCTION={line}")

add("\n=== PRESENTER_AND_CONTROLLER_CALLS ===")
for rel, owner, decl, line_no, line in call_refs:
    add(f"{rel}:{line_no} OWNER={owner} METHOD={decl} INSTRUCTION={line}")

add("\n=== SUMMARY ===")
add(f"METHODS_WITH_UI_READY_KEY={sum('UI_READY_KEY' in r[3] for r in records)}")
add(f"METHODS_WITH_EXACT_PLAYLIST_PANEL_ID={sum('PLAYLIST_PANEL_ID' in r[3] for r in records)}")
add(f"METHODS_WITH_PRESENTER_CALL={sum('PRESENTER_CALL' in r[3] for r in records)}")
add("PLAYLIST_AUTOPEN_DEX_INSPECTION=COMPLETE")

out.parent.mkdir(parents=True, exist_ok=True)
out.write_text("\n".join(report) + "\n", encoding="utf-8")
print("\n".join(report))
print(f"PLAYLIST_AUTOPEN_DEX_REPORT={out}")
