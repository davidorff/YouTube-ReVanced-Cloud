#!/usr/bin/env python3
"""Discover safe YouTube seekbar tap hook candidates from a pinned APK DEX."""
from __future__ import annotations

import argparse
import json
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

CLASS_RE = re.compile(r"^\.class\s+(.*?)\s+(L[^\s]+;)")
SUPER_RE = re.compile(r"^\.super\s+(L[^\s]+;)")
IMPLEMENTS_RE = re.compile(r"^\.implements\s+(L[^\s]+;)")
FIELD_RE = re.compile(r"^\.field\s+(.*?)\s+([^\s:]+):(\S+)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
OPCODE_RE = re.compile(r"^\s*([a-z][a-z0-9_/-]*)\b")
METHOD_REF_RE = re.compile(r"(L[^;\s]+;->[^\s,]+)")
RESOURCE_CONST_RE = re.compile(r"^\s*const(?:/jumbo|/\d+)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")

OLD_HANDLER_OPCODES = [
    "invoke-virtual", "return", "iget-object", "iget-boolean", "if-eqz",
    "invoke-virtual", "return", "int-to-float", "int-to-float",
    "invoke-virtual", "move-result", "if-eqz", "invoke-virtual", "invoke-virtual",
]
POINT_CTOR = "Landroid/graphics/Point;-><init>(II)V"
OPTIONAL_OF = "Lj$/util/Optional;->of(Ljava/lang/Object;)Lj$/util/Optional;"
TIMELINE_MARKERS = "[Lcom/google/android/libraries/youtube/player/features/overlay/timebar/TimelineMarker;"
SEEK_NAME_RE = re.compile(r"(seek|scrub|time.?bar|progress|timeline|track.?bar)", re.I)
SEEK_RESOURCE_RE = re.compile(r"(seek|scrub|time.?bar|progress|timeline|player_control)", re.I)
TOUCH_NAMES = {"onTouchEvent", "onInterceptTouchEvent", "onTouch"}


@dataclass
class Method:
    owner: str
    path: str
    flags: tuple[str, ...]
    name: str
    descriptor: str
    lines: list[str]

    @property
    def body(self) -> str:
        return "\n".join(self.lines)

    @property
    def opcodes(self) -> list[str]:
        result: list[str] = []
        for line in self.lines:
            if line.lstrip().startswith((".", ":", "#")):
                continue
            match = OPCODE_RE.match(line)
            if match:
                result.append(match.group(1))
        return result

    @property
    def invokes(self) -> list[str]:
        return [
            match.group(1)
            for line in self.lines
            if line.lstrip().startswith("invoke-")
            for match in [METHOD_REF_RE.search(line)]
            if match
        ]


@dataclass
class ClassInfo:
    owner: str
    path: str
    superclass: str
    interfaces: list[str]
    fields: list[tuple[str, str, str]]
    methods: list[Method]


def parse_dex(root: Path) -> tuple[list[ClassInfo], list[Method]]:
    classes: list[ClassInfo] = []
    all_methods: list[Method] = []
    for path in sorted(root.glob("smali*/**/*.smali")):
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        owner = "UNKNOWN"
        superclass = ""
        interfaces: list[str] = []
        fields: list[tuple[str, str, str]] = []
        for line in lines:
            match = CLASS_RE.match(line)
            if match:
                owner = match.group(2)
            match = SUPER_RE.match(line)
            if match:
                superclass = match.group(1)
            match = IMPLEMENTS_RE.match(line)
            if match:
                interfaces.append(match.group(1))
            match = FIELD_RE.match(line)
            if match:
                fields.append((match.group(1), match.group(2), match.group(3)))

        class_methods: list[Method] = []
        i = 0
        while i < len(lines):
            match = METHOD_RE.match(lines[i])
            if not match:
                i += 1
                continue
            flags = tuple(match.group(1).split())
            name = match.group(2)
            descriptor = match.group(3)
            end = i + 1
            while end < len(lines) and lines[end].strip() != ".end method":
                end += 1
            method = Method(
                owner, str(path.relative_to(root)).replace("\\", "/"),
                flags, name, descriptor, lines[i:min(end + 1, len(lines))]
            )
            class_methods.append(method)
            all_methods.append(method)
            i = end + 1
        classes.append(ClassInfo(
            owner, str(path.relative_to(root)).replace("\\", "/"),
            superclass, interfaces, fields, class_methods
        ))
    return classes, all_methods


def load_public_ids(root: Path) -> dict[int, set[str]]:
    result: dict[int, set[str]] = {}
    for path in root.glob("res/values*/public.xml"):
        try:
            document = ET.parse(path)
        except (OSError, ET.ParseError):
            continue
        for item in document.getroot().iter("public"):
            if item.attrib.get("type") != "id":
                continue
            try:
                resource_id = int(item.attrib["id"], 16)
            except (KeyError, ValueError):
                continue
            result.setdefault(resource_id, set()).add(item.attrib.get("name", ""))
    return result


def has_ordered_opcodes(method: Method, expected: list[str]) -> bool:
    actual = method.opcodes
    width = len(expected)
    return any(actual[i:i + width] == expected for i in range(len(actual) - width + 1))


def method_score(method: Method, class_info: ClassInfo) -> tuple[int, list[str]]:
    body = method.body
    score = 0
    reasons: list[str] = []
    if POINT_CTOR in body:
        score += 6
        reasons.append("Point(II) constructor")
    if OPTIONAL_OF in body:
        score += 4
        reasons.append("Optional.of")
    if any(field_type == "Lj$/util/Optional;" for _, _, field_type in class_info.fields):
        score += 2
        reasons.append("Optional field")
    if any(field_type == TIMELINE_MARKERS for _, _, field_type in class_info.fields):
        score += 6
        reasons.append("TimelineMarker[] field")
    if "Landroid/view/View$OnLayoutChangeListener;" in class_info.interfaces:
        score += 4
        reasons.append("OnLayoutChangeListener")
    if "Landroid/view/MotionEvent;->getAction" in body:
        score += 2
        reasons.append("MotionEvent action handling")
    if "Landroid/view/MotionEvent;->getX" in body or "Landroid/view/MotionEvent;->getY" in body:
        score += 2
        reasons.append("MotionEvent coordinates")
    if any("->seekTo(" in ref or "->setProgress(" in ref or "->onScrub" in ref for ref in method.invokes):
        score += 3
        reasons.append("seek/progress/scrub call")
    if any("Landroid/graphics/Point;" in ref for ref in method.invokes):
        score += 1
        reasons.append("Point reference")
    if "const" in body and ("0x7fffffff" in body.lower() or "2147483647" in body):
        score += 1
        reasons.append("Integer.MAX_VALUE anchor")
    return score, reasons


def render_method(method: Method, title: str, limit: int = 100) -> list[str]:
    output = [
        f"### {title}",
        f"- Method: {method.owner}->{method.name}{method.descriptor}",
        f"- Flags: {' '.join(method.flags)}",
        f"- File: {method.path}",
        f"- Instructions: {len(method.opcodes)}",
        "- Invoke references:",
    ]
    invokes = method.invokes
    output.extend(f"  - {ref}" for ref in invokes[:35])
    if len(invokes) > 35:
        output.append(f"  - ... {len(invokes) - 35} more")
    output.append("")
    output.extend(method.lines[:limit])
    if len(method.lines) > limit:
        output.append("# ... method truncated ...")
    output.append("")
    return output


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--decoded-root", type=Path, required=True)
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument("--output-markdown", type=Path, required=True)
    args = parser.parse_args()

    root = args.decoded_root
    if not root.is_dir() or not list(root.glob("smali*/**/*.smali")):
        raise SystemExit(f"Decoded APK has no smali files: {root}")

    classes, methods = parse_dex(root)
    public_ids = load_public_ids(root)
    id_names = {name for values in public_ids.values() for name in values}
    class_by_owner = {info.owner: info for info in classes}
    seek_resources = sorted(name for name in id_names if SEEK_RESOURCE_RE.search(name))
    seek_resource_set = set(seek_resources)

    resource_methods: list[Method] = []
    for method in methods:
        for line in method.lines:
            match = RESOURCE_CONST_RE.match(line)
            if match:
                try:
                    rid = int(match.group(1), 0)
                except ValueError:
                    continue
                if public_ids.get(rid, set()) & seek_resource_set:
                    resource_methods.append(method)
                    break

    touch_methods = [
        method for method in methods
        if method.name in TOUCH_NAMES
        and ("Landroid/view/MotionEvent;" in method.descriptor or method.name == "onTouch")
    ]
    candidate_rows = []
    for method in touch_methods:
        info = class_by_owner.get(method.owner)
        if not info:
            continue
        score, reasons = method_score(method, info)
        # Always retain exact public-final onTouchEvent(MotionEvent):boolean
        # candidates, even when YouTube removed all former Point/Optional anchors.
        exact_motion_touch = (
            method.name == "onTouchEvent"
            and method.descriptor == "(Landroid/view/MotionEvent;)Z"
            and "public" in method.flags and "final" in method.flags
        )
        if score > 0 or exact_motion_touch:
            candidate_rows.append((score, reasons, method, info))
    candidate_rows.sort(key=lambda row: (-row[0], row[2].owner, row[2].name))

    handler_methods = [method for method in methods if has_ordered_opcodes(method, OLD_HANDLER_OPCODES)]
    handler_refs: set[str] = set()
    handler_details = []
    for method in handler_methods:
        refs = method.invokes
        selected = [refs[0], refs[-1]] if refs else []
        handler_refs.update(selected)
        handler_details.append({
            "owner": method.owner, "name": method.name, "descriptor": method.descriptor,
            "path": method.path, "selected_invoke_refs": selected,
            "body": method.lines[:100],
        })

    handler_callers = []
    if handler_refs:
        for method in methods:
            refs = sorted(set(method.invokes) & handler_refs)
            if refs:
                handler_callers.append({
                    "owner": method.owner, "name": method.name, "descriptor": method.descriptor,
                    "path": method.path, "references": refs, "body": method.lines[:140],
                })

    seek_classes = []
    for info in classes:
        fields = [f for f in info.fields if SEEK_NAME_RE.search(f[1]) or SEEK_NAME_RE.search(f[2])]
        timeline_fields = [f for f in info.fields if f[2] == TIMELINE_MARKERS]
        if fields or timeline_fields:
            seek_classes.append({
                "owner": info.owner, "path": info.path, "superclass": info.superclass,
                "interfaces": info.interfaces,
                "fields": [{"flags": f[0], "name": f[1], "type": f[2]} for f in fields + timeline_fields],
            })

    layout_hits = []
    for path in sorted(root.glob("res/layout*/*.xml")):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        names = sorted(name for name in seek_resources if re.search(r"@(?:\+)?id/" + re.escape(name) + r"(?=[\s\"/>])", text))
        if names:
            layout_hits.append({
                "path": str(path.relative_to(root)).replace("\\", "/"),
                "resources": names,
                "lines": [line.strip()[:300] for line in text.splitlines() if any(n in line for n in names)][:60],
            })

    # Preserve the complete real Player seekbar event path, not only a
    # short prefix. The high-scoring target is the app's obfuscated time-bar
    # view; its direct superclass chain and seek callbacks are needed to
    # distinguish tap completion from horizontal drag updates.
    method_index = {
        f"{method.owner}->{method.name}{method.descriptor}": method
        for method in methods
    }
    primary_row = next(
        (row for row in candidate_rows
         if row[2].owner == "Ljol;" and row[2].name == "onTouchEvent"),
        candidate_rows[0] if candidate_rows else None,
    )
    tap_seek_runtime_context = None
    if primary_row is not None:
        score, reasons, primary_method, primary_info = primary_row
        hierarchy = []
        hierarchy_owners = []
        owner = primary_info.owner
        for _ in range(8):
            info = class_by_owner.get(owner)
            if info is None or owner in hierarchy_owners:
                break
            hierarchy_owners.append(owner)
            hierarchy.append({
                "owner": info.owner,
                "path": info.path,
                "superclass": info.superclass,
                "interfaces": info.interfaces,
                "fields": [
                    {"flags": flags, "name": name, "type": typ}
                    for flags, name, typ in info.fields
                ],
            })
            owner = info.superclass

        runtime_owners = set(hierarchy_owners) | {"Ljol;", "Larcm;"}
        important_method_names = {
            "onTouchEvent", "l", "k", "Y", "J", "I", "K",
            "N", "S", "T", "R", "Q", "gY", "r", "isEnabled",
        }
        requested_refs = set(primary_method.invokes)
        requested_methods = []
        seen_refs = set()
        for info in classes:
            if info.owner not in runtime_owners:
                continue
            for method in info.methods:
                ref = f"{method.owner}->{method.name}{method.descriptor}"
                should_include = (
                    ref in requested_refs
                    or (method.owner == "Ljol;" and method.name == "l" and method.descriptor == "(I)V")
                    or (method.owner == "Larcm;" and method.name in important_method_names)
                )
                if should_include and ref not in seen_refs:
                    seen_refs.add(ref)
                    requested_methods.append({
                        "owner": method.owner,
                        "name": method.name,
                        "descriptor": method.descriptor,
                        "flags": list(method.flags),
                        "path": method.path,
                        "instruction_count": len(method.opcodes),
                        "body": method.lines,
                        "invokes": method.invokes,
                    })
        tap_seek_runtime_context = {
            "primary_method": {
                "owner": primary_method.owner,
                "name": primary_method.name,
                "descriptor": primary_method.descriptor,
                "flags": list(primary_method.flags),
                "path": primary_method.path,
                "score": score,
                "reasons": reasons,
                "instruction_count": len(primary_method.opcodes),
                "body": primary_method.lines,
                "invokes": primary_method.invokes,
            },
            "class_hierarchy": hierarchy,
            "related_seek_methods": requested_methods,
        }

    report = {
        "target": {"youtube_version": "21.39.525", "version_code": "1561299928",
                   "stock_apk_sha256": "6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"},
        "counts": {
            "smali_classes": len(classes), "methods": len(methods),
            "touch_methods": len(touch_methods),
            "exact_public_final_motion_on_touch_events": sum(
                1 for m in touch_methods if m.name == "onTouchEvent"
                and m.descriptor == "(Landroid/view/MotionEvent;)Z"
                and "public" in m.flags and "final" in m.flags
            ),
            "seek_resource_names": len(seek_resources),
            "resource_referencing_methods": len(resource_methods),
            "tap_seek_scored_candidates": len(candidate_rows),
            "legacy_handler_fingerprint_matches": len(handler_methods),
        },
        "seek_resource_names": seek_resources,
        "seek_classes": seek_classes,
        "seek_layouts": layout_hits,
        "legacy_handler_fingerprint_matches": handler_details,
        "legacy_handler_direct_callers": handler_callers,
        "tap_seek_runtime_context": tap_seek_runtime_context,
        "tap_seek_candidates": [
            {"score": score, "reasons": reasons, "owner": method.owner, "name": method.name,
             "descriptor": method.descriptor, "flags": list(method.flags), "path": method.path,
             "superclass": info.superclass, "interfaces": info.interfaces,
             "class_fields": [{"name": name, "type": typ, "flags": flags} for flags, name, typ in info.fields],
             "body": method.lines[:180], "invokes": method.invokes}
            for score, reasons, method, info in candidate_rows[:40]
        ],
    }

    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_markdown.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    lines = [
        "# Tap-to-seek DEX target investigation",
        "",
        "Target: YouTube 21.39.525 / stock versionCode 1561299928",
        f"Decoded classes: {len(classes)}; methods: {len(methods)}",
        "",
        "## Summary",
        "",
        f"- Touch methods: {len(touch_methods)}",
        f"- Exact public-final onTouchEvent(MotionEvent):boolean: {sum(1 for m in touch_methods if m.name == 'onTouchEvent' and m.descriptor == '(Landroid/view/MotionEvent;)Z' and 'public' in m.flags and 'final' in m.flags)}",
        f"- Seek-related resource IDs: {len(seek_resources)}",
        f"- Methods referencing seek-related resource IDs: {len(resource_methods)}",
        f"- Scored touch-handler candidates: {len(candidate_rows)}",
        f"- Legacy handler opcode-fingerprint matches: {len(handler_methods)}",
        "",
        "## Seek-related resources",
        "",
    ]
    lines.extend(f"- {name}" for name in seek_resources)
    lines += ["", "## Seek-related view classes", ""]
    for info in seek_classes[:100]:
        lines.append(f"- {info['owner']} extends {info['superclass']}; interfaces={info['interfaces']}; file={info['path']}")
        for field in info["fields"][:30]:
            lines.append(f"  - {field['name']}: {field['type']}")
    lines += ["", "## Seek-related layouts", ""]
    for layout in layout_hits[:80]:
        lines.append(f"- {layout['path']} ids={layout['resources']}")
        lines.extend(f"  - {line}" for line in layout["lines"][:15])
    lines += ["", "## Legacy handler fingerprint and referenced seek methods", ""]
    for item in handler_details[:25]:
        lines.append(f"- {item['owner']}->{item['name']}{item['descriptor']} file={item['path']} refs={item['selected_invoke_refs']}")
        method = next((m for m in methods if m.owner == item["owner"] and m.name == item["name"] and m.descriptor == item["descriptor"]), None)
        if method:
            lines.extend(render_method(method, "Legacy handler"))
    lines += ["", "## Direct callers of the two legacy seek method references", ""]
    for item in handler_callers[:25]:
        lines.append(f"- {item['owner']}->{item['name']}{item['descriptor']} refs={item['references']} file={item['path']}")
        method = next((m for m in methods if m.owner == item["owner"] and m.name == item["name"] and m.descriptor == item["descriptor"]), None)
        if method:
            lines.extend(render_method(method, "Caller"))
    lines += ["", "## Full primary Player seekbar method and related callbacks", ""]
    if tap_seek_runtime_context is None:
        lines.append("No primary seekbar touch-handler candidate was resolved.")
    else:
        primary = tap_seek_runtime_context["primary_method"]
        lines.append(
            f"Primary method: {primary['owner']}->{primary['name']}{primary['descriptor']} "
            f"score={primary['score']} path={primary['path']}"
        )
        lines.extend(render_method(
            method_index[f"{primary['owner']}->{primary['name']}{primary['descriptor']}"],
            "Complete primary seekbar onTouchEvent method",
            limit=len(primary["body"]),
        ))
        lines += ["### Class hierarchy", ""]
        for info in tap_seek_runtime_context["class_hierarchy"]:
            lines.append(
                f"- {info['owner']} extends {info['superclass']}; "
                f"interfaces={info['interfaces']}; file={info['path']}"
            )
        lines += ["", "### Related seek/touch helper methods", ""]
        for helper in tap_seek_runtime_context["related_seek_methods"]:
            lines.append(
                f"- {helper['owner']}->{helper['name']}{helper['descriptor']} "
                f"file={helper['path']} instructions={helper['instruction_count']}"
            )
            helper_method = method_index.get(
                f"{helper['owner']}->{helper['name']}{helper['descriptor']}"
            )
            if helper_method is not None:
                lines.extend(render_method(
                    helper_method,
                    "Related seek/touch helper",
                    limit=len(helper_method.lines),
                ))
    lines += ["", "## Ranked MotionEvent touch-handler candidates", ""]
    for index, (score, reasons, method, info) in enumerate(candidate_rows[:40], 1):
        lines.append(f"### Candidate {index} - score {score}")
        lines.append(f"- Reason: {', '.join(reasons)}")
        lines.append(f"- Class: {method.owner} extends {info.superclass}; interfaces={info.interfaces}")
        lines.extend(render_method(method, "Candidate touch method", limit=180))
    lines += [
        "",
        "## Interpretation",
        "",
        "This is discovery evidence, not an applied patch. Prefer a hook on the actual seekbar view touch path.",
        "The implementation must gate only a deliberate tap and must not alter horizontal scrubbing, vertical swipe navigation, double-tap seeking, playback speed, or player-panel gestures.",
    ]
    args.output_markdown.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"TAP_TO_SEEK_DEX_PROBE_CLASSES={len(classes)}")
    print(f"TAP_TO_SEEK_DEX_PROBE_METHODS={len(methods)}")
    print(f"TAP_TO_SEEK_DEX_TOUCH_METHODS={len(touch_methods)}")
    print(f"TAP_TO_SEEK_DEX_SEEK_RESOURCES={len(seek_resources)}")
    print(f"TAP_TO_SEEK_DEX_CANDIDATES={len(candidate_rows)}")
    print(f"TAP_TO_SEEK_DEX_LEGACY_HANDLER_MATCHES={len(handler_methods)}")
    print(f"TAP_TO_SEEK_DEX_REPORT_JSON={args.output_json}")
    print(f"TAP_TO_SEEK_DEX_REPORT_MD={args.output_markdown}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
