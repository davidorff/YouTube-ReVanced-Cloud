#!/usr/bin/env python3
"""Report-only DEX/resource candidate finder for the pinned YouTube 21.39.525 APK.

It does not patch APKs or claim compatibility. All matches require source review,
isolated patch application, decoded bytecode/resource validation and device tests.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

EXPECTED_STOCK_SHA256 = "6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"
OFFICIAL_SOURCE = "jleider/revanced-patches@5590017e457db37e5eddd69c8f8efc465da87155"
RESOURCE_NAMES = {
    "playback_speed": {"menu_item_playback_speed", "varispeed_unavailable_message"},
    "video_quality": {
        "video_quality_quick_menu_advanced_menu_description",
        "video_quality_bottom_sheet_list_fragment_title",
        "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT",
        "currentVideoFormat",
    },
    "seekbar": {
        "inline_time_bar_played_not_highlighted_color",
        "inline_time_bar_colorized_bar_played_color_dark",
        "reel_time_bar_played_color",
        "inline_time_bar_live_seekable_range",
        "ytStaticBrandRed",
        "yt_youtube_magenta",
    },
}
FLAG_LITERALS = {
    45379021: "swiping_up_gesture",
    45411330: "disable_fast_forward_legacy",
    45691569: "fullscreen_large_seekbar",
    45719140: "server_side_max_playback_speed",
}

@dataclass
class Method:
    owner: str
    path: str
    declaration: str
    flags: str
    name: str
    descriptor: str
    lines: list[str]

    @property
    def text(self) -> str:
        return "\n".join(self.lines)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_methods(root: Path):
    method_re = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
    class_re = re.compile(r"^\.class\s+.*?\s(L[^\s]+;)")
    for path in sorted(root.glob("smali*/**/*.smali")):
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        class_match = next((class_re.match(line) for line in lines
                            if line.startswith(".class ") and class_re.match(line)), None)
        owner = class_match.group(1) if class_match else "UNKNOWN"
        relative = str(path.relative_to(root))
        index = 0
        while index < len(lines):
            match = method_re.match(lines[index])
            if not match:
                index += 1
                continue
            start = index
            end = start + 1
            while end < len(lines) and lines[end] != ".end method":
                end += 1
            if end == len(lines):
                end = min(len(lines) - 1, start + 120)
            body = lines[start:end + 1]
            yield Method(owner, relative, lines[start], match.group(1),
                         match.group(2), match.group(3), body)
            index = end + 1


def parse_public_resources(root: Path) -> dict[str, dict[str, str]]:
    resources: dict[str, dict[str, str]] = {}
    for path in root.glob("res/values*/public.xml"):
        try:
            xml = ET.parse(path)
        except (ET.ParseError, OSError):
            continue
        for node in xml.getroot():
            if node.tag != "public":
                continue
            rtype, name, rid = node.get("type"), node.get("name"), node.get("id")
            if rtype and name and rid:
                resources.setdefault(rtype, {})[name] = rid.lower()
    return resources


def score(method: Method, group: str) -> tuple[int, list[str]]:
    body = method.text
    evidence: list[str] = []
    if group == "playback_speed":
        anchors = [
            ("menu_item_playback_speed", "speed menu resource"),
            ("DecimalFormat", "DecimalFormat"),
            ('"0.0#"', "speed format pattern"),
            ('"setPlaybackRate"', "playback rate setter"),
            ("0x3e800000", "0.25f lower bound"),
            ("0x3e80", "0.25f high16"),
            ("0x40800000", "4.0f upper bound"),
            ("0x4080", "4.0f high16"),
            ("[F", "float array"),
            (hex(45719140), "server-side speed feature flag"),
        ]
    elif group == "video_quality":
        anchors = [
            ("VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT", "quality bottom-sheet marker"),
            ("currentVideoFormat=", "current format string"),
            ("DefaultOverflowOverlay", "overflow overlay"),
            ("onItemClick", "quality list callback"),
            ("AdapterView;->getItemAtPosition", "adapter item lookup"),
            ("AdapterView;->getItemIdAtPosition", "adapter item ID lookup"),
        ]
    elif group == "seekbar":
        anchors = [
            ("onTouchEvent", "touch handler"),
            ("Landroid/view/MotionEvent;", "MotionEvent"),
            ("Landroid/graphics/Point;", "Point allocation"),
            ("Lj$/util/Optional;", "desugared Optional"),
            ("67108864", "slide-to-seek literal"),
            ("0x4000000", "slide-to-seek hex literal"),
            ("NextGenWatchLayout", "next-generation watch layout"),
            ("Landroid/widget/ProgressBar;->setMax", "history progress bar"),
        ]
        anchors.extend((hex(value), "feature flag " + name)
                       for value, name in FLAG_LITERALS.items())
    else:
        anchors = [
            ("onBoundsChange", "Litho onBoundsChange"),
            ("Landroid/graphics/Path;", "Path field"),
            ("Landroid/graphics/Paint;", "Paint field"),
            ("Landroid/graphics/Paint;->setColor(I)V", "Paint.setColor"),
            ("setAnimation", "Lottie animation"),
            ("Landroid/graphics/LinearGradient;", "LinearGradient"),
        ]
    for needle, label in anchors:
        if needle in body:
            evidence.append(label)
    if group == "playback_speed" and ("size()I" in body or "->size()I" in body):
        evidence.append("collection size call")
    if group == "playback_speed" and "new-array" in body:
        evidence.append("new-array opcode")
    return len(evidence), evidence


def add_top_candidate(rows: list[dict], candidate: dict, limit: int = 25) -> None:
    rows.append(candidate)
    rows.sort(key=lambda row: (-row["score"], row["path"], row["declaration"]))
    if len(rows) > limit:
        rows.pop()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--decoded-root", type=Path, required=True)
    parser.add_argument("--stock-apk", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--expected-stock-sha256", default=EXPECTED_STOCK_SHA256)
    args = parser.parse_args()
    if not args.decoded_root.is_dir():
        raise SystemExit("Decoded APK directory not found: " + str(args.decoded_root))
    if not args.stock_apk.is_file():
        raise SystemExit("Stock APK not found: " + str(args.stock_apk))
    actual_hash = sha256(args.stock_apk)
    if args.expected_stock_sha256 and actual_hash.lower() != args.expected_stock_sha256.lower():
        raise SystemExit("Stock APK SHA-256 mismatch: expected " + args.expected_stock_sha256
                         + ", got " + actual_hash)
    args.output_dir.mkdir(parents=True, exist_ok=True)

    resources = parse_public_resources(args.decoded_root)
    resource_ids = {
        name: rid
        for names in RESOURCE_NAMES.values()
        for name in names
        for values in resources.values()
        if (rid := values.get(name))
    }
    groups = {
        "playback_speed": [],
        "video_quality": [],
        "seekbar": [],
        "theme_and_seekbar_color": [],
    }
    thresholds = {"playback_speed": 2, "video_quality": 1, "seekbar": 2, "theme_and_seekbar_color": 2}
    literal_anchors = [
        "menu_item_playback_speed",
        "varispeed_unavailable_message",
        "currentVideoFormat=",
        "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT",
        "video_quality_quick_menu_advanced_menu_description",
        "video_quality_bottom_sheet_list_fragment_title",
        "inline_time_bar_played_not_highlighted_color",
        "reel_time_bar_played_color",
        "yt_youtube_magenta",
    ]
    occurrences = {anchor: [] for anchor in literal_anchors}
    method_count = 0
    for method in parse_methods(args.decoded_root):
        method_count += 1
        body = method.text
        id_hits = [name for name, rid in resource_ids.items() if rid in body]
        for group in groups:
            points, evidence = score(method, group)
            if group in ("video_quality", "theme_and_seekbar_color"):
                evidence.extend("resource ID reference: " + name for name in id_hits)
                points += len(id_hits)
            if points < thresholds[group]:
                continue
            row = {
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "flags": method.flags,
                "name": method.name,
                "descriptor": method.descriptor,
                "body_lines": len(method.lines),
                "score": points,
                "evidence": evidence,
                "snippet": method.lines[:90],
            }
            add_top_candidate(groups[group], row)
        for anchor in literal_anchors:
            if anchor in body and len(occurrences[anchor]) < 100:
                occurrences[anchor].append({
                    "owner": method.owner,
                    "path": method.path,
                    "declaration": method.declaration,
                })

    feature_resources = []
    wanted = set().union(*RESOURCE_NAMES.values())
    for rtype, values in sorted(resources.items()):
        for name, rid in sorted(values.items()):
            if name in wanted:
                feature_resources.append({"type": rtype, "name": name, "id": rid})
    report = {
        "report_schema_version": 1,
        "source_policy": "candidate discovery only; no automatic patch application",
        "official_patch_source": OFFICIAL_SOURCE,
        "stock_apk": args.stock_apk.name,
        "stock_apk_sha256": actual_hash,
        "smali_method_count": method_count,
        "public_resource_count": sum(len(values) for values in resources.values()),
        "feature_resources": feature_resources,
        "candidate_limit_per_group": 25,
        "groups": groups,
        "literal_occurrences": occurrences,
        "interpretation": {
            "candidate_only": True,
            "not_compatibility_proof": True,
            "not_runtime_proof": True,
            "next_step": "Review candidate methods against upstream fingerprints; port target mappings/hooks; run isolated patch application, DEX/resource validation and device regression.",
        },
    }
    json_path = args.output_dir / "youtube-feature-dex-candidates.json"
    json_path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    markdown = [
        "# YouTube 21.39.525 Feature DEX Candidate Audit",
        "",
        "Stock APK: " + args.stock_apk.name,
        "SHA-256: " + actual_hash,
        "Parsed smali methods: " + str(method_count),
        "Public resources: " + str(report["public_resource_count"]),
        "",
        "Candidate discovery only. This report does not prove patch compatibility or runtime correctness.",
        "",
        "## Target resource identifiers",
    ]
    for item in feature_resources:
        markdown.append("- " + item["type"] + " " + item["name"] + " -> " + item["id"])
    for group, candidates in groups.items():
        markdown.extend(["", "## " + group, ""])
        if not candidates:
            markdown.append("No method met the initial candidate score threshold.")
        for index, item in enumerate(candidates, 1):
            markdown.extend([
                "### Candidate " + str(index) + " (score " + str(item["score"]) + ")",
                "Owner: " + item["owner"],
                "File: " + item["path"],
                "Method: " + item["declaration"],
                "Evidence: " + ", ".join(item["evidence"]),
                "SMALI:",
                *item["snippet"],
                "",
            ])
    markdown.extend(["", "## Required follow-up", "", report["interpretation"]["next_step"], ""])
    md_path = args.output_dir / "youtube-feature-dex-candidates.md"
    md_path.write_text("\n".join(markdown), encoding="utf-8")
    print("STOCK_APK_SHA256=" + actual_hash)
    print("SMALI_METHOD_COUNT=" + str(method_count))
    print("PUBLIC_RESOURCE_COUNT=" + str(report["public_resource_count"]))
    for group, candidates in groups.items():
        print(group.upper() + "_CANDIDATE_COUNT=" + str(len(candidates)))
        for row in candidates[:5]:
            print(group.upper() + "_CANDIDATE=" + row["owner"] + "|" + row["declaration"]
                  + "|score=" + str(row["score"]))
    print("FEATURE_DEX_AUDIT_RESULT=COMPLETE_CANDIDATES_ONLY")
    print("JSON_REPORT=" + str(json_path))
    print("MARKDOWN_REPORT=" + str(md_path))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
