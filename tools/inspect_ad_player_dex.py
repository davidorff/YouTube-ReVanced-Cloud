#!/usr/bin/env python3
"""Report-only scanner for ReVanced Hide ads and PlayerControls fingerprints."""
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
CONST_INT_RE = re.compile(r"^\s*const(?:/\d+)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")
R_ID_RE = re.compile(r"L[^;\s]+/R\$id;->([A-Za-z0-9_]+):I")
TARGET_RESOURCES = {
    "player_overlay_timely_shelf", "innertube_cue_range",
    "heatseeker_viewstub", "fullscreen_button",
    "watch_timely_shelf_view", "watch_player", "youtube_controls_overlay",
    "player_control_play_pause_replay_button_touch_area",
    "resume_playback_inflated_overlay",
}
TARGET_STRINGS = {"Null id", "Null onExitActions"}
VIDEO_ADS_TARGET_STRINGS = {
    "TriggerBundle doesn't have the required metadata specified by the trigger ",
    "Ping migration no associated ping bindings for activated trigger:",
}
CRASH_METHOD_DESCRIPTOR = "([BLuyk;)V"
CRASH_METHOD_OWNER = "Latdz;"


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
    def strings(self) -> set[str]:
        result = set()
        for line in self.lines:
            match = CONST_STRING_RE.match(line)
            if match:
                try:
                    result.add(json.loads('"' + match.group(1) + '"'))
                except Exception:
                    result.add(match.group(1))
        return result

def parse_smali(root: Path) -> list[Method]:
    methods = []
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
            flags, name, descriptor = tuple(match.group(1).split()), match.group(2), match.group(3)
            end = i + 1
            while end < len(lines) and lines[end].strip() != ".end method":
                end += 1
            methods.append(Method(owner, str(path.relative_to(root)), flags, name, descriptor, lines[i:min(end + 1, len(lines))]))
            i = end + 1
    return methods

def load_public_ids(root: Path) -> dict[int, set[str]]:
    result: dict[int, set[str]] = {}
    for path in root.glob("res/values*/public.xml"):
        try:
            doc = ET.parse(path)
        except (OSError, ET.ParseError):
            continue
        for item in doc.getroot().iter("public"):
            if item.attrib.get("type") != "id":
                continue
            try:
                rid = int(item.attrib["id"], 16)
            except (KeyError, ValueError):
                continue
            result.setdefault(rid, set()).add(item.attrib.get("name", ""))
    return result

def resource_names(method: Method, public_ids: dict[int, set[str]]) -> set[str]:
    result = set(R_ID_RE.findall(method.body))
    for line in method.lines:
        match = CONST_INT_RE.match(line)
        if match:
            try:
                result.update(public_ids.get(int(match.group(1), 0), set()))
            except ValueError:
                pass
    return result

def describe(method: Method, names: set[str], strings: set[str]) -> list[str]:
    selected_names = sorted(names & TARGET_RESOURCES)
    selected_strings = sorted(strings & TARGET_STRINGS)
    body = method.lines[:180]
    if len(method.lines) > 180:
        body.append("# ... method body truncated at 180 lines ...")
    return [
        f"METHOD {method.owner}->{method.name}{method.descriptor}",
        f"FLAGS {' '.join(method.flags)}",
        f"FILE {method.path}",
        f"TARGET_RESOURCE_NAMES {', '.join(selected_names) if selected_names else '(none)'}",
        f"TARGET_STRINGS {', '.join(selected_strings) if selected_strings else '(none)'}",
        "SMALI_BEGIN", *body, "SMALI_END",
    ]

def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("decoded_apk", type=Path)
    p.add_argument("--output", type=Path)
    args = p.parse_args()
    root = args.decoded_apk
    if not root.is_dir() or not list(root.glob("smali*/**/*.smali")):
        p.error(f"Decoded APK has no smali directories: {root}")
    methods = parse_smali(root)
    ids = load_public_ids(root)
    names_all = {name for values in ids.values() for name in values}
    rows = []
    for method in methods:
        names = resource_names(method, ids)
        strings = method.strings
        if names & TARGET_RESOURCES or strings & TARGET_STRINGS:
            rows.append((method, names, strings))
    out = [
        "# YouTube 21.39.525 Hide ads / PlayerControls DEX inspection",
        f"Decoded root: {root}",
        f"Smali methods: {len(methods)}",
        f"Decoded public ID resources: {sum(len(v) for v in ids.values())}",
        "", "## Required resource names",
    ]
    for name in sorted(TARGET_RESOURCES):
        out.append(f"- {name}: {'PRESENT' if name in names_all else 'ABSENT'}")
    hide_shape = [m for m in methods if {"public", "final"} <= set(m.flags) and m.descriptor == "(Ljava/lang/Object;)V" and m.name != "<init>"]
    player_shape = [m for m in methods if {"public", "final"} <= set(m.flags) and m.descriptor == "(Landroid/view/View;)V" and m.name != "<init>"]
    out += ["", "## Exact-shape candidates", "", f"Hide ads public final void(Object): {len(hide_shape)} method(s)"]
    for m in hide_shape:
        names, strings = resource_names(m, ids), m.strings
        markers = sorted((names & TARGET_RESOURCES) | (strings & TARGET_STRINGS))
        if markers:
            out.append(f"- {m.owner}->{m.name}{m.descriptor} markers={markers} file={m.path}")
    out += ["", f"PlayerControls public final void(View): {len(player_shape)} method(s)"]
    for m in player_shape:
        names = resource_names(m, ids)
        casts = sum("check-cast" in line for line in m.lines)
        markers = sorted(names & TARGET_RESOURCES)
        if markers or casts:
            out.append(f"- {m.owner}->{m.name}{m.descriptor} resource_markers={markers} check_cast_count={casts} file={m.path}")
    out += ["", "## Exact DEX resource ID mapping", ""]
    for name in sorted(TARGET_RESOURCES):
        ids_for_name = [rid for rid, values in ids.items() if name in values]
        out.append(f"- {name}: " + (", ".join(f"0x{rid:08x}" for rid in ids_for_name) if ids_for_name else "ABSENT"))
    out += ["", "## PlayerControls ordered resource evidence", ""]
    player_pairs = []
    for method in methods:
        if {"public", "final"} <= set(method.flags) and method.descriptor == "(Landroid/view/View;)V":
            names = resource_names(method, ids)
            if {"heatseeker_viewstub", "fullscreen_button"} <= names:
                player_pairs.append((method, names))
    out.append(f"Methods containing both heatseeker_viewstub and fullscreen_button: {len(player_pairs)}")
    for method, names in player_pairs:
        refs = []
        for index, line in enumerate(method.lines):
            for match in CONST_INT_RE.finditer(line):
                try:
                    rid = int(match.group(1), 0)
                except ValueError:
                    continue
                resource_names_for_id = ids.get(rid, set())
                if resource_names_for_id & {"heatseeker_viewstub", "fullscreen_button"}:
                    refs.append((index, rid, sorted(resource_names_for_id)))
        out.append(f"- {method.owner}->{method.name}{method.descriptor} file={method.path}")
        out.append("  " + "; ".join(f"line={index} id=0x{rid:08x} names={names_for_id}" for index, rid, names_for_id in refs))
        for index, line in enumerate(method.lines):
            if "check-cast" in line or "findViewById" in line or any(f"0x{rid:08x}" in line.lower() for _, rid, _ in refs):
                out.append(f"  smali[{index}]: {line.strip()}")
    out += ["", "## Hide ads nearby resource inventory", ""]
    nearby_ids = {rid: values for rid, values in ids.items()
                  if any(re.search(r"(player|overlay|shelf|timely|cue|ad)", value, re.IGNORECASE) for value in values)}
    out.append(f"Player/ad/overlay/shelf/cue related public IDs: {len(nearby_ids)}")
    for rid, values in sorted(nearby_ids.items()):
        out.append(f"- 0x{rid:08x}: {', '.join(sorted(values))}")
    hide_near = []
    for method in methods:
        if method.descriptor == "(Ljava/lang/Object;)V" and method.name != "<init>" and "public" in method.flags and "final" in method.flags:
            names = resource_names(method, ids)
            rel = sorted(n for n in names if re.search(r"(player|overlay|shelf|timely|cue|ad)", n, re.IGNORECASE))
            if rel:
                hide_near.append((method, rel))
    out.append(f"Public final void(Object) methods referencing nearby player/ad/overlay IDs: {len(hide_near)}")
    for method, names in hide_near[:100]:
        out.append(f"- {method.owner}->{method.name}{method.descriptor} resources={names} file={method.path}")
    out += ["", "## Timely shelf resource and layout references", ""]
    shelf_methods = []
    for method in methods:
        names = resource_names(method, ids)
        if "watch_timely_shelf_view" in names:
            shelf_methods.append(method)
    out.append(f"Methods referencing watch_timely_shelf_view: {len(shelf_methods)}")
    for method in shelf_methods:
        out.append(f"- {method.owner}->{method.name}{method.descriptor} flags={' '.join(method.flags)} file={method.path}")
        for index, line in enumerate(method.lines):
            match = CONST_INT_RE.match(line)
            if not match:
                continue
            try:
                resource_id = int(match.group(1), 0)
            except ValueError:
                continue
            if "watch_timely_shelf_view" not in ids.get(resource_id, set()):
                continue
            return_index = next(
                (candidate for candidate in range(index + 1, len(method.lines))
                 if "return-object" in method.lines[candidate]),
                None,
            )
            end_index = min(len(method.lines), (return_index + 3) if return_index is not None else index + 24)
            out.append(f"  RESOURCE_OCCURRENCE line={index} id=0x{resource_id:08x}")
            if return_index is not None:
                out.append(f"  NEXT_RETURN_OBJECT line={return_index}: {method.lines[return_index].strip()}")
            for context_index in range(max(0, index - 4), end_index):
                out.append(f"  smali[{context_index}]: {method.lines[context_index].strip()}")
    shelf_layouts = []
    for layout_path in sorted(root.glob("res/layout*/*.xml")):
        try:
            layout_text = layout_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if re.search(r"@(?:\\+)?id/watch_timely_shelf_view", layout_text):
            shelf_layouts.append((layout_path.relative_to(root).as_posix(), layout_text))
    out.append(f"Layout XML files containing watch_timely_shelf_view: {len(shelf_layouts)}")
    for relative_path, layout_text in shelf_layouts:
        out.append(f"- {relative_path}")
        for line_number, line in enumerate(layout_text.splitlines(), 1):
            if "watch_timely_shelf_view" in line:
                out.append(f"  xml[{line_number}]: {line.strip()[:300]}")
    out += ["", "## Timely shelf lambda mode and construction sites", ""]
    shelf_accessor = next((m for m in methods if m.owner == "Lplb;" and m.name == "a" and m.descriptor == "()Ljava/lang/Object;"), None)
    if shelf_accessor:
        out.append(f"ACCESSOR_METHOD_LINES={len(shelf_accessor.lines)}")
        for index, line in enumerate(shelf_accessor.lines):
            if (index >= 620 or ".packed-switch" in line or ".end packed-switch" in line
                    or line.strip().startswith(":pswitch")):
                out.append(f"  accessor[{index}]: {line.strip()}")
    constructor_calls = []
    for method in methods:
        for index, line in enumerate(method.lines):
            if "Lplb;-><init>" in line:
                constructor_calls.append((method, index, line.strip()))
    out.append(f"Constructor call sites for Lplb: {len(constructor_calls)}")
    for method, index, line in constructor_calls[:200]:
        out.append(f"- {method.owner}->{method.name}{method.descriptor} file={method.path} smali[{index}]={line}")
        for context_index in range(max(0, index - 5), min(len(method.lines), index + 4)):
            out.append(f"  smali[{context_index}]: {method.lines[context_index].strip()}")
    out += ["", "## Timely shelf factory call sites", ""]
    factory = "Ltaj;->bv(Lffq;)Lffq;"
    factory_callers = []
    for method in methods:
        for index, line in enumerate(method.lines):
            if factory in line and "invoke-" in line:
                factory_callers.append((method, index, line.strip()))
    out.append(f"Direct call sites for {factory}: {len(factory_callers)}")
    for method, index, line in factory_callers[:100]:
        out.append(f"- {method.owner}->{method.name}{method.descriptor} flags={' '.join(method.flags)} file={method.path} smali[{index}]={line}")
        for context_index in range(max(0, index - 6), min(len(method.lines), index + 6)):
            out.append(f"  smali[{context_index}]: {method.lines[context_index].strip()}")
    out += ["", "## Targeted fullscreen button cast evidence", ""]
    fullscreen_casts = []
    for method in methods:
        if "public" not in method.flags or "final" not in method.flags or method.descriptor != "(Landroid/view/View;)V":
            continue
        for index, line in enumerate(method.lines):
            if "const" not in line:
                continue
            match = CONST_INT_RE.match(line)
            if not match:
                continue
            try:
                rid = int(match.group(1), 0)
            except ValueError:
                continue
            if "fullscreen_button" not in ids.get(rid, set()):
                continue
            next_find = next((i for i in range(index + 1, min(index + 20, len(method.lines)))
                              if "findViewById" in method.lines[i]), None)
            if next_find is None:
                continue
            next_move = next((i for i in range(next_find + 1, min(next_find + 12, len(method.lines)))
                              if "move-result-object" in method.lines[i]), None)
            if next_move is None:
                continue
            next_cast = next((i for i in range(next_move + 1, min(next_move + 12, len(method.lines)))
                              if "check-cast" in method.lines[i]), None)
            if next_cast is None:
                continue
            heatseek_index = next((i for i in range(next_cast + 1, len(method.lines))
                                   if (lambda m: m is not None and "heatseeker_viewstub" in ids.get(int(m.group(1), 0), set()))(CONST_INT_RE.match(method.lines[i]))), None)
            fullscreen_casts.append((method, index, next_find, next_move, next_cast, heatseek_index))
    out.append(f"public final void(View) methods with fullscreen_button -> findViewById -> move-result-object -> check-cast: {len(fullscreen_casts)}")
    out.append(f"Of those, methods where heatseeker_viewstub occurs after the cast: {sum(1 for row in fullscreen_casts if row[5] is not None)}")
    for method, resource_index, find_index, move_index, cast_index, heatseek_index in fullscreen_casts:
        out.append(f"- {method.owner}->{method.name}{method.descriptor} file={method.path} heatseeker_after_cast={heatseek_index is not None}")
        for idx in range(resource_index, cast_index + 1):
            out.append(f"  smali[{idx}]: {method.lines[idx].strip()}")
        if heatseek_index is not None:
            out.append(f"  HEATSEEKER_RESOURCE smali[{heatseek_index}]: {method.lines[heatseek_index].strip()}")
    out += ["", "## Timely shelf accessor call sites", ""]
    accessor = "Lplb;->a()Ljava/lang/Object;"
    callers = []
    for method in methods:
        for index, line in enumerate(method.lines):
            if accessor in line and "invoke-" in line:
                callers.append((method, index, line.strip()))
    out.append(f"Direct call sites for {accessor}: {len(callers)}")
    for method, index, line in callers[:120]:
        out.append(f"- {method.owner}->{method.name}{method.descriptor} flags={' '.join(method.flags)} file={method.path} smali[{index}]={line}")
        start = max(0, index - 4)
        end = min(len(method.lines), index + 8)
        for context_index in range(start, end):
            out.append(f"  smali[{context_index}]: {method.lines[context_index].strip()}")
    out += ["", "## Timely shelf layout context", ""]
    for relative_path, layout_text in shelf_layouts:
        layout_lines = layout_text.splitlines()
        for line_number, line in enumerate(layout_lines, 1):
            if "watch_timely_shelf_view" in line:
                out.append(f"- {relative_path}:{line_number}")
                for context_line in layout_lines[max(0, line_number - 2):min(len(layout_lines), line_number + 3)]:
                    out.append("  " + context_line.strip()[:500])
    out += ["", "## All methods containing target markers", ""]
    if not rows:
        out.append("No methods contained the requested target resource IDs or strings.")
    for method, names, strings in rows:
        out += ["", *describe(method, names, strings)]
    # Include the complete method implicated by the user's startup VerifyError.
    # The prior report truncated method bodies at 180 lines, which hid its tail.
    crash_descriptor = "([BLuyk;)V"
    crash_methods = [
        method for method in methods
        if method.owner == "Latdz;" and method.name == "d" and method.descriptor == crash_descriptor
    ]
    out += ["", "## Startup VerifyError method: Latdz.d([B, Luyk)", "",
            f"CRASH_METHOD_COUNT={len(crash_methods)}"]
    for method in crash_methods:
        out += [
            f"CRASH_METHOD={method.owner}->{method.name}{method.descriptor}",
            f"CRASH_METHOD_SOURCE={method.path}",
            f"CRASH_METHOD_LINE_COUNT={len(method.lines)}",
            "CRASH_METHOD_SMALI_BEGIN",
            *method.lines,
            "CRASH_METHOD_SMALI_END",
        ]

    # Check the exact two-opcode pattern used by VideoInformationPatch's
    # broad playerControllerSetTimeReferenceMethodMatch fingerprint.
    def executable_rows(method: Method):
        for line_index, line in enumerate(method.lines):
            stripped = line.strip()
            if not stripped or stripped.startswith((".", ":", "#")):
                continue
            opcode = stripped.split(None, 1)[0]
            yield line_index, opcode, stripped

    crash_pairs = []
    global_pairs = []
    for method in methods:
        rows_for_method = list(executable_rows(method))
        for pair_index in range(len(rows_for_method) - 1):
            first, second = rows_for_method[pair_index], rows_for_method[pair_index + 1]
            if first[1] == "invoke-direct/range" and second[1] == "iget-object":
                row = (
                    f"{method.owner}->{method.name}{method.descriptor}",
                    method.path,
                    first[0], first[2], second[0], second[2],
                )
                global_pairs.append(row)
                if method.owner == "Latdz;" and method.name == "d" and method.descriptor == crash_descriptor:
                    crash_pairs.append(row)
    out += [
        "",
        "## VideoInformation broad opcode matcher membership",
        "",
        "VIDEO_INFORMATION_INVOKE_DIRECT_RANGE_THEN_IGET_OBJECT_GLOBAL_COUNT=" + str(len(global_pairs)),
        "VIDEO_INFORMATION_PATTERN_IN_CRASH_METHOD_COUNT=" + str(len(crash_pairs)),
    ]
    for owner_method, path, first_line, first_text, second_line, second_text in crash_pairs:
        out.append(
            f"CRASH_METHOD_OPCODE_PAIR={owner_method} file={path} "
            f"line={first_line}:{first_text} -> line={second_line}:{second_text}"
        )
    out.append("VIDEO_INFORMATION_PATTERN_CANDIDATES_FIRST_100=")
    for owner_method, path, first_line, first_text, second_line, second_text in global_pairs[:100]:
        out.append(
            f"- {owner_method} file={path} "
            f"line={first_line}:{first_text} -> line={second_line}:{second_text}"
        )

    out += ["", "## Global literal occurrences", ""]
    for literal in sorted(TARGET_STRINGS):
        hits = [f"{m.owner}->{m.name}{m.descriptor}" for m in methods if literal in m.strings]
        out.append(f"- {literal}: {len(hits)} method(s)")
        out.extend(f"  - {item}" for item in hits[:40])
    out += ["", "Discovery only: this report does not establish patch compatibility or runtime correctness."]
    out += ["", "## Video ads target fingerprint and startup-crash method", ""]
    video_ads_candidates = [
        method for method in methods
        if method.strings & VIDEO_ADS_TARGET_STRINGS
    ]
    video_ads_exact_matches = [
        method for method in video_ads_candidates
        if VIDEO_ADS_TARGET_STRINGS <= method.strings
    ]
    out.append(f"VIDEO_ADS_TARGET_STRING_CANDIDATE_COUNT={len(video_ads_candidates)}")
    out.append(f"VIDEO_ADS_BOTH_TARGET_STRINGS_METHOD_COUNT={len(video_ads_exact_matches)}")
    for method in video_ads_candidates:
        found = sorted(method.strings & VIDEO_ADS_TARGET_STRINGS)
        out.append(
            f"VIDEO_ADS_CANDIDATE_METHOD={method.owner}->{method.name}{method.descriptor} "
            f"FLAGS={' '.join(method.flags)} BOTH_STRINGS={VIDEO_ADS_TARGET_STRINGS <= method.strings} "
            f"IS_CRASH_METHOD={method.owner == CRASH_METHOD_OWNER and method.descriptor == CRASH_METHOD_DESCRIPTOR} "
            f"FILE={method.path}"
        )
        for literal in found:
            out.append(f"VIDEO_ADS_TARGET_STRING={literal}")
        out.extend(method.lines[:220])
        if len(method.lines) > 220:
            out.append("# ... method body truncated at 220 lines ...")
    crash_signature_methods = [
        method for method in methods
        if method.descriptor == CRASH_METHOD_DESCRIPTOR
    ]
    crash_exact_method = [
        method for method in crash_signature_methods
        if method.owner == CRASH_METHOD_OWNER
    ]
    out.append(f"CRASH_SIGNATURE_METHOD_COUNT={len(crash_signature_methods)}")
    out.append(f"CRASH_OWNER_AND_SIGNATURE_MATCH_COUNT={len(crash_exact_method)}")
    for method in crash_signature_methods:
        out.append(
            f"CRASH_SIGNATURE_METHOD={method.owner}->{method.name}{method.descriptor} "
            f"FLAGS={' '.join(method.flags)} FILE={method.path} "
            f"VIDEO_ADS_STRINGS={bool(method.strings & VIDEO_ADS_TARGET_STRINGS)}"
        )
        out.extend(method.lines[:220])
        if len(method.lines) > 220:
            out.append("# ... method body truncated at 220 lines ...")
    # Trace the Video Information time-hook navigation target without building an APK.
    # Fingerprints.kt selects the first INVOKE_DIRECT_RANGE + IGET_OBJECT sequence,
    # then VideoInformationPatch.kt navigates through that invoke and injects
    # invoke-static {p1, p2}, VideoInformation->setVideoTime(J)V into the target.
    def smali_instructions(method: Method) -> list[tuple[int, str]]:
        result = []
        for index, line in enumerate(method.lines):
            stripped = line.strip()
            if not stripped or stripped.startswith((".", ":", "#")):
                continue
            result.append((index, stripped))
        return result

    def invoke_target(line: str) -> str:
        match = re.search(r"(L[^\\s,]+;->[A-Za-z0-9_$<>-]+\\([^\\s]*\\)[^\\s]+)", line)
        return match.group(1) if match else "(unparsed invoke reference)"

    timehook_candidates = []
    crash_target_ref = "Latdz;->d([BLuyk;)V"
    crash_target_callsites = []
    for method in methods:
        instructions = smali_instructions(method)
        for pos in range(len(instructions) - 1):
            source_index, first = instructions[pos]
            _, second = instructions[pos + 1]
            if first.startswith("invoke-direct/range ") and second.startswith("iget-object "):
                timehook_candidates.append((method, source_index, first, second))
        for line_index, line in enumerate(method.lines):
            if crash_target_ref in line and "invoke-" in line:
                crash_target_callsites.append((method, line_index, line.strip()))

    out += ["", "## Video Information time-hook navigation trace", ""]
    out.append(
        f"VIDEO_TIMEHOOK_INVOKE_DIRECT_RANGE_IGET_OBJECT_CANDIDATE_COUNT={len(timehook_candidates)}"
    )
    if timehook_candidates:
        first_method, first_index, first_invoke, first_iget = timehook_candidates[0]
        first_target = invoke_target(first_invoke)
        out.append(
            "VIDEO_TIMEHOOK_FIRST_FINGERPRINT_CANDIDATE="
            f"{first_method.owner}->{first_method.name}{first_method.descriptor} "
            f"FILE={first_method.path} LINE={first_index}"
        )
        out.append(f"VIDEO_TIMEHOOK_FIRST_FINGERPRINT_INVOKE={first_invoke}")
        out.append(f"VIDEO_TIMEHOOK_FIRST_FINGERPRINT_INVOKE_TARGET={first_target}")
        out.append(f"VIDEO_TIMEHOOK_FIRST_FINGERPRINT_NEXT={first_iget}")
    for method, index, invoke_line, next_line in timehook_candidates[:100]:
        out.append(
            "VIDEO_TIMEHOOK_FINGERPRINT_CANDIDATE="
            f"{method.owner}->{method.name}{method.descriptor} FILE={method.path} "
            f"LINE={index} INVOKE_TARGET={invoke_target(invoke_line)}"
        )
    out.append(
        f"VIDEO_TIMEHOOK_DIRECT_TARGET_IS_CRASH_METHOD={bool(timehook_candidates and invoke_target(timehook_candidates[0][2]) == crash_target_ref)}"
    )
    out += ["", "## Direct callsites to startup VerifyError method", ""]
    out.append(f"CRASH_METHOD_DIRECT_CALLSITE_COUNT={len(crash_target_callsites)}")
    for method, index, line in crash_target_callsites[:100]:
        out.append(
            f"CRASH_METHOD_DIRECT_CALLSITE={method.owner}->{method.name}{method.descriptor} "
            f"FILE={method.path} LINE={index} TEXT={line}"
        )
    out += ["", "## Full original startup VerifyError method", ""]
    for method in crash_exact_method:
        out.append(
            f"CRASH_METHOD_FULL={method.owner}->{method.name}{method.descriptor} "
            f"FLAGS={' '.join(method.flags)} FILE={method.path}"
        )
        out.extend(method.lines)
    if not crash_exact_method:
        out.append("CRASH_METHOD_FULL=NOT_FOUND")
    report = "\n".join(out) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(report, encoding="utf-8")
    sys.stdout.write(report)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
