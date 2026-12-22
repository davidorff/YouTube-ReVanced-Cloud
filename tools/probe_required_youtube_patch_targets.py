#!/usr/bin/env python3
"""Report-only DEX fingerprint probe for required YouTube 21.39.525 patches.

This tool inspects a decoded stock APK. It does not modify the APK, infer
compatibility from version labels, or change any DEX bytecode.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

CLASS_RE = re.compile(r"^\.class\s+(.*?)\s+(L[^\s]+;)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
CONST_STRING_RE = re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s+"((?:\\.|[^"])*)"\s*$')
CONST_INT_RE = re.compile(r"^\s*const(?:/\d+|/high16)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")
RESOURCE_FIELD_RE = re.compile(r"L[^;\s]+/R\$(id|string|style);->([A-Za-z0-9_]+):I")
METHOD_REF_RE = re.compile(r"L[^;\s]+;->[A-Za-z0-9_$<>-]+\([^\s]*\)[^\s]+")

VIDEO_ADS_STRINGS = {
    "TriggerBundle doesn't have the required metadata specified by the trigger ",
    "Ping migration no associated ping bindings for activated trigger: ",
}
CAPTION_TARGET_STRING = "DISABLE_CAPTIONS_OPTION"
CAPTION_BUTTON_STRINGS = {
    "accessibility_captions_unavailable",
    "accessibility_captions_button_name",
}
HIDE_AD_RESOURCE_NAMES = {
    "fullscreen_engagement_ad_container",
    "player_overlay_timely_shelf",
    "innertube_cue_range",
    "ad_attribution",
}
HIDE_AD_PLAYER_STRINGS = {"Null id", "Null onExitActions"}
PLAYER_TIMELY_RESOURCE_CANDIDATES = {
    "player_timely_shelf_view",
    "player_timely_shelf_view_stub",
    "elevated_player_timely_shelf_view",
    "elevated_player_timely_shelf_view_stub",
    "watch_timely_shelf_view",
    "app_promo_ad_cta_overlay",
    "app_promo_ad_cta_overlay_stub",
    "modern_app_promo_ad_cta_overlay",
    "modern_app_promo_ad_cta_overlay_stub",
}


@dataclass
class Method:
    owner: str
    path: str
    flags: set[str]
    name: str
    descriptor: str
    lines: list[str]

    @property
    def body(self) -> str:
        return "\\n".join(self.lines)

    @property
    def strings(self) -> set[str]:
        values: set[str] = set()
        for line in self.lines:
            match = CONST_STRING_RE.match(line)
            if match:
                # Smali permits escaped single quotes inside double-quoted
                # strings. JSON does not, so normalize that escape before
                # decoding; otherwise the Video ads TriggerBundle anchor is
                # silently missed even though it is present in the DEX.
                raw = '"' + match.group(1).replace("\\\\'", "'") + '"'
                try:
                    values.add(json.loads(raw))
                except Exception:
                    values.add(match.group(1).replace("\\\\'", "'"))
        return values

    @property
    def instructions(self) -> list[str]:
        result: list[str] = []
        for line in self.lines:
            stripped = line.strip()
            if not stripped or stripped.startswith((".", ":", "#")):
                continue
            result.append(stripped)
        return result

    @property
    def opcodes(self) -> list[str]:
        return [line.split(None, 1)[0] for line in self.instructions]


def parse_methods(root: Path) -> list[Method]:
    methods: list[Method] = []
    for path in sorted(root.glob("smali*/**/*.smali")):
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        owner = "UNKNOWN"
        for line in lines:
            match = CLASS_RE.match(line)
            if match:
                owner = match.group(2)
                break
        i = 0
        while i < len(lines):
            match = METHOD_RE.match(lines[i])
            if not match:
                i += 1
                continue
            flags = set(match.group(1).split())
            name = match.group(2)
            descriptor = match.group(3)
            end = i + 1
            while end < len(lines) and lines[end].strip() != ".end method":
                end += 1
            methods.append(Method(
                owner=owner,
                path=str(path.relative_to(root)),
                flags=flags,
                name=name,
                descriptor=descriptor,
                lines=lines[i:min(end + 1, len(lines))]
            ))
            i = end + 1
    return methods


def load_resources(root: Path) -> tuple[dict[int, set[str]], dict[str, set[int]]]:
    by_id: dict[int, set[str]] = {}
    by_name: dict[str, set[int]] = {}
    for path in root.glob("res/values*/public.xml"):
        try:
            doc = ET.parse(path)
        except (OSError, ET.ParseError):
            continue
        for item in doc.getroot().iter("public"):
            try:
                rid = int(item.attrib.get("id", ""), 16)
            except ValueError:
                continue
            name = item.attrib.get("name", "")
            if name:
                by_id.setdefault(rid, set()).add(name)
                by_name.setdefault(name, set()).add(rid)
    return by_id, by_name


def method_resource_names(method: Method, ids: dict[int, set[str]]) -> set[str]:
    names = set(RESOURCE_FIELD_RE.findall(method.body))
    # RESOURCE_FIELD_RE returns (type, name); only the name is needed.
    result = {name for _, name in names}
    for line in method.instructions:
        match = CONST_INT_RE.match(line)
        if not match:
            continue
        try:
            result.update(ids.get(int(match.group(1), 0), set()))
        except ValueError:
            pass
    return result


def has_ordered_opcodes(method: Method, expected: list[str]) -> bool:
    actual = iter(method.opcodes)
    return all(any(opcode == wanted for opcode in actual) for wanted in expected)


def method_matches(method: Method, *, flags: set[str] | None = None,
                   return_type: str | None = None, parameters: str | None = None) -> bool:
    if flags and not flags.issubset(method.flags):
        return False
    match = re.match(r"^\((.*?)\)(.+)$", method.descriptor)
    if not match:
        return False
    if return_type is not None and match.group(2) != return_type:
        return False
    if parameters is not None and match.group(1) != parameters:
        return False
    return True


def find_candidates(methods: list[Method], ids: dict[int, set[str]],
                    names: dict[str, set[int]]) -> dict[str, list[dict]]:
    result: dict[str, list[dict]] = {
        "auto_captions_subtitle_track": [],
        "auto_captions_start_video_informer": [],
        "auto_captions_subtitle_button_controller": [],
        "hide_ads_fullscreen_engagement_container": [],
        "hide_ads_premium_offer_view": [],
        "hide_ads_litho_dialog_builder": [],
        "hide_ads_player_overlay_timely_shelf": [],
        "video_ads_load_method": [],
    }

    has_ad_attribution_id = "ad_attribution" in names
    has_fullscreen_id = "fullscreen_engagement_ad_container" in names

    for m in methods:
        refs = set(RESOURCE_FIELD_RE.findall(m.body))
        resource_names = method_resource_names(m, ids)
        strings = m.strings
        invocations = [line for line in m.instructions if line.startswith("invoke-")]
        invoke_refs = [METHOD_REF_RE.search(line).group(0) for line in invocations if METHOD_REF_RE.search(line)]

        # Disable auto captions: exact upstream subtitle-track fingerprint.
        if CAPTION_TARGET_STRING in strings and method_matches(
            m, flags={"public", "final"}, return_type="Z", parameters=""
        ):
            result["auto_captions_subtitle_track"].append(m)

        # Disable auto captions: startVideoInformerMethod uses "pc" and the
        # exact public-final-void + invoke-interface + return-void shape.
        if "pc" in strings and method_matches(
            m, flags={"public", "final"}, return_type="V"
        ) and has_ordered_opcodes(m, ["invoke-interface", "return-void"]):
            result["auto_captions_start_video_informer"].append(m)

        # Shared subtitleButtonControllerMethod resolves ResourceType.STRING IDs.
        caption_resource_strings = resource_names & CAPTION_BUTTON_STRINGS
        if CAPTION_BUTTON_STRINGS.issubset(caption_resource_strings) and method_matches(
            m, flags={"public", "final"}, return_type="V"
        ):
            desc = re.match(r"^\((.*?)\)", m.descriptor)
            params = desc.group(1) if desc else ""
            if params.startswith("L"):
                result["auto_captions_subtitle_button_controller"].append(m)

        # Hide ads: playerOverlayTimelyShelfMethod has exact signature,
        # two resource IDs and two source string anchors.
        if {"player_overlay_timely_shelf", "innertube_cue_range"}.issubset(resource_names) and            HIDE_AD_PLAYER_STRINGS.issubset(strings) and method_matches(
            m, flags={"public", "final"}, return_type="V",
            parameters="Ljava/lang/Object;"
        ):
            result["hide_ads_player_overlay_timely_shelf"].append(m)

        # Hide ads: getPremiumViewMethodMatch exact owner/name/descriptor and opcodes.
        if m.owner == "Lcom/google/android/apps/youtube/app/red/presenter/CompactYpcOfferModuleView;" and            m.name == "onMeasure" and method_matches(
            m, flags={"protected", "final"}, return_type="V", parameters="II"
        ) and has_ordered_opcodes(
            m, ["add-int/2addr", "add-int/2addr", "invoke-virtual", "return-void"]
        ):
            result["hide_ads_premium_offer_view"].append(m)

        # Hide ads: lithoDialogBuilderMethodMatch. Verify show() and resource style.
        style_refs = {name for kind, name in refs if kind == "style"}
        if method_matches(m, flags={"public", "final"}, return_type="V") and            m.descriptor.startswith("([BL") and            any("->show(" in ref for ref in invoke_refs) and            "SlidingDialogAnimation" in style_refs:
            result["hide_ads_litho_dialog_builder"].append(m)

        # Hide ads: fullScreenEngagementAdContainerMethodMatch. The ordered
        # call shape is checked along with the exact container resource.
        add_calls = [ref for ref in invoke_refs if "->add(Ljava/lang/Object;)Z" in ref]
        size_calls = [ref for ref in invoke_refs if "->size()I" in ref]
        if has_fullscreen_id and "fullscreen_engagement_ad_container" in resource_names and            method_matches(m, flags={"public", "final"}, return_type="V", parameters="") and            "iget-boolean" in m.opcodes and len(add_calls) >= 2 and len(size_calls) >= 1 and            has_ordered_opcodes(m, ["iget-boolean", "invoke-virtual", "invoke-virtual", "invoke-virtual"]):
            result["hide_ads_fullscreen_engagement_container"].append(m)

        # Video ads: both exact upstream source strings must be present in a
        # single method (the patcher uses the first method satisfying both).
        if VIDEO_ADS_STRINGS.issubset(strings):
            result["video_ads_load_method"].append(m)

    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--decoded-root", type=Path, required=True)
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument("--output-markdown", type=Path, required=True)
    args = parser.parse_args()

    if not args.decoded_root.is_dir() or not list(args.decoded_root.glob("smali*/**/*.smali")):
        raise SystemExit("Decoded APK directory missing or contains no smali files.")

    methods = parse_methods(args.decoded_root)
    ids, names = load_resources(args.decoded_root)
    candidates = find_candidates(methods, ids, names)

    required = {
        "auto_captions_subtitle_track": "exact substring + public final boolean()",
        "auto_captions_start_video_informer": "string pc + public final void + invoke-interface + return-void",
        "auto_captions_subtitle_button_controller": "both caption string IDs + public final void(Object)",
        "hide_ads_fullscreen_engagement_container": "fullscreen resource + add/add/size and iget-boolean method shape",
        "hide_ads_premium_offer_view": "exact CompactYpcOfferModuleView.onMeasure(II)V",
        "hide_ads_litho_dialog_builder": "public final void([B,L...) with show() and SlidingDialogAnimation style",
        "hide_ads_player_overlay_timely_shelf": "exact player overlay method signature/resources/strings",
        "video_ads_load_method": "both exact Video ads source strings in one method",
    }

    status = {}
    for key, description in required.items():
        rows = candidates[key]
        upstream_first_match = key == "auto_captions_start_video_informer"
        status[key] = {
            "count": len(rows),
            "pass": (len(rows) >= 1) if upstream_first_match else (len(rows) == 1),
            "selection": "first matching method, matching upstream getFirstMethodDeclaratively behavior" if upstream_first_match else "exactly one candidate",
            "selected_match": ({
                "owner": rows[0].owner,
                "name": rows[0].name,
                "descriptor": rows[0].descriptor,
                "path": rows[0].path,
            } if upstream_first_match and rows else None),
            "fingerprint": description,
            "matches": [
                {
                    "owner": method.owner,
                    "name": method.name,
                    "descriptor": method.descriptor,
                    "flags": sorted(method.flags),
                    "path": method.path,
                    "string_anchors": sorted(method.strings & (
                        {CAPTION_TARGET_STRING, "pc"} |
                        CAPTION_BUTTON_STRINGS | VIDEO_ADS_STRINGS |
                        HIDE_AD_PLAYER_STRINGS
                    )),
                    "resource_anchors": sorted(method_resource_names(method, ids) & HIDE_AD_RESOURCE_NAMES),
                } for method in rows
            ],
        }

    video_ads_anchor_methods = {
        literal: [
            {
                "owner": method.owner,
                "name": method.name,
                "descriptor": method.descriptor,
                "flags": sorted(method.flags),
                "path": method.path,
            }
            for method in methods if literal in method.strings
        ]
        for literal in sorted(VIDEO_ADS_STRINGS)
    }
    caption_informer_candidates = [
        {
            "owner": method.owner,
            "name": method.name,
            "descriptor": method.descriptor,
            "flags": sorted(method.flags),
            "path": method.path,
            "string_anchors": sorted(method.strings & {"pc"}),
            "opcodes": method.opcodes[:24],
            "body": method.lines[:180],
        }
        for method in candidates["auto_captions_start_video_informer"]
    ]

    # The pinned Video ads fingerprint has two string anchors. On a new target,
    # report each remaining anchor method and trace direct callers; never assume
    # that a method merely containing an error string is the ad-loader hook.
    def invoke_refs(method: Method) -> list[str]:
        return [
            match.group(0)
            for line in method.instructions
            if line.startswith("invoke-")
            for match in [METHOD_REF_RE.search(line)]
            if match
        ]

    video_ads_call_targets = sorted({
        f"{method.owner}->{method.name}{method.descriptor}"
        for rows in video_ads_anchor_methods.values()
        for method in methods
        if any(literal in method.strings for literal in VIDEO_ADS_STRINGS)
    })
    # Build an explicit lookup from each literal-bearing method to its callers.
    literal_method_lookup = {
        f"{method.owner}->{method.name}{method.descriptor}": method
        for method in methods
        if method.strings & VIDEO_ADS_STRINGS
    }
    video_ads_candidate_bodies = []
    for target_ref, method in literal_method_lookup.items():
        callers = []
        for caller in methods:
            for line_index, line in enumerate(caller.lines):
                if target_ref in line and "invoke-" in line:
                    callers.append({
                        "owner": caller.owner,
                        "name": caller.name,
                        "descriptor": caller.descriptor,
                        "flags": sorted(caller.flags),
                        "path": caller.path,
                        "line": line_index,
                        "invoke": line.strip(),
                        "context": caller.lines[max(0, line_index - 5):min(len(caller.lines), line_index + 7)],
                    })
        video_ads_candidate_bodies.append({
            "owner": method.owner,
            "name": method.name,
            "descriptor": method.descriptor,
            "flags": sorted(method.flags),
            "path": method.path,
            "strings": sorted(method.strings & VIDEO_ADS_STRINGS),
            "body": method.lines[:260],
            "direct_callers": callers[:100],
        })

    # Find dialog-producing methods that could replace the old fullscreen
    # AdsDialog fingerprint. This is discovery only; candidates need source review.
    player_timely_resource_methods = []
    for method in methods:
        matched = sorted(method_resource_names(method, ids) & PLAYER_TIMELY_RESOURCE_CANDIDATES)
        if matched:
            player_timely_resource_methods.append({
                "owner": method.owner,
                "name": method.name,
                "descriptor": method.descriptor,
                "flags": sorted(method.flags),
                "path": method.path,
                "resources": matched,
                "body": method.lines[:220],
            })

    player_timely_layouts = []
    for layout_path in sorted(args.decoded_root.glob("res/layout*/*.xml")):
        try:
            layout_text = layout_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        matched = sorted(
            name for name in PLAYER_TIMELY_RESOURCE_CANDIDATES
            if re.search(r"@(?:\\+)?id/" + re.escape(name) + r"(?=[\\s\"/>])", layout_text)
        )
        if matched:
            player_timely_layouts.append({
                "path": layout_path.relative_to(args.decoded_root).as_posix(),
                "resources": matched,
                "lines": [
                    line.strip() for line in layout_text.splitlines()
                    if any(name in line for name in matched)
                ][:100],
            })

    fullscreen_dialog_candidates = []
    for method in methods:
        refs = invoke_refs(method)
        if method.descriptor.startswith("([BL") and any("->show()V" in ref for ref in refs):
            resource_names_for_method = sorted(
                name for name in method_resource_names(method, ids)
                if re.search(r"(dialog|animation|ad|fullscreen|webview)", name, re.IGNORECASE)
            )
            fullscreen_dialog_candidates.append({
                "owner": method.owner,
                "name": method.name,
                "descriptor": method.descriptor,
                "flags": sorted(method.flags),
                "path": method.path,
                "resource_names": resource_names_for_method,
                "show_calls": [ref for ref in refs if "->show()V" in ref],
                "body": method.lines[:220],
            })

    report = {
        "schema_version": 2,
        "global_anchors": {
            "video_ads_literal_methods": {
                literal: len(matches) for literal, matches in video_ads_anchor_methods.items()
            },
            "video_ads_literal_method_details": video_ads_anchor_methods,
            "auto_captions_start_video_informer_details": caption_informer_candidates,
            "video_ads_candidate_methods_and_direct_callers": video_ads_candidate_bodies,
            "fullscreen_dialog_method_candidates": fullscreen_dialog_candidates,
            "player_timely_resource_methods": player_timely_resource_methods,
            "player_timely_layouts": player_timely_layouts,
        },
        "target": {
            "youtube_version": "21.39.525",
            "version_code": "1561299928",
            "package": "com.google.android.youtube",
        },
        "decoded_method_count": len(methods),
        "resource_name_count": len(names),
        "resources_present": {
            name: name in names for name in sorted(HIDE_AD_RESOURCE_NAMES | CAPTION_BUTTON_STRINGS)
        },
        "related_ad_resource_names": sorted(
            name for name in names
            if re.search(r"(ad|player|overlay|shelf|timely|cue|promotion|premium)", name, re.IGNORECASE)
        ),
        "fingerprints": status,
        "summary": {
            "required_fingerprints": len(required),
            "unique_fingerprints": sum(1 for value in status.values() if value["pass"]),
            "all_unique": all(value["pass"] for value in status.values()),
            "note": "DEX evidence is a preflight only. The official ReVanced CLI must still apply each patch, and final patched DEX/resources plus device behavior must be checked.",
        },
    }
    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_markdown.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    lines = [
        "# YouTube 21.39.525 required patch target probe",
        "",
        f"Decoded methods: {len(methods)}",
        f"Resource names: {len(names)}",
        "",
        f"**Unique fingerprint matches: {report['summary']['unique_fingerprints']}/{len(required)}**",
        "",
        "| Fingerprint | Candidate count | Result |",
        "|---|---:|---|",
    ]
    for key, value in status.items():
        lines.append(f"| `{key}` | {value['count']} | {'UNIQUE' if value['pass'] else 'REVIEW'} |")
    for key, value in status.items():
        lines += ["", f"## {key}", "", value["fingerprint"]]
        for match in value["matches"]:
            lines.append(
                f"- `{match['owner']}->{match['name']}{match['descriptor']}` "
                f"flags={','.join(match['flags'])}; file=`{match['path']}`"
            )
    lines += ["", "## Candidate call-graph review", ""]
    for candidate in video_ads_candidate_bodies:
        lines.append(
            f"### Video Ads literal method `{candidate['owner']}->{candidate['name']}{candidate['descriptor']}`"
        )
        lines.append(f"Strings: {candidate['strings']}")
        lines.append(f"Direct callers: {len(candidate['direct_callers'])}")
        for caller in candidate["direct_callers"][:30]:
            lines.append(
                f"- `{caller['owner']}->{caller['name']}{caller['descriptor']}` "
                f"at smali line {caller['line']}: {caller['invoke']}"
            )
    lines.append(f"Fullscreen dialog shape candidates: {len(fullscreen_dialog_candidates)}")
    for candidate in fullscreen_dialog_candidates[:50]:
        lines.append(
            f"- `{candidate['owner']}->{candidate['name']}{candidate['descriptor']}` "
            f"resources={candidate['resource_names']} file=`{candidate['path']}`"
        )
    lines += ["", "## New player-timely resource candidates", ""]
    lines.append(f"Methods referencing new player-timely resources: {len(player_timely_resource_methods)}")
    for method in player_timely_resource_methods[:100]:
        lines.append(
            f"- `{method['owner']}->{method['name']}{method['descriptor']}` "
            f"resources={method['resources']} file=`{method['path']}`"
        )
    lines.append(f"Layouts referencing new player-timely/ad-CTA resources: {len(player_timely_layouts)}")
    for layout in player_timely_layouts:
        lines.append(f"- `{layout['path']}` resources={layout['resources']}")
        lines.extend(f"  {line}" for line in layout["lines"][:20])
    lines += [
        "",
        "## Resource presence",
        "",
    ]
    for name, present in report["resources_present"].items():
        lines.append(f"- `{name}`: {'PRESENT' if present else 'ABSENT'}")
    lines += [
        "",
        "DEX preflight is not proof that ReVanced patches apply or that runtime behavior works.",
        "",
    ]
    args.output_markdown.write_text("\n".join(lines), encoding="utf-8")
    print("PROBE_JSON=" + str(args.output_json))
    print("PROBE_MARKDOWN=" + str(args.output_markdown))
    print("FINGERPRINT_MATCHES=" + str(report["summary"]["unique_fingerprints"]) + "/" + str(len(required)))
    print("ALL_UNIQUE=" + str(report["summary"]["all_unique"]))
    # Do not fail yet: ambiguous/missing candidates need an evidence report for review.
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
