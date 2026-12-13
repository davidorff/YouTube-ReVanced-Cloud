#!/usr/bin/env python3
"""Read-only DEX/Smali audit for VideoInformation's playback-speed class matcher."""
from __future__ import annotations
import argparse
import json
import re
from pathlib import Path

ANCHOR = "PLAYBACK_RATE_MENU_BOTTOM_SHEET_FRAGMENT"
FACTORY_CALL = "Lqjf;->aW(Lcf;Ljava/lang/String;)Lqjf;"
CLASS_RE = re.compile(r"(?m)^\.class\s+.*?\s+(L[^ ]+;)\s*$")
METHOD_RE = re.compile(r"(?ms)^\.method\b.*?^\.end method\s*$")
DECL_RE = re.compile(r"^\.method\s+(.+?)\s+([^\s(]+)\((.*?)\)(\S+)\s*$")
STRING_RE = re.compile(r'(?m)^\s*const-string(?:/jumbo)?\s+[^,]+,\s*"([^"]*)"')
OP_RE = re.compile(r"(?m)^\s*([a-z][a-z0-9_/-]*)(?=\s|$)")

def parse_types(descriptor: str) -> list[str]:
    types: list[str] = []
    i = 0
    while i < len(descriptor):
        start = i
        while i < len(descriptor) and descriptor[i] == "[":
            i += 1
        if i >= len(descriptor):
            return []
        if descriptor[i] == "L":
            end = descriptor.find(";", i)
            if end < 0:
                return []
            i = end + 1
        else:
            i += 1
        types.append(descriptor[start:i])
    return types

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--decoded-root", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()
    root = args.decoded_root
    if not root.is_dir():
        raise SystemExit(f"Decoded APK directory not found: {root}")
    args.output_dir.mkdir(parents=True, exist_ok=True)

    total_methods = 0
    anchor_rows, anchor_shape_rows, shape_rows, malformed_anchor_methods = [], [], [], []
    qjf_methods, qjf_factory_methods, qjf_factory_callsites = [], [], []

    for path in sorted(root.glob("smali*/**/*.smali")):
        source = path.read_text(encoding="utf-8", errors="replace")
        owner_match = CLASS_RE.search(source)
        owner = owner_match.group(1) if owner_match else "UNKNOWN"
        for match in METHOD_RE.finditer(source):
            body = match.group(0)
            total_methods += 1
            declaration = body.splitlines()[0].strip()
            strings = STRING_RE.findall(body)
            has_anchor = ANCHOR in strings
            opcodes = OP_RE.findall(body)
            if owner == "Lqjf;":
                qjf_methods.append({"owner": owner, "declaration": declaration, "path": str(path.relative_to(root))})
            if FACTORY_CALL in body:
                qjf_factory_callsites.append({
                    "owner": owner, "declaration": declaration,
                    "path": str(path.relative_to(root)), "smali": body,
                })
            parsed = DECL_RE.match(declaration)
            if not parsed:
                if has_anchor:
                    malformed_anchor_methods.append({
                        "path": str(path.relative_to(root)),
                        "owner": owner,
                        "declaration": declaration,
                        "smali": body,
                    })
                continue

            flags = set(parsed.group(1).split())
            name = parsed.group(2)
            parameters = parse_types(parsed.group(3))
            return_type = parsed.group(4)
            if owner == "Lqjf;" and name == "aW":
                qjf_factory_methods.append({
                    "owner": owner, "declaration": declaration,
                    "parameter_types": parameters, "return_type": return_type,
                    "access_flags": sorted(flags), "smali": body,
                })
            shape_match = (
                "public" in flags
                and "static" in flags
                and return_type.startswith("L")
                and len(parameters) == 1
                and parameters[0].startswith("L")
                and "return-object" in opcodes
            )
            row = {
                "path": str(path.relative_to(root)),
                "owner": owner,
                "declaration": declaration,
                "name": name,
                "access_flags": sorted(flags),
                "parameter_types": parameters,
                "return_type": return_type,
                "contains_return_object": "return-object" in opcodes,
                "matches_declared_signature_and_opcode_shape": shape_match,
            }
            if shape_match:
                shape_rows.append(row)
            if has_anchor:
                row["anchor_literal"] = ANCHOR
                row["smali"] = body
                anchor_rows.append(row)
                if shape_match:
                    anchor_shape_rows.append(row)

    if len(anchor_shape_rows) == 1:
        result = "PASS_EXACT_ANCHOR_AND_DECLARED_METHOD_SHAPE_UNIQUE"
    elif len(anchor_shape_rows) > 1:
        result = "AMBIGUOUS_MULTIPLE_ANCHOR_METHODS_MATCH_DECLARED_SHAPE"
    elif not anchor_rows:
        result = "FAIL_ANCHOR_LITERAL_NOT_FOUND_IN_ANY_METHOD"
    else:
        result = "FAIL_ANCHOR_FOUND_BUT_DECLARED_METHOD_SHAPE_DIFFERS"

    report = {
        "target": "YouTube 21.39.525 (versionCode 1561299928)",
        "fingerprint_anchor": ANCHOR,
        "fingerprint_requirements": {
            "access_flags": ["public", "static"],
            "return_type_prefix": "L",
            "parameter_types": ["L"],
            "required_opcode": "return-object",
        },
        "parsed_method_count": total_methods,
        "anchor_method_count": len(anchor_rows),
        "anchor_and_shape_method_count": len(anchor_shape_rows),
        "all_methods_matching_shape_count": len(shape_rows),
        "matcher_result": result,
        "anchor_methods": anchor_rows,
        "anchor_shape_matches": anchor_shape_rows,
        "shape_methods": shape_rows,
        "malformed_anchor_methods": malformed_anchor_methods,
        "qjf_class_methods": qjf_methods,
        "qjf_factory_methods": qjf_factory_methods,
        "qjf_factory_callsites": qjf_factory_callsites,
        "report_only": True,
        "no_patch_applied": True,
        "no_apk_modified": True,
    }
    (args.output_dir / "playback-speed-class-fingerprint-audit.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )

    markdown = [
        "# YouTube 21.39.525 - playbackSpeedClassMethod DEX audit",
        "",
        f"- Parsed methods: {total_methods}",
        f"- Exact anchor methods: {len(anchor_rows)}",
        f"- Anchor methods matching declared shape: {len(anchor_shape_rows)}",
        f"- APK methods matching shape regardless of anchor: {len(shape_rows)}",
        f"- Matcher result: {result}",
        "",
        "This report inventories the pinned stock DEX only. It does not patch code.",
        "",
    ]
    for heading, rows in (
        ("Anchor methods", anchor_rows),
        ("Anchor + exact declared shape", anchor_shape_rows),
        ("Malformed anchor methods", malformed_anchor_methods),
    ):
        for index, row in enumerate(rows, 1):
            markdown += [
                f"## {heading} {index}",
                "",
                f"- Owner: {row['owner']}",
                f"- Method: {row.get('declaration', 'unparsed')}",
                f"- Matches declared shape: {row.get('matches_declared_signature_and_opcode_shape', False)}",
                "",
                "SMALI BEGIN",
                row.get("smali", ""),
                "SMALI END",
                "",
            ]
    markdown += ["## Lqjf factory method inventory", ""]
    for row in qjf_methods:
        markdown.append(f"- {row['declaration']}")
    for heading, rows in (("Lqjf aW factory definitions", qjf_factory_methods), ("Lqjf aW call sites", qjf_factory_callsites)):
        for index, row in enumerate(rows, 1):
            markdown += [f"## {heading} {index}", "", f"- Owner: {row['owner']}", f"- Method: {row['declaration']}", "", "SMALI BEGIN", row.get("smali", ""), "SMALI END", ""]
    (args.output_dir / "playback-speed-class-fingerprint-audit.md").write_text(
        "\n".join(markdown), encoding="utf-8"
    )

    print(f"PLAYBACK_SPEED_ANCHOR_METHOD_COUNT={len(anchor_rows)}")
    print(f"PLAYBACK_SPEED_ANCHOR_SHAPE_MATCH_COUNT={len(anchor_shape_rows)}")
    print(f"PLAYBACK_SPEED_ALL_SHAPE_METHOD_COUNT={len(shape_rows)}")
    print(f"VIDEO_INFORMATION_PLAYBACK_SPEED_FINGERPRINT_RESULT={result}")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
