#!/usr/bin/env python3
"""Inspect YouTube 21.39.525 smali for the VideoInformation time-method fingerprint."""
from __future__ import annotations

import re
import sys
from pathlib import Path

if len(sys.argv) != 3:
    raise SystemExit("Usage: inspect_video_time_dex.py <apktool-decoded-root> <report-path>")

root = Path(sys.argv[1])
report_path = Path(sys.argv[2])
smali_files = sorted(root.glob("smali*/**/*.smali"))
if not smali_files:
    raise SystemExit(f"VIDEO_TIME_DEX_INSPECTION=FAIL no smali files under {root}")

records = []
marker = "Media progress reported outside media playback"
string_records = []
opcode_pairs = []
seek_terms = re.compile(r"seek|progress|player.?controller|set.?time|playback.?time", re.I)

for path in smali_files:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        continue

    class_line = next((line for line in lines if line.startswith(".class ")), "")
    owner_match = re.search(r"(L[^ ]+;)$", class_line)
    owner = owner_match.group(1) if owner_match else "UNKNOWN"

    i = 0
    while i < len(lines):
        if not lines[i].startswith(".method "):
            i += 1
            continue
        start = i
        end = next((j for j in range(start + 1, len(lines)) if lines[j] == ".end method"), start)
        declaration = lines[start]
        body = lines[start:end + 1]
        instructions = []
        for body_index, raw in enumerate(body):
            stripped = raw.strip()
            if not stripped or stripped.startswith((".", ":", "#")):
                continue
            opcode = stripped.split(None, 1)[0]
            if opcode.startswith(("invoke-", "iget", "iput", "sget", "const-string", "move-result")):
                instructions.append((body_index, opcode, stripped))

        body_text = "\n".join(body)
        marker_hits = [line.strip() for line in body if marker.lower() in line.lower()]
        if marker_hits:
            string_records.append((path.relative_to(root), owner, declaration, body))

        invoke_positions = [n for n, (_, op, _) in enumerate(instructions) if op == "invoke-direct/range"]
        iget_positions = [n for n, (_, op, _) in enumerate(instructions) if op == "iget-object"]
        pair_gaps = []
        for left in invoke_positions:
            for right in iget_positions:
                if right > left:
                    gap = right - left - 1
                    if gap <= 12:
                        pair_gaps.append((gap, instructions[left], instructions[right]))
        if pair_gaps:
            best_gap = min(x[0] for x in pair_gaps)
            records.append((best_gap, path.relative_to(root), owner, declaration, body, instructions, pair_gaps, seek_terms.search(body_text) is not None))
        i = end + 1

records.sort(key=lambda x: (x[0], str(x[1]), x[2], x[3]))
report = []
def add(value: str = "") -> None:
    report.append(str(value))

add("VIDEO_TIME_DEX_INSPECTION=START")
add(f"SMALI_FILE_COUNT={len(smali_files)}")
add(f"METHOD_WITH_MEDIA_PROGRESS_MARKER_COUNT={len(string_records)}")
for n, (path, owner, declaration, body) in enumerate(string_records[:30], 1):
    add(f"\n=== MEDIA_PROGRESS_MARKER_{n} ===")
    add(f"FILE={path}")
    add(f"OWNER={owner}")
    add(f"METHOD={declaration}")
    add("\n".join(body))

add(f"INVOKE_DIRECT_RANGE_THEN_IGET_OBJECT_METHOD_COUNT={len(records)}")
add(f"INVOKE_DIRECT_RANGE_THEN_IGET_OBJECT_WITH_SEEK_TERMS_COUNT={sum(1 for x in records if x[7])}")
for n, record in enumerate(records[:120], 1):
    gap, path, owner, declaration, body, instructions, pairs, has_terms = record
    add(f"\n=== TIME_METHOD_CANDIDATE_{n} ===")
    add(f"FILE={path}")
    add(f"OWNER={owner}")
    add(f"METHOD={declaration}")
    add(f"BEST_OPCODE_GAP={gap}")
    add(f"HAS_SEEK_OR_PROGRESS_TERMS={has_terms}")
    for pair_gap, left, right in sorted(pairs, key=lambda x: x[0])[:5]:
        add(f"OPCODE_PAIR gap={pair_gap} invoke={left[2]} iget={right[2]}")
    # Emit the full body for close or semantically relevant candidates.
    if n <= 30 or has_terms:
        add("METHOD_BODY_BEGIN")
        add("\n".join(body))
        add("METHOD_BODY_END")

add("VIDEO_TIME_DEX_INSPECTION=COMPLETE")
report_path.parent.mkdir(parents=True, exist_ok=True)
report_path.write_text("\n".join(report) + "\n", encoding="utf-8")
# Preserve the complete audit in the report file, but keep Actions logs compact.
# Printing every Smali method body caused tens of thousands of runner log lines.
summary_prefixes = (
    "VIDEO_TIME_DEX_INSPECTION=START",
    "SMALI_FILE_COUNT=",
    "METHOD_WITH_MEDIA_PROGRESS_MARKER_COUNT=",
    "INVOKE_DIRECT_RANGE_THEN_IGET_OBJECT_METHOD_COUNT=",
    "INVOKE_DIRECT_RANGE_THEN_IGET_OBJECT_WITH_SEEK_TERMS_COUNT=",
    "VIDEO_TIME_DEX_INSPECTION=COMPLETE",
)
for line in report:
    if line.startswith(summary_prefixes):
        print(line)
print(f"VIDEO_TIME_DEX_REPORT={report_path}")
