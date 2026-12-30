#!/usr/bin/env python3
"""Read-only DEX/resource evidence probe for QUIC and Video settings on YouTube 21.39.525."""
from __future__ import annotations
import argparse
import json
import re
import sys
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

EXPECTED_STOCK_SHA256 = "6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"
CLASS_RE = re.compile(r"^\.class\s+.*?\s+(L[^\s]+;)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
RESOURCE_RE = re.compile(r"L[^;\s]+/R\$(?:id|string|layout|array|drawable);->([A-Za-z0-9_]+):I")
CONST_RE = re.compile(r"^\s*const(?:/\w+)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")
QUIC_REF_RE = re.compile(r"(L[^;\s]+;)->enableQuic\(Z\)(L[^;\s]+;)")
HDR_REF = "Landroid/view/Display$HdrCapabilities;->getSupportedHdrTypes()[I"
RESOURCE_GROUPS = {
    "video_quality": {"video_quality_quick_menu_advanced_menu_description", "video_quality_bottom_sheet_list_fragment_title"},
    "playback_speed": {"menu_item_playback_speed", "varispeed_unavailable_message"},
}
CODEC_TERMS = ("video/avc", "video/x-vnd.on2.vp9", "video/hevc", "vp9", "avc", "h264", "hdr", "getSupportedHdrTypes", "isFeatureSupported")
LOWER_CODEC_TERMS = tuple(term.lower() for term in CODEC_TERMS)

DEEP_INSPECT_OWNERS = {
    "Lorg/chromium/net/CronetEngine$Builder;",
    "Lorg/chromium/net/ExperimentalCronetEngine$Builder;",
    "Ldwg;", "Lakkz;", "Lqjf;", "Lqjo;", "Lqie;", "Lqiz;",
    "Lqjm;", "Lqjp;", "Lqiy;", "Lqiv;", "Laoga;", "Laqkg;",
    "Lnun;", "Laoih;", "Laotl;", "Laepw;", "Lanpl;", "Lcvf;", "Lczp;",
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
    def body(self): return "\n".join(self.lines)
    @property
    def instructions(self):
        return [x.strip() for x in self.lines if x.strip() and not x.lstrip().startswith((".", ":", "#"))]
    @property
    def declaration(self): return self.name + self.descriptor

def parse_methods(root: Path) -> list[Method]:
    out = []
    for path in sorted(root.glob("smali*/**/*.smali")):
        try: lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError: continue
        owner = "UNKNOWN"
        for line in lines:
            m = CLASS_RE.match(line)
            if m: owner = m.group(1); break
        i = 0
        while i < len(lines):
            m = METHOD_RE.match(lines[i])
            if not m: i += 1; continue
            end = i + 1
            while end < len(lines) and lines[end].strip() != ".end method": end += 1
            out.append(Method(owner, str(path.relative_to(root)), set(m.group(1).split()), m.group(2), m.group(3), lines[i:min(end+1, len(lines))]))
            i = end + 1
    return out

def read_resources(root: Path):
    by_name, by_id = {}, {}
    for path in root.glob("res/values*/public.xml"):
        try: doc = ET.parse(path)
        except (OSError, ET.ParseError): continue
        for item in doc.getroot().iter("public"):
            name = item.attrib.get("name")
            try: rid = int(item.attrib.get("id", ""), 16)
            except ValueError: continue
            if name:
                by_name.setdefault(name, set()).add(rid)
                by_id.setdefault(rid, set()).add(name)
    return by_name, by_id

def resource_names(method, body, instructions, ids_to_names):
    # Resource field references are captured directly from smali. Numeric const
    # IDs are resolved through public.xml. Avoid scanning every resource name
    # against every line of every DEX method (an O(methods * resources) trap).
    names = {m.group(1) for m in RESOURCE_RE.finditer(body)}
    for line in instructions:
        m = CONST_RE.match(line)
        if m:
            try: names.update(ids_to_names.get(int(m.group(1), 0), set()))
            except ValueError: pass
    return names

def record(method, evidence=None, limit=18):
    return {"owner": method.owner, "path": method.path, "declaration": method.declaration,
            "flags": sorted(method.flags), "evidence": evidence or [], "snippet": method.instructions[:limit]}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--decoded-root", required=True, type=Path)
    ap.add_argument("--output-json", required=True, type=Path)
    ap.add_argument("--output-markdown", required=True, type=Path)
    args = ap.parse_args()
    root = args.decoded_root.resolve()
    if not root.is_dir() or not any(root.glob("smali*")):
        print("ERROR: decoded root has no smali directories", file=sys.stderr); return 2
    methods = parse_methods(root)
    name_to_ids, ids_to_names = read_resources(root)
    if not methods:
        print("ERROR: no DEX methods parsed", file=sys.stderr); return 2

    suffixes = ("CronetEngine$Builder", "ExperimentalCronetEngine$Builder")
    quic = {name: {"definitions": [], "call_sites": []} for name in suffixes}
    hdr_calls, codec_rows, quality_rows, speed_rows = [], [], [], []
    for method in methods:
        # Materialize the method body and instruction list once. The stock APK
        # contains hundreds of thousands of methods; rebuilding these properties
        # for every feature-family test multiplies memory traffic substantially.
        instructions = method.instructions
        body = method.body
        body_lower = body.lower()
        for suffix in suffixes:
            if method.owner.endswith("/" + suffix + ";") and method.name == "enableQuic" and method.descriptor.startswith("(Z)L"):
                quic[suffix]["definitions"].append(record(method, ["enableQuic(boolean) returning Builder"]))
        for instruction in instructions:
            q = QUIC_REF_RE.search(instruction)
            if q:
                for suffix in suffixes:
                    if q.group(1).endswith("/" + suffix + ";"):
                        quic[suffix]["call_sites"].append({"caller_owner": method.owner, "caller": method.declaration, "target": q.group(0), "instruction": instruction})
            if HDR_REF in instruction:
                hdr_calls.append({"caller_owner": method.owner, "caller": method.declaration, "instruction": instruction})

        terms = [CODEC_TERMS[i] for i, term in enumerate(LOWER_CODEC_TERMS) if term in body_lower]
        if terms: codec_rows.append(record(method, terms))

        flags, desc = method.flags, method.descriptor
        se = []
        if ({"public", "static"}.issubset(flags) and desc.startswith("(L") and desc.split(")", 1)[-1].startswith("[L")
            and "->size()I" in body and "Ljava/text/DecimalFormat;" in body and '"0.0#"' in body and "new-array" in body and "[F" in body):
            se.append("speedArrayGenerator: DecimalFormat, size(), float array")
        if ({"public", "final"}.issubset(flags) and desc.startswith("(F") and desc.endswith(")V")
            and '"setPlaybackRate"' in body and "0x3e800000" in body and "0x40800000" in body):
            se.append("speedLimiter: setPlaybackRate and 0.25/4.0 limits")
        if "menu_item_playback_speed" in body and re.search(r"\(\[L[^)]*;I\)V", desc):
            se.append("old playback speed menu resource")
        if desc == "()Z" and ("45719140" in body or hex(45719140) in body):
            se.append("server-side maximum playback speed flag 45719140")
        if se: speed_rows.append(record(method, se))

        rn = resource_names(method, body, instructions, ids_to_names)
        qe = []
        if method.name == "toString" and desc == "()Ljava/lang/String;" and "currentVideoFormat=" in body:
            qe.append("currentVideoFormatToStringMethod")
        if "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT" in body and desc.endswith(")V"):
            qe.append("videoQualityItemOnClickParentMethod")
        if "video_quality_quick_menu_advanced_menu_description" in rn: qe.append("advanced quality menu resource")
        if "video_quality_bottom_sheet_list_fragment_title" in rn: qe.append("quality bottom-sheet title resource")
        if "onItemClick" in body and "AdapterView" in body: qe.append("AdapterView item click candidate")
        if qe: quality_rows.append(record(method, qe))

    resources = {group: {n: sorted(name_to_ids.get(n, set())) for n in sorted(names)} for group, names in RESOURCE_GROUPS.items()}

    # Include complete method bodies for a small, audited set of DEX owner classes.
    # This is read-only evidence used to port exact fingerprints and distinguish
    # bridge methods from concrete implementations without broad string heuristics.
    deep_inspection = {}
    for method in methods:
        if method.owner in DEEP_INSPECT_OWNERS:
            deep_inspection.setdefault(method.owner, []).append({
                "path": method.path,
                "declaration": method.declaration,
                "flags": sorted(method.flags),
                "line_count": len(method.lines),
                "body": method.lines[:180],
            })
    for owner in deep_inspection:
        deep_inspection[owner].sort(key=lambda row: (row["declaration"], row["path"]))
    report = {
        "target": {"youtube_version": "21.39.525", "stock_sha256_expected": EXPECTED_STOCK_SHA256,
                   "decoded_root": str(root), "method_count": len(methods), "resource_groups": resources},
        "quic": {k: {"definition_count": len(v["definitions"]), "definitions": v["definitions"],
                     "call_site_count": len(v["call_sites"]), "call_sites": v["call_sites"]} for k, v in quic.items()},
        "hdr": {"get_supported_hdr_types_call_site_count": len(hdr_calls), "call_sites": hdr_calls},
        "deep_inspection": deep_inspection,
        "video_quality_candidate_count": len(quality_rows), "video_quality_candidates": quality_rows[:80],
        "playback_speed_candidate_count": len(speed_rows), "playback_speed_candidates": speed_rows[:80],
        "codec_candidate_count": len(codec_rows), "codec_candidates": codec_rows[:120],
        "interpretation": {
            "quic": "Require one safe definition for each Cronet Builder and review all invocation sites before injection.",
            "video_quality": "Candidate anchors are not compatibility proof; each feature needs an isolated exact-stock patch probe and final DEX/resource checks.",
            "playback_speed": "Candidate anchors do not prove VideoIdPatch dependencies or playback speed patch compatibility.",
            "codec": "Map HDR and VP9 candidates to exact owners/call paths before replacing instructions.",
            "runtime": "Read-only stock APK analysis only; no patch, install, or runtime test was performed."
        }
    }
    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_markdown.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(report, indent=2), encoding="utf-8")
    md = ["# YouTube 21.39.525 — v10004 QUIC / Video DEX probe", "",
          f"- Methods scanned: {len(methods)}", f"- HDR getter call sites: {len(hdr_calls)}",
          f"- Video quality candidates: {len(quality_rows)}", f"- Playback speed candidates: {len(speed_rows)}",
          f"- Codec candidates: {len(codec_rows)}", "", "## QUIC builders"]
    for suffix, row in report["quic"].items():
        md.extend([f"### {suffix}", f"- Definitions: {row['definition_count']}", f"- Call sites: {row['call_site_count']}"])
        for item in row["definitions"]: md.append("- Definition: " + item["owner"] + "->" + item["declaration"])
        for item in row["call_sites"][:40]: md.append("- Call: " + item["caller_owner"] + "->" + item["caller"] + " -> " + item["target"])
    md.extend(["", "## Selected class method details"])
    for owner, rows in deep_inspection.items():
        md.extend(["", "### " + owner])
        for row in rows:
            md.append("- " + row["declaration"] + " [" + ", ".join(row["flags"]) + "] " + row["path"])
            md.extend(["  " + line for line in row["body"][:80]])
    md.extend(["", "## Quality resources"])
    for group, values in resources.items():
        md.append("### " + group)
        for name, ids in values.items(): md.append("- " + name + ": " + (", ".join(hex(x) for x in ids) if ids else "NOT FOUND"))
    md.extend(["", "## HDR getter call sites"])
    for x in hdr_calls[:100]: md.append("- " + x["caller_owner"] + "->" + x["caller"] + ": " + x["instruction"])
    for label, rows in (("Video quality", quality_rows), ("Playback speed", speed_rows), ("Codec", codec_rows)):
        md.extend(["", "## " + label + " candidates"])
        for x in rows[:120]: md.append("- " + x["owner"] + "->" + x["declaration"] + " — " + ", ".join(x["evidence"]))
    md.extend(["", "## Interpretation", "- Candidate inventory only, not patch-compatibility proof.",
               "- Do not force-add compatibility strings based only on candidate hits.",
               "- Independent patch probes and final DEX/resource validation are required.",
               "- No device runtime test was performed.", ""])
    args.output_markdown.write_text("\n".join(md), encoding="utf-8")
    print("V10004_DEX_METHOD_COUNT=" + str(len(methods)))
    for suffix, row in report["quic"].items():
        print("QUIC_BUILDER=" + suffix + "|definitions=" + str(row["definition_count"]) + "|calls=" + str(row["call_site_count"]))
    print("HDR_GET_SUPPORTED_TYPES_CALLS=" + str(len(hdr_calls)))
    print("VIDEO_QUALITY_CANDIDATES=" + str(len(quality_rows)))
    print("PLAYBACK_SPEED_CANDIDATES=" + str(len(speed_rows)))
    print("CODEC_CANDIDATES=" + str(len(codec_rows)))
    print("V10004_DEX_PROBE_RESULT=COMPLETE_READ_ONLY_CANDIDATES")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
