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
LONG_CONST_RE = re.compile(r"^\s*const-wide(?:/\w+)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")
QUIC_REF_RE = re.compile(r"(L[^;\s]+;)->enableQuic\(Z\)(L[^;\s]+;)")
HDR_REF = "Landroid/view/Display$HdrCapabilities;->getSupportedHdrTypes()[I"
RESOURCE_GROUPS = {
    "video_quality": {
        "video_quality_quick_menu_advanced_menu_description",
        "video_quality_bottom_sheet_list_fragment_title",
        "menu_item_video_quality",
        "video_quality",
        "video_quality_menu",
        "video_quality_dialog_title",
    },
    "playback_speed": {"menu_item_playback_speed", "varispeed_unavailable_message"},
}
CODEC_TERMS = ("video/avc", "video/x-vnd.on2.vp9", "video/hevc", "vp9", "avc", "h264", "hdr", "getSupportedHdrTypes", "isFeatureSupported")
LOWER_CODEC_TERMS = tuple(term.lower() for term in CODEC_TERMS)

DEEP_INSPECT_OWNERS = {
    "Lorg/chromium/net/CronetEngine$Builder;",
    "Lorg/chromium/net/ExperimentalCronetEngine$Builder;",
    "Ldwg;", "Larca;", "Laqoe;", "Lakkz;", "Lqjf;", "Lqjo;", "Lqie;", "Lqiz;",
    "Lqjm;", "Lqjp;", "Lqiy;", "Lqiv;", "Laoga;", "Laqkg;",
    "Lnun;", "Laoih;", "Laotl;", "Laepw;", "Lanpl;", "Lcvf;", "Lczp;",
    # Exact modern speed setter and lifecycle call owners observed in 21.39.525.
    "Lqjf;", "Laqoe;", "Larbx;", "Larhv;", "Lasco;", "Lasbe;",
    "Lobe;", "Loek;", "Lanfl;", "Lafua;", "Lafuc;", "Larso;", "Larbg;",
    # Player controller interface and the methods used for live speed state.
    "Larst;", "Lascd;", "Lbnkj;", "Laknd;", "Lbpdz;",
    "Lqie;", "Lqiz;", "Lqjp;", "Lqjm;", "Lqjo;",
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
    owner_method_counts = {}
    for item in methods:
        owner_method_counts[item.owner] = owner_method_counts.get(item.owner, 0) + 1
    quic = {name: {"definitions": [], "call_sites": []} for name in suffixes}
    hdr_calls, codec_rows, quality_rows, speed_rows = [], [], [], []
    fingerprint_diagnostics = {
        "video_quality_changed_method_candidates": [],
        "playback_speed_menu_parent_candidates": [],
        "playback_speed_menu_value_change_candidates": [],
        "video_quality_advanced_menu_candidates": [],
        "video_quality_bottom_sheet_inflate_candidates": [],
        "video_quality_item_parent_candidates": [],
        "vp9_capability_candidates": [],
        "video_id_parent_candidates": [],
        "video_id_child_candidates": [],
        "video_id_background_candidates": [],
        "video_id_key_write_call_sites": [],
        "video_id_key_field_assignments": [],
        "playback_speed_value_setter_calls": [],
        "player_init_marker_candidates": [],
        "video_quality_selected_handler_candidates": [],
        "video_quality_setter_definition_candidates": [],
        "quality_resolution_setter_calls": [],
        "quality_modern_object_setter_calls": [],
        "quality_option_array_field_accesses": [],
        "quality_backend_setter_calls": [],
        "quality_player_interface_calls": [],
        "quality_source_constructor_calls": [],
        "quality_source_factory_calls": [],
        "quality_array_creation_candidates": [],
    }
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
        for index, instruction in enumerate(instructions):
            # Track the callsites of the new 21.39.525 Map-key writer found in
            # Larca. Its first argument is not assumed to be a video ID; capture
            # exact caller register provenance and surrounding operations instead.
            if "Larca;->q(Ljava/lang/String;Lasdb;)V" in instruction:
                call = re.search(r"invoke-(?:virtual|interface|direct)(?:/range)?\s+\{([^}]+)\},\s+Larca;->q\(Ljava/lang/String;Lasdb;\)V", instruction)
                registers = [item.strip() for item in call.group(1).split(",")] if call else []
                key_register = registers[1] if len(registers) >= 2 else None
                provenance = []
                if key_register:
                    dest_pattern = re.compile(r"^(?:move-object(?:/\w+)?|const-string(?:/\w+)?|iget-object|sget-object|move-result-object|check-cast|new-instance|move(?:/\w+)?)\s+" + re.escape(key_register) + r"(?:,|$)")
                    for prior in range(max(0, index - 24), index):
                        if dest_pattern.match(instructions[prior]):
                            provenance.append({"index": prior, "instruction": instructions[prior]})
                fingerprint_diagnostics["video_id_key_write_call_sites"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "registers": registers,
                    "key_register": key_register,
                    "key_register_prior_writes": provenance,
                    "preceding_instructions": instructions[max(0, index-16):index],
                })

            if "Larca;->g:Ljava/lang/String;" in instruction and instruction.startswith(("iput-object", "sput-object")):
                fingerprint_diagnostics["video_id_key_field_assignments"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-8):min(len(instructions),index+8)],
                })

            # Trace modern video-quality setter and option-array paths independently
            # from old menu resource based fingerprints.
            if "Larso;->V(I)V" in instruction:
                fingerprint_diagnostics["quality_resolution_setter_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-16):min(len(instructions),index+20)],
                })
            if "Larso;->W(Laknd;)V" in instruction:
                fingerprint_diagnostics["quality_modern_object_setter_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-20):min(len(instructions),index+24)],
                })
            if "[Laknd;" in instruction and instruction.startswith(("iget-object", "iput-object", "sget-object", "sput-object")):
                fingerprint_diagnostics["quality_option_array_field_accesses"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-12):min(len(instructions),index+18)],
                })

            # Capture actual video-quality backend command calls and the player
            # controller interface methods that issue them.
            if "Laoga;->z(ILbnqm;Layee;Ljava/lang/String;)V" in instruction:
                fingerprint_diagnostics["quality_backend_setter_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-20):min(len(instructions),index+26)],
                })
            if ("Lasby;->Y(I)V" in instruction or "Lasby;->Z(Laknd;)V" in instruction or
                "Lascd;->Y(I)V" in instruction or "Lascd;->Z(Laknd;)V" in instruction):
                fingerprint_diagnostics["quality_player_interface_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-18):min(len(instructions),index+22)],
                })
            if "Laoih;-><init>" in instruction:
                fingerprint_diagnostics["quality_source_constructor_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-24):min(len(instructions),index+25)],
                })
            if "Lanzz;->n(" in instruction or "Lanzz;->o()[Laknd;" in instruction:
                fingerprint_diagnostics["quality_source_factory_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-20):min(len(instructions),index+26)],
                })
            if ("new-array" in instruction and "[Laknd;" in instruction) or "filled-new-array" in instruction and "[Laknd;" in instruction:
                fingerprint_diagnostics["quality_array_creation_candidates"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-12):min(len(instructions),index+28)],
                })

            # Record all exact float setter calls made by current modern menu handlers.
            if "Larso;->S(F)V" in instruction:
                fingerprint_diagnostics["playback_speed_value_setter_calls"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-24):min(len(instructions),index+25)],
                })

            if "Larso;->W(Laknd;)V" in instruction:
                fingerprint_diagnostics["video_quality_selected_handler_candidates"].append({
                    "caller_owner": method.owner,
                    "caller": method.declaration,
                    "path": method.path,
                    "instruction_index": index,
                    "instruction": instruction,
                    "surrounding_instructions": instructions[max(0,index-60):min(len(instructions),index+30)],
                })

            q = QUIC_REF_RE.search(instruction)
            if q:
                for suffix in suffixes:
                    if q.group(1).endswith("/" + suffix + ";"):
                        quic[suffix]["call_sites"].append({"caller_owner": method.owner, "caller": method.declaration, "target": q.group(0), "instruction": instruction})
            if HDR_REF in instruction:
                hdr_calls.append({"caller_owner": method.owner, "caller": method.declaration, "instruction": instruction})

        # Identify the exact player-controller class that VideoInformationPatch
        # passes into VideoInformation.initialize(). Include it in deep inspection
        # so its implemented interfaces and speed-controller accessors can be audited.
        if "playVideo called on player response with no videoStreamingData" in body:
            fingerprint_diagnostics["player_init_marker_candidates"].append({
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "class_method_count": owner_method_counts.get(method.owner, 0),
                "snippet": instructions[:120],
            })

        terms = [CODEC_TERMS[i] for i, term in enumerate(LOWER_CODEC_TERMS) if term in body_lower]
        if terms: codec_rows.append(record(method, terms))

        flags, desc = method.flags, method.descriptor

        def op_at(index):
            return instructions[index].split(None, 1)[0] if index < len(instructions) else ""

        def field_ref_type(line):
            m = re.search(r"->[A-Za-z0-9_$]+:([^\s]+)", line)
            return m.group(1) if m else ""

        # Candidate equivalent of the pinned upstream videoQualityChangedMethodMatch.
        # This is deliberately diagnostic: the exact Patcher predicate is still used
        # in the independent patch probe before any compatibility selector is enabled.
        if {"public", "final"}.issubset(flags) and desc.startswith("(L") and ")L" in desc:
            iget_i = [i for i, line in enumerate(instructions) if op_at(i) == "iget" and field_ref_type(line) == "I"]
            for first_i in iget_i:
                if_ne = next((i for i in range(first_i + 1, min(first_i + 10, len(instructions))) if op_at(i) == "if-ne"), None)
                if if_ne is None:
                    continue
                new_instance = next((i for i in range(if_ne + 1, min(if_ne + 7, len(instructions))) if op_at(i) == "new-instance"), None)
                if new_instance is None:
                    continue
                iget_object = next((i for i in range(new_instance + 1, min(new_instance + 8, len(instructions))) if op_at(i) == "iget-object"), None)
                if iget_object is None:
                    continue
                check_cast = next((i for i in range(iget_object + 1, min(iget_object + 4, len(instructions))) if op_at(i) == "check-cast"), None)
                if check_cast is None:
                    continue
                second_iget_i = next((i for i in range(check_cast + 1, min(check_cast + 6, len(instructions))) if op_at(i) == "iget" and field_ref_type(instructions[i]) == "I"), None)
                if second_iget_i is not None:
                    fingerprint_diagnostics["video_quality_changed_method_candidates"].append({
                        "owner": method.owner, "path": method.path, "declaration": method.declaration,
                        "flags": sorted(flags), "instruction_indices": [first_i, if_ne, new_instance, iget_object, check_cast, second_iget_i],
                        "snippet": instructions[max(0, first_i-2):min(len(instructions), second_iget_i+3)]
                    })
                    break

        # Pinned upstream onPlaybackSpeedItemClickParentMethod shape: public static
        # (Context, String) -> object; class has exactly eight declared methods.
        if ({"public", "static"}.issubset(flags) and
            re.match(r"^\(L[^;]+;Ljava/lang/String;\)L[^;]+;$", desc) and
            "getSupportFragmentManager" in body and owner_method_counts.get(method.owner, 0) == 8):
            click_method = next((m for m in methods if m.owner == method.owner and
                m.name == "onItemClick" and m.descriptor.startswith("(Landroid/widget/AdapterView;Landroid/view/View;IJ)V")), None)
            fingerprint_diagnostics["playback_speed_menu_parent_candidates"].append({
                "owner": method.owner, "path": method.path, "declaration": method.declaration,
                "class_method_count": 8,
                "click_handler": None if click_method is None else click_method.declaration,
                "click_handler_snippet": [] if click_method is None else click_method.instructions[:45],
                "factory_snippet": instructions[:24]
            })

        # VideoIdPatch shared dependency: exact parent, child, and synchronized
        # background-play fingerprints used by the official VideoIdPatch.
        long_literals = set()
        for line in instructions:
            lm = LONG_CONST_RE.match(line)
            if lm:
                try:
                    long_literals.add(int(lm.group(1), 0))
                except ValueError:
                    pass
        if ({"public", "final"}.issubset(flags) and desc.startswith("(L") and
            desc.split(")", 1)[-1].startswith("[L") and 524288 in long_literals):
            fingerprint_diagnostics["video_id_parent_candidates"].append({
                "owner": method.owner, "path": method.path, "declaration": method.declaration,
                "flags": sorted(flags), "long_literals": sorted(long_literals),
                "snippet": instructions[:100]
            })

        if ({"public", "final", "declared-synchronized"}.issubset(flags) and
            desc.startswith("(L") and desc.endswith(")V") and
            owner_method_counts.get(method.owner, 0) in (16, 17)):
            for ix, ins in enumerate(instructions):
                if not re.search(r"->[^\\s(]+\\([^)]*\\)Ljava/lang/String;", ins):
                    continue
                expected = ["move-result-object", "iput-object", "monitor-exit", "return-void", "monitor-exit", "return-void"]
                got = [line.split(None, 1)[0] for line in instructions[ix + 1:ix + 1 + len(expected)]]
                if got == expected:
                    fingerprint_diagnostics["video_id_background_candidates"].append({
                        "owner": method.owner, "path": method.path, "declaration": method.declaration,
                        "flags": sorted(flags), "class_method_count": owner_method_counts.get(method.owner),
                        "snippet": instructions[max(0, ix-3):ix+len(expected)+4]
                    })
                    break

        # Advanced quality menu upstream fingerprint uses a static array factory
        # whose initial opcodes are const/4, const/4, if-eqz, iget-boolean, if-nez.
        if ({"static"}.issubset(flags) and desc.startswith("(Landroid/content/Context;L") and desc.split(")", 1)[-1].startswith("[L")):
            first_ops = [op_at(i) for i in range(min(5, len(instructions)))]
            if first_ops == ["const/4", "const/4", "if-eqz", "iget-boolean", "if-nez"] and "video_quality_quick_menu_advanced_menu_description" in resource_names(method, body, instructions, ids_to_names):
                fingerprint_diagnostics["video_quality_advanced_menu_candidates"].append({
                    "owner": method.owner, "path": method.path, "declaration": method.declaration,
                    "flags": sorted(flags), "first_opcodes": first_ops, "snippet": instructions[:45]
                })

        # Old quality list/flyout inflater exact descriptor and upstream opcode prefix.
        if ({"public", "final"}.issubset(flags) and
            desc == "(Landroid/view/LayoutInflater;Landroid/view/ViewGroup;Landroid/os/Bundle;)Landroid/view/View;" and
            "video_quality_bottom_sheet_list_fragment_title" in resource_names(method, body, instructions, ids_to_names)):
            expected = ["invoke-super", "const", "const/4", "invoke-virtual", "move-result-object",
                        "const", "invoke-virtual", "move-result-object", "const/16", "invoke-virtual",
                        "const", "invoke-virtual", "move-result-object", "check-cast"]
            got = [op_at(i) for i in range(min(len(expected), len(instructions)))]
            fingerprint_diagnostics["video_quality_bottom_sheet_inflate_candidates"].append({
                "owner": method.owner, "path": method.path, "declaration": method.declaration,
                "flags": sorted(flags), "expected_opcode_prefix": expected, "actual_opcode_prefix": got,
                "exact_prefix_match": got == expected, "snippet": instructions[:55]
            })

        if "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT" in body and desc.endswith(")V"):
            click_method = next((m for m in methods if m.owner == method.owner and
                m.name == "onItemClick" and m.descriptor.startswith("(Landroid/widget/AdapterView;Landroid/view/View;IJ)V")), None)
            fingerprint_diagnostics["video_quality_item_parent_candidates"].append({
                "owner": method.owner, "path": method.path, "declaration": method.declaration,
                "click_handler": None if click_method is None else click_method.declaration,
                "click_handler_snippet": [] if click_method is None else click_method.instructions[:40],
                "snippet": instructions[:30]
            })

        if ({"public", "final"}.issubset(flags) and desc == "()Z" and
            "video/x-vnd.on2.vp9" in body):
            fingerprint_diagnostics["vp9_capability_candidates"].append({
                "owner": method.owner, "path": method.path, "declaration": method.declaration,
                "flags": sorted(flags), "snippet": instructions[:60]
            })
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
    deep_inspect_owners = set(DEEP_INSPECT_OWNERS)
    deep_inspect_owners.update(row["owner"] for row in fingerprint_diagnostics["player_init_marker_candidates"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["playback_speed_value_setter_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_resolution_setter_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_modern_object_setter_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_option_array_field_accesses"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_backend_setter_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_player_interface_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_source_constructor_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_source_factory_calls"])
    deep_inspect_owners.update(row["caller_owner"] for row in fingerprint_diagnostics["quality_array_creation_candidates"])
    owner_class_headers = {}
    for method in methods:
        if method.owner not in deep_inspect_owners:
            continue
        owner_class_headers.setdefault(method.owner, [])
        if not owner_class_headers[method.owner]:
            class_path = root / method.path
            try:
                class_lines = class_path.read_text(encoding="utf-8", errors="replace").splitlines()
                owner_class_headers[method.owner] = [
                    line.strip() for line in class_lines
                    if line.strip().startswith((".class ", ".super ", ".implements ", ".field "))
                ]
            except OSError:
                owner_class_headers[method.owner] = []
        deep_inspection.setdefault(method.owner, []).append({
            "path": method.path,
            "declaration": method.declaration,
            "flags": sorted(method.flags),
            "line_count": len(method.lines),
            "class_header": owner_class_headers[method.owner],
            "body": method.lines[:500],
        })
    for owner in deep_inspection:
        deep_inspection[owner].sort(key=lambda row: (row["declaration"], row["path"]))

    # Retain exact definition evidence for the modern video-quality engine setter.
    for method in methods:
        if method.owner == "Larso;" and method.name == "W" and method.descriptor == "(Laknd;)V":
            fingerprint_diagnostics["video_quality_setter_definition_candidates"].append({
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "flags": sorted(method.flags),
                "snippet": method.instructions[:100],
            })

    # Resolve child methods after the complete parent-owner set is known. DEX
    # method order is not guaranteed to place the parent before its child.
    parent_owners = {row["owner"] for row in fingerprint_diagnostics["video_id_parent_candidates"]}
    for method in methods:
        if method.owner not in parent_owners:
            continue
        if not ({"public", "final"}.issubset(method.flags) and
                method.descriptor.startswith("(L") and method.descriptor.endswith(")V")):
            continue
        instructions = method.instructions
        for ix, ins in enumerate(instructions):
            if not ins.startswith("invoke-interface "):
                continue
            if not re.search(r"->[^\s(]+\([^)]*\)Ljava/lang/String;", ins):
                continue
            if ix + 1 >= len(instructions) or not instructions[ix + 1].startswith("move-result-object "):
                continue
            map_put = next((j for j in range(ix + 2, min(ix + 9, len(instructions)))
                            if "Ljava/util/Map;->put(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;" in instructions[j]), None)
            if map_put is None:
                continue
            return_void = next((j for j in range(map_put + 1, min(map_put + 3, len(instructions)))
                                if instructions[j].startswith("return-void")), None)
            if return_void is not None:
                fingerprint_diagnostics["video_id_child_candidates"].append({
                    "owner": method.owner, "path": method.path, "declaration": method.declaration,
                    "flags": sorted(method.flags),
                    "match": {"invoke_index": ix, "map_put_index": map_put, "return_index": return_void},
                    "snippet": instructions[:160]
                })
                break


    # Pair every upstream speed-value-change fingerprint candidate with the
    # matching speed value handler in the same owner class.
    changed_owners = {row["owner"] for row in fingerprint_diagnostics["video_quality_changed_method_candidates"]}
    for method in methods:
        if method.owner not in changed_owners:
            continue
        if {"public", "final"}.issubset(method.flags) and re.match(r"^\(L[^;]+;\)L[^;]+;$", method.descriptor):
            if any(op.startswith("iget") and field_ref_type(op) == "F" for op in method.instructions):
                fingerprint_diagnostics["playback_speed_menu_value_change_candidates"].append({
                    "owner": method.owner, "path": method.path, "declaration": method.declaration,
                    "flags": sorted(method.flags), "snippet": method.instructions[:60]
                })
    report = {
        "target": {"youtube_version": "21.39.525", "stock_sha256_expected": EXPECTED_STOCK_SHA256,
                   "decoded_root": str(root), "method_count": len(methods), "resource_groups": resources},
        "quic": {k: {"definition_count": len(v["definitions"]), "definitions": v["definitions"],
                     "call_site_count": len(v["call_sites"]), "call_sites": v["call_sites"]} for k, v in quic.items()},
        "hdr": {"get_supported_hdr_types_call_site_count": len(hdr_calls), "call_sites": hdr_calls},
        "deep_inspection": deep_inspection,
        "fingerprint_diagnostics": fingerprint_diagnostics,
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
    md.extend(["", "## Upstream fingerprint diagnostics"])
    for label, rows in fingerprint_diagnostics.items():
        md.extend(["", "### " + label + " (" + str(len(rows)) + ")"])
        for row in rows[:50]:
            md.append("- " + row.get("owner", "") + "->" + row.get("declaration", "") + " — " + row.get("path", ""))
            if "exact_prefix_match" in row:
                md.append("  exact_opcode_prefix_match=" + str(row["exact_prefix_match"]))
    md.extend(["", "## Player initialization / default speed candidates"])
    for row in fingerprint_diagnostics["player_init_marker_candidates"]:
        md.append("- " + row["owner"] + "->" + row["declaration"] + " (" + str(row["class_method_count"]) + " methods)")
        md.extend(["  " + ins for ins in row["snippet"][:100]])
    md.extend(["", "## Video quality selected-handler callsites"])
    for row in fingerprint_diagnostics["video_quality_selected_handler_candidates"]:
        md.append("- " + row["caller_owner"] + "->" + row["caller"] + " :: " + row["instruction"])
        md.extend(["  " + ins for ins in row["surrounding_instructions"][:100]])
    for row in fingerprint_diagnostics["video_quality_setter_definition_candidates"]:
        md.append("- Setter: " + row["owner"] + "->" + row["declaration"])
        md.extend(["  " + ins for ins in row["snippet"][:100]])
    md.extend(["", "## Modern video quality data-flow evidence"])
    for label in ("quality_resolution_setter_calls", "quality_modern_object_setter_calls", "quality_option_array_field_accesses"):
        rows = fingerprint_diagnostics[label]
        md.extend(["", "### " + label + " (" + str(len(rows)) + ")"])
        for row in rows[:100]:
            md.append("- " + row.get("caller_owner", "") + "->" + row.get("caller", "") + " :: " + row.get("instruction", ""))
            for ins in row.get("surrounding_instructions", []):
                md.append("  " + ins)
    md.extend(["", "## Quality backend and player-controller data flow"])
    for label in ("quality_backend_setter_calls", "quality_player_interface_calls", "quality_source_constructor_calls", "quality_source_factory_calls", "quality_array_creation_candidates"):
        rows = fingerprint_diagnostics[label]
        md.extend(["", "### " + label + " (" + str(len(rows)) + ")"])
        for row in rows[:100]:
            md.append("- " + row.get("caller_owner", "") + "->" + row.get("caller", "") + " :: " + row.get("instruction", ""))
            for ins in row.get("surrounding_instructions", []):
                md.append("  " + ins)
    md.extend(["", "## VideoId and playback-speed callsite evidence"])
    for label in ("video_id_key_write_call_sites", "video_id_key_field_assignments", "playback_speed_value_setter_calls"):
        rows = fingerprint_diagnostics[label]
        md.extend(["", "### " + label + " (" + str(len(rows)) + ")"])
        for row in rows[:80]:
            md.append("- " + row.get("caller_owner", "") + "->" + row.get("caller", "") + " :: " + row.get("instruction", ""))
            for ins in row.get("key_register_prior_writes", []):
                md.append("  - prior write: " + ins["instruction"])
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
