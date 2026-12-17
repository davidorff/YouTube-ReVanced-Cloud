#!/usr/bin/env python3
"""Compare the startup VerifyError method in stock YouTube and the existing Run #166 APK."""
from __future__ import annotations

import argparse
import difflib
import hashlib
import re
import sys
from pathlib import Path

CLASS_RE = re.compile(r"^\s*\.class\s+.*?\s+(L[^\s]+;)\s*$")
METHOD_RE = re.compile(r"^\s*\.method\s+.*?\s+([^\s]+)\s*$")
TARGET_OWNER = "Latdz;"
TARGET_METHOD_KEY = "d([BLuyk;)V"
TARGET_REF = "Latdz;->d([BLuyk;)V"
OPTIONAL_MARKERS = ("j$/util/Optional", "Lj$/util/Optional;")
PATCH_MARKERS = (
    "app/revanced/extension",
    "VideoInformation",
    "HideAds",
    "VideoAds",
    "SpoofVideoStreams",
    "PlayerControls",
)

def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

def parse_class_file(path: Path) -> tuple[str | None, dict[str, list[str]]]:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None, {}
    owner = None
    for line in lines:
        m = CLASS_RE.match(line)
        if m:
            owner = m.group(1)
            break
    if owner != TARGET_OWNER:
        return owner, {}

    methods: dict[str, list[str]] = {}
    i = 0
    while i < len(lines):
        m = METHOD_RE.match(lines[i])
        if not m:
            i += 1
            continue
        key = m.group(1)
        end = i + 1
        while end < len(lines) and lines[end].strip() != ".end method":
            end += 1
        body = lines[i:min(end + 1, len(lines))]
        methods[key] = body
        i = end + 1
    return owner, methods

def find_owner(root: Path) -> tuple[Path, dict[str, list[str]]]:
    hits = []
    for path in sorted(root.glob("smali*/**/*.smali")):
        owner, methods = parse_class_file(path)
        if owner == TARGET_OWNER:
            hits.append((path, methods))
    if len(hits) != 1:
        raise RuntimeError(f"Expected exactly one {TARGET_OWNER} class file under {root}; found {len(hits)}")
    return hits[0]

def find_callsites(root: Path) -> list[str]:
    rows = []
    for path in sorted(root.glob("smali*/**/*.smali")):
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        owner = "UNKNOWN"
        current_method = "UNKNOWN"
        for line_no, line in enumerate(lines, 1):
            cm = CLASS_RE.match(line)
            if cm:
                owner = cm.group(1)
            mm = METHOD_RE.match(line)
            if mm:
                current_method = mm.group(1)
            if TARGET_REF in line and "invoke-" in line:
                rows.append(f"{owner}->{current_method} FILE={path.relative_to(root)} LINE={line_no}: {line.strip()}")
    return rows

def relevant_lines(body: list[str]) -> list[str]:
    out = []
    for i, line in enumerate(body):
        if any(marker in line for marker in OPTIONAL_MARKERS + PATCH_MARKERS):
            lo = max(0, i - 2)
            hi = min(len(body), i + 3)
            for context in body[lo:hi]:
                if context not in out:
                    out.append(context)
    return out

def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--stock", required=True, type=Path)
    p.add_argument("--final", required=True, type=Path)
    p.add_argument("--output", required=True, type=Path)
    args = p.parse_args()

    stock_file, stock_methods = find_owner(args.stock)
    final_file, final_methods = find_owner(args.final)
    stock_body = stock_methods.get(TARGET_METHOD_KEY)
    final_body = final_methods.get(TARGET_METHOD_KEY)
    if not stock_body or not final_body:
        raise RuntimeError(
            f"Missing target method {TARGET_METHOD_KEY}: stock={bool(stock_body)} final={bool(final_body)}"
        )

    report = [
        "# Run #166 startup VerifyError DEX comparison",
        "DIAGNOSTIC_ONLY=True",
        "APK_REBUILT=False",
        "APK_UPLOADED=False",
        f"STOCK_CLASS_FILE={stock_file.relative_to(args.stock)}",
        f"FINAL_CLASS_FILE={final_file.relative_to(args.final)}",
        f"STOCK_CLASS_FILE_SHA256={sha256(stock_file)}",
        f"FINAL_CLASS_FILE_SHA256={sha256(final_file)}",
        f"STOCK_METHOD_LINE_COUNT={len(stock_body)}",
        f"FINAL_METHOD_LINE_COUNT={len(final_body)}",
        f"ATDZ_D_METHOD_IDENTICAL_TO_STOCK={stock_body == final_body}",
        "",
        "## Exact method diff",
    ]
    diff = list(difflib.unified_diff(
        stock_body, final_body,
        fromfile="stock/Latdz.smali::d([BLuyk;)V",
        tofile="run166/Latdz.smali::d([BLuyk;)V",
        lineterm="",
    ))
    report.extend(diff if diff else ["NO_METHOD_DIFF"])
    report += ["", "## Relevant Optional and ReVanced hook instructions in stock method"]
    stock_relevant = relevant_lines(stock_body)
    report.extend(stock_relevant if stock_relevant else ["NO_RELEVANT_MARKERS"])
    report += ["", "## Relevant Optional and ReVanced hook instructions in Run #166 method"]
    final_relevant = relevant_lines(final_body)
    report.extend(final_relevant if final_relevant else ["NO_RELEVANT_MARKERS"])

    changed_keys = sorted(
        key for key in set(stock_methods) | set(final_methods)
        if stock_methods.get(key) != final_methods.get(key)
    )
    report += ["", "## Methods changed in class Latdz", f"ATDZ_CHANGED_METHOD_COUNT={len(changed_keys)}"]
    for key in changed_keys:
        a, b = stock_methods.get(key), final_methods.get(key)
        state = "ADDED" if a is None else "REMOVED" if b is None else "MODIFIED"
        report.append(f"ATDZ_CHANGED_METHOD={state} {key}")
        if a is not None and b is not None:
            method_diff = list(difflib.unified_diff(a, b, fromfile="stock", tofile="run166", lineterm=""))
            report.extend(method_diff[:300])
            if len(method_diff) > 300:
                report.append("METHOD_DIFF_TRUNCATED_AFTER_300_LINES")

    report += ["", "## Callsites to the failing method"]
    for row in find_callsites(args.final):
        report.append("FINAL_CALLSITE=" + row)
    if not find_callsites(args.final):
        report.append("FINAL_CALLSITE=NONE_FOUND")

    report += ["", "ATDZ_FINAL_METHOD_CONTAINS_OPTIONAL=" + str(any(x in "\n".join(final_body) for x in OPTIONAL_MARKERS)),
               "ATDZ_FINAL_METHOD_CONTAINS_REVANCED_HOOK=" + str(any(x in "\n".join(final_body) for x in PATCH_MARKERS)),
               "ATDZ_RUN166_COMPARISON=COMPLETE"]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text("\n".join(report) + "\n", encoding="utf-8")
    sys.stdout.write("\n".join(report) + "\n")
    return 0

if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"ATDZ_INSPECTION_ERROR={type(exc).__name__}: {exc}", file=sys.stderr)
        raise
