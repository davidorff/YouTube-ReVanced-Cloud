#!/usr/bin/env python3
"""Generate evidence-oriented DEX/resource candidate reports for pinned YouTube APKs.

This tool only identifies candidate methods. It never edits APKs, generates patch
fingerprints, or declares a patch compatible. Every candidate must be reviewed,
ported, independently applied, and runtime-validated.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable
import xml.etree.ElementTree as ET

EXPECTED_STOCK_SHA256 = "6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"

FLAG_LITERALS = {
    45379021: "swiping_up_gesture",
    45411330: "disable_fast_forward_legacy",
    45691569: "fullscreen_large_seekbar",
    45719140: "server_side_max_playback_speed",
}

RESOURCE_NAMES = {
    "playback_speed": [
        "menu_item_playback_speed",
        "varispeed_unavailable_message",
    ],
    "video_quality": [
        "video_quality_quick_menu_advanced_menu_description",
        "video_quality_bottom_sheet_list_fragment_title",
        "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT",
        "currentVideoFormat",
    ],
    "seekbar": [
        "inline_time_bar_played_not_highlighted_color",
        "inline_time_bar_colorized_bar_played_color_dark",
        "reel_time_bar_played_color",
        "inline_time_bar_live_seekable_range",
        "ytStaticBrandRed",
        "yt_youtube_magenta",
    ],
}

@dataclass
class Method:
    owner: str
    path: str
    declaration: str
    flags: str
    name: str
    descriptor: str
    body: list[str]

    @property
    def body_text(self) -> str:
        return "\n".join(self.body)

    def short(self) -> dict:
        return {
            "owner": self.owner,
            "path": self.path,
            "declaration": self.declaration,
            "flags": self.flags,
            "name": self.name,
            "descriptor": self.descriptor,
            "body_lines": len(self.body),
        }


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk next((class_re.match(x) for x in lines if x.startswith(".class ") and class_re.match(x)), None)
        owner = owner_match.group(1) if owner_match else "UNKNOWN"
        i = 0
        rel = str(path.relative_to(root))
        while i < len(lines):
            m = method_re.match(lines[i])
            if not m:
                i += 1
                continue
            start = i
            # Walk forward once to the end marker. Avoid rescanning the rest of a
            # large obfuscated class for every method (quadratic behavior).
            end = start + 1
            while end < len(lines) and lines[end] != ".end method":
                end += 1
            if end >= len(lines):
                # Malformed/truncated method: preserve a bounded diagnostic slice.
                end = min(len(lines) - 1, start + 120)
            body = lines[start:end + 1]
            yield Method(owner, rel, lines[start], m.group(1), m.group(2), m.group(3), body)
            i = end + 1


def parse_public_resources(decoded_root: Path) -> dict[str, dict[str, str]]:
    result: dict[str, dict[str, str]] = {}
    for file in decoded_root.glob("res/values*/public.xml"):
        try:
            tree = ET.parse(file)
        except (ET.ParseError, OSError):
            continue
        for node in tree.getroot():
            if node.tag != "public":
                continue
            rtype, name, rid = node.get("type"), node.get("name"), node.get("id")
            if rtype and name and rid:
                result.setdefault(rtype, {})[name] = rid.lower()
    return result


def score_playback(m: Method) -> tuple[int, list[str]]:
    t = m.body_text
    reasons: list[str] = []
    checks = [
        ("menu_item_playback_speed", "menu_item_playback_speed"),
        ("DecimalFormat", "Ljava/text/DecimalFormat;"),
        ("0.0# format string", '"0.0#"'),
        ("speed limiter method marker", '"setPlaybackRate"'),
        ("float lower bound 0.25", "0x3e800000"),
        ("float lower bound 0.25 (high16)", "0x3e80"),
        ("float upper bound 4.0", "0x40800000"),
        ("float upper bound 4.0 (high16)", "0x4080"),
        ("float-array field", "[F"),
        ("speed feature flag literal", hex(45719140)),
    ]
    for needle, label in checks:
        if needle in t:
            reasons.append(label)
    if "size()I" in t or "->size()I" in t:
        reasons.append("collection size call")
    if "new-array" in t:
        reasons.append("new-array opcode")
    return len(reasons), reasons


def score_quality(m: Method) -> tuple[int, list[str]]:
    t = m.body_text
    reasons: list[str] = []
    checks = [
        ("VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT", "bottom-sheet fragment marker"),
        ("currentVideoFormat=", "current video format toString marker"),
        ("video_quality_quick_menu_advanced_menu_description", "advanced quality description resource"),
        ("video_quality_bottom_sheet_list_fragment_title", "quality bottom sheet title resource"),
        ("DefaultOverflowOverlay", "overflow overlay class reference"),
        ("onItemClick", "quality list item click callback"),
    ]
    for needle, label in checks:
        if needle in t:
            reasons.append(label)
    if "AdapterView;->getItemAtPosition" in t or "AdapterView;->getItemIdAtPosition" in t:
        reasons.append("adapter item selection")
    return len(reasons), reasons


def score_seekbar(m: Method) -> tuple[int, list[str]]:
    t = m.body_text
    reasons: list[str] = []
    for value, label in FLAG_LITERALS.items():
        if hex(value) in t:
            reasons.append(f"feature flag {label} ({value})")
    checks = [
        ("onTouchEvent", "touch event method"),
        ("Landroid/view/MotionEvent;", "MotionEvent parameter"),
        ("Landroid/graphics/Point;", "Point allocation/reference"),
        ("Lj$/util/Optional;", "desugared Optional reference"),
        ("67108864", "slide-to-seek literal"),
        (hex(67108864), "slide-to-seek hexadecimal literal"),
        ("NextGenWatchLayout", "next-generation watch layout reference"),
        ("onBoundsChange", "Litho drawable bounds callback"),
    ]
    for needle, label in checks:
        if needle in t:
            reasons.append(label)
    if "Landroid/widget/ProgressBar;->setMax" in t:
        reasons.append("watch-history progress bar")
    return len(reasons), reasons


def score_theme(m: Method) -> tuple[int, list[str]]:
    t = m.body_text
    reasons = []
    checks = [
        ("onBoundsChange", "Litho onBoundsChange"),
        ("Landroid/graphics/Path;", "Path field"),
        ("Landroid/graphics/Paint;", "Paint field"),
        ("Landroid/graphics/Paint;->setColor(I)V", "Paint.setColor call"),
        ("yt_youtube_magenta", "YouTube magenta resource reference"),
        ("setAnimation", "Lottie animation method"),
        ("reel_time_bar_played_color", "Shorts seekbar color resource reference"),
        ("inline_time_bar_played_not_highlighted_color", "player seekbar color resource reference"),
    ]
    for needle, label in checks:
        if needle in t:
            reasons.append(label)
    if "Landroid/graphics/LinearGradient;" in m.descriptor or "Landroid/graphics/LinearGradient;" in t:
        reasons.append("LinearGradient API")
    return len(reasons), reasons


def resource_summary(resources: dict[str, dict[str, str]]) -> dict:
    wanted = {name for names in RESOURCE_NAMES.values() for name in names}
    found = []
    for rtype, items in sorted(resources.items()):
        for name, rid in sorted(items.items()):
            if name in wanted:
                found.append({"type": rtype, "name": name, "id": rid})
    return {"public_resource_count": sum(len(v) for v in resources.values()), "feature_resources": found}
    checks = [
        ("onBoundsChange", "Litho onBoundsChange"),
        ("Landroid/graphics/Path;", "Path field"),
        ("Landroid/graphics/Paint;", "Paint field"),
        ("Landroid/graphics/Paint;->setColor(I)V", "Paint.setColor call"),
        ("yt_youtube_magenta", "YouTube magenta resource reference"),
        ("setAnimation", "Lottie animation method"),
        ("reel_time_bar_played_color", "Shorts seekbar color resource reference"),
        ("inline_time_bar_played_not_highlighted_color", "player seekbar color resource reference"),
    ]
    for needle, label in checks:
        if needle in t:
            reasons.append(label)
    if "Landroid/graphics/LinearGradient;" in m.descriptor or "Landroid/graphics/LinearGradient;" in t:
        reasons.append("LinearGradient API")
    return len(reasons), reasons


def resource_summary(resources: dict[str, dict[str, str]]) -> dict:
    wanted = {name for names in RESOURCE_NAMES.values() for name in names}
    found = []
    for rtype, items in sorted(resources.items()):
        for name, rid in sorted(items.items()):
            if name in wanted:
                found.append({"type": rtype, "name": name, "id": rid})
    return {"public_resource_count": sum(len(v) for v in resources.values()), "feature_resources": found}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--decoded-root", type=Path, required=True)
    ap.add_argument("--stock-apk", type=Path, required=True)
    ap.add_argument("--output-dir", type=Path, required=True)
    ap.add_argument("--expected-stock-sha256", default=EXPECTED_STOCK_SHA256)
    args = ap.parse_args()
    if not args.decoded_root.is_dir():
        raise SystemExit(f"Decoded APK directory not found: {args.decoded_root}")
    if not args.stock_apk.is_file():
        raise SystemExit(f"Stock APK not found: {args.stock_apk}")
    args.output_dir.mkdir(parents=True, exist_ok=True)

    actual_stock_sha256 = sha256(args.stock_apk)
    if args.expected_stock_sha256 and actual_stock_sha256.lower() != args.expected_stock_sha256.lower():
        raise SystemExit(
            "Stock APK SHA-256 mismatch: "
            f"expected {args.expected_stock_sha256.lower()}, got {actual_stock_sha256.lower()}"
        )

    resources = parse_public_resources(args.decoded_root)
    resource_ids = {
        name: rid
        for group_names in RESOURCE_NAMES.values()
        for name in group_names
        for items in resources.values()
        if (rid := items.get(name))
    }
    score_functions = {
        "playback_speed": (score_playback, 2),
        "video_quality": (score_quality, 1),
        "seekbar": (score_seekbar, 2),
        "theme_and_seekbar_color": (score_theme, 2),
    }
    groups: dict[str, list[dict]] = {name: [] for name in score_functions}
    candidate_limit = 25
    string_literals = {
        "menu_item_playback_speed": [],
        "varispeed_unavailable_message": [],
        "currentVideoFormat=": [],
        "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT": [],
        "video_quality_quick_menu_advanced_menu_description": [],
        "video_quality_bottom_sheet_list_fragment_title": [],
        "inline_time_bar_played_not_highlighted_color": [],
        "reel_time_bar_played_color": [],
        "yt_youtube_magenta": [],
    }
    method_count = 0
    # Stream methods one at a time: the full YouTube DEX is large. Keep only
    # high-scoring candidates and literal-reference locations in memory.
    for method in parse_methods(args.decoded_root):
        method_count += 1
        body_text = method.body_text
        resource_hits = [name for name, rid in resource_ids.items() if rid in body_text]
        for group_name, (score_fn, minimum) in score_functions.items():
            score, reasons = score_fn(method)
            if group_name in ("video_quality", "theme_and_seekbar_color") and resource_hits:
                reasons.extend(f"resource ID reference: {name}" for name in resource_hits)
                score += len(resource_hits)
            if score >= minimum:
                row = method.short()
                row["score"] = score
                row["reasons"] = reasons
                row["snippet"] = method.body[:90]
                candidates = groups[group_name]
                candidates.append(row)
                candidates.sort(key=lambda x: (-x["score"], x["path"], x["declaration"]))
                if len(candidates) > candidate_limit:
                    candidates.pop()
        for needle in string_literals:
            if needle in body_text and len(string_literals[needle]) < 100:
                string_literals[needle].append({"owner": method.owner, "path": method.path, "declaration": method.declaration})

    report = {
        "report_schema_version": 1,
        "source_policy": "candidate discovery only; no automatic patch application",
        "official_patch_source": "jleider/revanced-patches@5590017e457db37e5eddd69c8f8efc465da87155",
        "stock_apk": str(args.stock_apk.name),
        "stock_apk_sha256": actual_stock_sha256,
        "decoded_root": str(args.decoded_root.name),
        "small_method_count": method_count,
        "resource_summary": resource_summary(resources),
        "groups": groups,
        "string_literal_occurrences": string_literals,
        "literal_ids": {str(k): {"name": v, "hex": hex(k)} for k, v in FLAG_LITERALS.items()},
        "interpretation": {
            "candidate_only": True,
            "candidate_limit_per_group": candidate_limit,
            "string_occurrence_limit_per_anchor": 100,
            "not_compatibility_proof": True,
            "not_runtime_proof": True,
            "next_step": "Review the top candidates against the pinned upstream fingerprints, port target-specific mappings/hooks, then run isolated patch application and real-device regression tests.",
        },
    }
    json_path = args.output_dir / "youtube-feature-dex-candidates.json"
    json_path.write_text(json.dumps(report, indent=2, ensure_ascii