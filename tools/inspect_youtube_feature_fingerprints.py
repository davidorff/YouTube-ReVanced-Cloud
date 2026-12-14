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
    },
    "seekbar": {
        "inline_time_bar_played_not_highlighted_color",
        "inline_time_bar_colorized_bar_played_color_dark",
        "reel_time_bar_played_color",
        "inline_time_bar_live_seekable_range",
        "ytStaticBrandRed",
    },
    "theme_and_seekbar_color": {"yt_youtube_magenta"},
}
FLAG_LITERALS = {
    45379021: "swiping_up_gesture",
    45411330: "disable_fast_forward_legacy",
    45691569: "fullscreen_large_seekbar",
    45719140: "server_side_max_playback_speed",
    45419603: "litho_converter_buffer_upb_feature",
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
    class_method_count: int = 0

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
        class_method_count = sum(1 for line in lines if line.startswith(".method "))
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
                         match.group(2), match.group(3), body, class_method_count)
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



def parse_r_class_resources(root: Path) -> dict[str, dict[str, str]]:
    """Read generated R$*.smali fields, including non-public resource identifiers."""
    resources: dict[str, dict[str, str]] = {}
    field_re = re.compile(r"^\s*\.field\s+.*?\s([A-Za-z0-9_]+):I\s*=\s*(0x[0-9a-fA-F]+)")
    for path in root.glob("smali*/**/R$*.smali"):
        resource_type = path.stem.split("$", 1)[-1]
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for line in lines:
            match = field_re.match(line)
            if match:
                resources.setdefault(resource_type, {})[match.group(1)] = match.group(2).lower()
    return resources


def merge_resources(*sources: dict[str, dict[str, str]]) -> dict[str, dict[str, str]]:
    merged: dict[str, dict[str, str]] = {}
    for source in sources:
        for resource_type, values in source.items():
            merged.setdefault(resource_type, {}).update(values)
    return merged


def parse_parameter_descriptors(descriptor: str) -> list[str]:
    """Parse JVM/DEX parameter descriptors without splitting object names."""
    if not descriptor.startswith("(") or ")" not in descriptor:
        return []
    signature = descriptor[1:descriptor.index(")")]
    result: list[str] = []
    index = 0
    while index < len(signature):
        start = index
        while index < len(signature) and signature[index] == "[":
            index += 1
        if index >= len(signature):
            return []
        if signature[index] == "L":
            end = signature.find(";", index)
            if end < 0:
                return []
            index = end + 1
        else:
            index += 1
        result.append(signature[start:index])
    return result


def has_invoke_returning_string(body: str, opcode_prefix: str = "invoke-interface") -> bool:
    return any(
        line.strip().startswith(opcode_prefix)
        and "->" in line
        and line.rstrip().endswith("Ljava/lang/String;")
        for line in body.splitlines()
    )


def exact_fingerprint_labels(method: Method, resource_ids: dict[str, str]) -> list[str]:
    """Find methods that satisfy a substantial part of the pinned upstream matcher predicates."""
    body = method.text
    desc = method.descriptor
    flags = set(method.flags.split())
    parameters = parse_parameter_descriptors(desc)
    labels: list[str] = []

    # Video ID hooks are shared dependencies of Playback speed, player response,
    # and other player patches. Discover them separately from the four UI groups.
    # Parent matcher: public final method, one reference parameter, [L return,
    # and the exact 524288L marker.
    if (
        {"public", "final"}.issubset(flags)
        and len(parameters) == 1
        and parameters[0].startswith("L")
        and desc.split(")", 1)[-1].startswith("[L")
        and re.search(r"(?<![0-9A-Fa-f])(?:0x0*80000|524288)L?\b", body, re.IGNORECASE)
    ):
        labels.append("Video ID / videoIdParentMethodMatch")

    # Child matcher is resolved in the owner class selected by the parent matcher.
    # This standalone label reports all structurally matching class methods;
    # the owner must be cross-checked against a parent candidate before porting.
    instructions = [
        line.strip() for line in method.lines
        if line.strip() and not line.strip().startswith((".", ":"))
        and not line.strip().startswith("#")
    ]
    invoke_string_index = next((
        i for i, line in enumerate(instructions)
        if line.startswith("invoke-interface")
        and "->" in line and line.endswith("Ljava/lang/String;")
    ), -1)
    child_match = False
    if (
        {"public", "final"}.issubset(flags)
        and len(parameters) == 1
        and parameters[0].startswith("L")
        and desc.endswith(")V")
        and invoke_string_index >= 0
    ):
        move_result_index = next((
            i for i in range(invoke_string_index + 1, min(len(instructions), invoke_string_index + 3))
            if instructions[i].startswith("move-result-object")
        ), -1)
        if move_result_index >= 0:
            map_put_index = next((
                i for i in range(move_result_index + 1, min(len(instructions), move_result_index + 8))
                if "Ljava/util/Map;->put(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;" in instructions[i]
            ), -1)
            child_match = (
                map_put_index >= 0
                and any(line.startswith("return-void") for line in instructions[map_put_index + 1:])
            )
    if child_match:
        labels.append("Video ID / getVideoIdMethodMatch")

    # Background playback matcher supports regular videos when no video is visible.
    if (
        {"public", "final", "declared-synchronized"}.issubset(flags)
        and len(parameters) == 1
        and parameters[0].startswith("L")
        and desc.endswith(")V")
        and method.class_method_count in (16, 17)
    ):
        background_sequence = (
            "move-result-object", "iput-object", "monitor-exit", "return-void",
            "monitor-exit", "return-void",
        )
        positions = []
        cursor = 0
        for token in background_sequence:
            found = next((i for i in range(cursor, len(instructions)) if instructions[i].startswith(token)), -1)
            if found < 0:
                positions = []
                break
            positions.append(found)
            cursor = found + 1
        if positions and has_invoke_returning_string(body, "invoke-"):
            labels.append("Video ID / videoIdBackgroundPlayMethodMatch")

    # Player response hook for 20.46+. This method directly receives the
    # video ID and the is-Short-and-current boolean used by Hook.VideoId.
    player_parameter_builder_parameters = [
        "Ljava/lang/String;", "[B", "Ljava/lang/String;", "Ljava/lang/String;",
        "I", "Z", "I", "L", "Ljava/util/Set;", "Ljava/lang/String;",
        "Ljava/lang/String;", "L", "Z", "Z", "Z", "Lj$/time/Duration;",
    ]
    if (
        {"public", "final"}.issubset(flags)
        and desc.split(")", 1)[-1].startswith("L")
        and len(parameters) == len(player_parameter_builder_parameters)
        and all(
            actual == expected if expected != "L" else actual.startswith("L")
            for actual, expected in zip(parameters, player_parameter_builder_parameters)
        )
    ):
        labels.append("Player response / playerParameterBuilderMethod 20.46+")

    # Target-specific current-video ID path in YouTube 21.39.525.
    # Larca.j receives Laqmi, extracts Laknl.M() as the current ID, stores it
    # in Larca.g, and passes it to Larca.q(String, Lasdb) for keyed metadata.
    target_current_video_id_sequence = False
    for i, line in enumerate(instructions):
        if "Laknl;->M()Ljava/lang/String;" not in line or not line.startswith("invoke-interface"):
            continue
        if i + 2 < len(instructions):
            target_current_video_id_sequence = (
                instructions[i + 1].startswith("move-result-object")
                and instructions[i + 2].startswith("iput-object")
                and "Larca;->g:Ljava/lang/String;" in instructions[i + 2]
            )
            if target_current_video_id_sequence:
                break
    if (
        method.owner == "Larca;"
        and method.name == "j"
        and desc == "(Laqmi;)V"
        and {"public", "final"}.issubset(flags)
        and target_current_video_id_sequence
        and "Larca;->q(Ljava/lang/String;Lasdb;)V" in body
    ):
        labels.append("Video ID / getVideoIdMethodMatch 21.39.525 current-ID state")

    # Target-specific background-play ID path. This is the strict ordered
    # instruction chain expected by the upstream background matcher.
    if (
        method.owner == "Ljmo;"
        and method.name == "h"
        and desc == "(Laqmi;)V"
        and {"public", "final", "declared-synchronized"}.issubset(flags)
    ):
        background_tokens = (
            "invoke-interface", "move-result-object", "iput-object",
            "monitor-exit", "return-void", "monitor-exit", "return-void",
        )
        positions = []
        cursor = 0
        for token in background_tokens:
            found = next((i for i in range(cursor, len(instructions))
                          if instructions[i].startswith(token)), -1)
            if found < 0:
                positions = []
                break
            positions.append(found)
            cursor = found + 1
        if (
            positions
            and "Laknl;->M()Ljava/lang/String;" in instructions[positions[0]]
            and "Ljmo;->h:Ljava/lang/String;" in instructions[positions[2]]
        ):
            labels.append("Video ID / videoIdBackgroundPlayMethodMatch 21.39.525")

    # Playback speed: official custom speed array generator and limiter.
    if (
        {"public", "static"}.issubset(flags)
        and desc.startswith("(L")
        and desc.split(")", 1)[-1].startswith("[L")
        and "->size()I" in body
        and "Ljava/text/DecimalFormat;" in body
        and '"0.0#"' in body
        and re.search(r"const(?:/\w+)?\s+\w+,\s*(?:0x0*7|7)L?\b", body)
        and "new-array" in body
        and "[F" in body
    ):
        labels.append("Playback speed / speedArrayGeneratorMethodMatch")

    if (
        {"public", "final"}.issubset(flags)
        and desc.startswith("(F")
        and desc.endswith(")V")
        and '"setPlaybackRate"' in body
        and "0x3e800000" in body
        and "0x40800000" in body
    ):
        labels.append("Playback speed / speedLimiterMethod")

    if (
        "menu_item_playback_speed" in body
        and re.search(r"\(\[L[^)]*;I\)V", desc)
    ):
        labels.append("Playback speed / getOldPlaybackSpeedsMethod + initializePlaybackSpeedValuesMethod")

    server_flag_hex = hex(45719140)
    if (
        {"public", "final"}.issubset(flags)
        and desc == "()Z"
        and (server_flag_hex in body or "45719140" in body)
    ):
        labels.append("Playback speed / serverSideMaxSpeedFeatureFlagMethod")

    unavailable_message_id = resource_ids.get("varispeed_unavailable_message")
    if unavailable_message_id and (unavailable_message_id in body or "->varispeed_unavailable_message:I" in body):
        labels.append("Playback speed / showOldPlaybackSpeedMenu resource anchor")

    if (
        method.name == "run"
        and {"public", "final"}.issubset(flags)
        and desc == "()V"
        and "Landroid/os/Handler;" in body
        and "Landroid/os/Handler;->removeCallbacks(Ljava/lang/Runnable;)V" in body
        and "Lj$/util/Optional;" in body
        and "2.0f" in body
    ):
        labels.append("Playback speed / getTapAndHoldSpeedMethodMatch")

    # Video quality: high-confidence resource, format and menu anchors.
    if method.name == "toString" and desc == "()Ljava/lang/String;" and "currentVideoFormat=" in body:
        labels.append("Video quality / currentVideoFormatToStringMethod")

    if "VIDEO_QUALITIES_MENU_BOTTOM_SHEET_FRAGMENT" in body and desc.endswith(")V"):
        labels.append("Video quality / videoQualityItemOnClickParentMethod")

    advanced_description_id = resource_ids.get("video_quality_quick_menu_advanced_menu_description")
    if advanced_description_id and (advanced_description_id in body or "->video_quality_quick_menu_advanced_menu_description:I" in body):
        if "static" in flags and desc.split(")", 1)[-1].startswith("[L"):
            labels.append("Video quality / videoQualityMenuOptionsMethodMatch resource anchor")

    quality_title_id = resource_ids.get("video_quality_bottom_sheet_list_fragment_title")
    if quality_title_id and (quality_title_id in body or "->video_quality_bottom_sheet_list_fragment_title:I" in body) and {"public", "final"}.issubset(flags):
        labels.append("Video quality / videoQualityMenuViewInflateMethodMatch resource anchor")

    # Shared video quality changed hook.
    if (
        {"public", "final"}.issubset(flags)
        and desc.startswith("(L")
        and desc.endswith(")L")
        and "check-cast" in body
        and "if-ne" in body
        and "new-instance" in body
        and "iget" in body
    ):
        labels.append("Video quality / videoQualityChangedMethodMatch structural candidate")

    # Seekbar: tap-to-seek and slide-to-seek fingerprints.
    if (
        method.name == "onTouchEvent"
        and {"public", "final"}.issubset(flags)
        and desc == "(Landroid/view/MotionEvent;)Z"
        and ("0x7fffffff" in body or "2147483647" in body)
        and "Landroid/graphics/Point;-><init>(II)V" in body
        and "Lj$/util/Optional;->of(Ljava/lang/Object;)Lj$/util/Optional;" in body
        and "Lj$/util/Optional;" in body
        and "iput-object" in body
    ):
        labels.append("Seekbar / tapToSeekMethodMatch")

    if (
        {"private", "final"}.issubset(flags)
        and desc == "(Landroid/view/View;F)V"
        and ("67108864" in body or "0x4000000" in body)
        and all(token in body for token in ("invoke-virtual", "move-result", "if-eqz", "goto/16"))
    ):
        labels.append("Seekbar / slideToSeekMethodMatch")

    legacy_fast_forward_hex = hex(45411330)
    if (
        desc == "()Z"
        and "move-result" in body
        and (legacy_fast_forward_hex in body or "45411330" in body)
    ):
        labels.append("Seekbar / disableFastForwardLegacyMethodMatch")

    if (
        "NextGenWatchLayout" in method.owner
        and {"public", "final"}.issubset(flags)
        and desc == "()Z"
        and all(token in body for token in ("if-eqz", "invoke-virtual", "move-result"))
        and len(method.lines) > 30
    ):
        labels.append("Seekbar / disableFastForwardGestureMethodMatch candidate")

    if (
        {"public", "final"}.issubset(flags)
        and desc == "()Z"
        and (hex(45691569) in body or "45691569" in body)
    ):
        labels.append("Seekbar / fullscreenLargeSeekbarFeatureFlagMethodMatch")

    if "timed_markers_width" in body and desc.endswith(")V"):
        labels.append("Seekbar / seekbarMethod")

    # The official LithoFilterPatch requires this exact UPB converter feature flag.
    litho_converter_flag = hex(45419603)
    if desc.split(")", 1)[-1].startswith("L") and (
        litho_converter_flag in body or "45419603" in body
    ):
        labels.append("Litho dependency / lithoConverterBufferUpbFeatureFlagMethodMatch")

    if (
        method.name == "toString"
        and desc == "()Ljava/lang/String;"
        and "ConversionContext{" in body
        and "identifierProperty=" in body
        and "widthConstraint=" in body
        and "heightConstraint=" in body
    ):
        labels.append("Litho dependency / conversionContextToStringMethod")

    if (
        "LithoRVSLCBinder" in method.owner
        and {"public", "constructor"}.issubset(flags)
        and all(opcode in body for opcode in ("check-cast", "new-instance", "invoke-direct", "invoke-virtual"))
    ):
        labels.append("Playback speed dependency / recyclerViewTreeObserverMethodMatch")

    if "Element missing correct type extension" in body or "Element missing type" in body:
        labels.append("Litho dependency / componentCreateMethod candidate")

    if "EmptyComponent" in body and desc.endswith(")V") is False:
        labels.append("Litho dependency / emptyComponentMethod candidate")

    if "primary_image" in body and "Ljava/lang/String;" in desc:
        labels.append("Litho dependency / accessibilityIdMethodMatch candidate")

    # Theme: exact Litho path/paint same-owner sequence.
    if (
        method.name == "onBoundsChange"
        and {"protected", "final"}.issubset(flags)
        and desc == "(Landroid/graphics/Rect;)V"
        and re.search(
            r"iput-object\s+[^,]+,\s*[^,]+,\s*" + re.escape(method.owner) + r"->[^:]+:Landroid/graphics/Path;",
            body,
        )
        and re.search(
            r"iget-object\s+[^,]+,\s*[^,]+,\s*" + re.escape(method.owner) + r"->[^:]+:Landroid/graphics/Paint;",
            body,
        )
        and "Landroid/graphics/Paint;->setColor(I)V" in body
    ):
        labels.append("Theme / lithoOnBoundsChangeMethodMatch")

    # Seekbar color resource anchors, kept separate from Video quality resources.
    for name in (
        "inline_time_bar_played_not_highlighted_color",
        "inline_time_bar_colorized_bar_played_color_dark",
        "reel_time_bar_played_color",
        "inline_time_bar_live_seekable_range",
        "ytStaticBrandRed",
        "yt_youtube_magenta",
    ):
        rid = resource_ids.get(name)
        if rid and rid in body:
            labels.append("Theme / SeekbarColorPatch resource " + name)

    if (
        {"public", "static"}.issubset(flags)
        and desc == "(FFFF[IF)Landroid/graphics/LinearGradient;"
        and "Landroid/graphics/LinearGradient;" in body
    ):
        labels.append("Theme / lithoLinearGradientMethod")
    return labels




def url_redirect_candidate(method: Method) -> dict | None:
    """Return a report-only candidate for YouTube redirect URL handling.

    This deliberately does not identify a patchable target by itself. It ranks
    methods combining YouTube redirect literals with Uri parsing/query handling,
    so reviewers can distinguish sharing-link code from account/deep-link code.
    """
    body = method.text
    lowered = body.lower()
    evidence: list[str] = []
    score_value = 0

    redirect_literals = []
    for line in method.lines:
        if not line.strip().startswith("const-string"):
            continue
        literal = line.split(",", 1)[-1].strip()
        if any(token in literal.lower() for token in (
            "redirect", "redir_token", "youtube.com/redirect", "youtube.com/attribution_link",
        )):
            redirect_literals.append(literal)
    if redirect_literals:
        evidence.append("redirect-related string literal")
        score_value += 8 if any("/redirect" in item.lower() for item in redirect_literals) else 5

    if "Landroid/net/Uri;->parse(Ljava/lang/String;)Landroid/net/Uri;" in body:
        evidence.append("Uri.parse(String)")
        score_value += 4
    if "Landroid/net/Uri;->getQueryParameter(Ljava/lang/String;)Ljava/lang/String;" in body:
        evidence.append("Uri.getQueryParameter(String)")
        score_value += 4
    if "Landroid/net/Uri;->getQueryParameters(Ljava/lang/String;)Ljava/util/Set;" in body:
        evidence.append("Uri.getQueryParameters(String)")
        score_value += 3
    if "Landroid/net/Uri;->getPath()Ljava/lang/String;" in body:
        evidence.append("Uri.getPath()")
        score_value += 1
    if "youtube.com" in lowered or "youtubei" in lowered:
        evidence.append("YouTube host or API literal")
        score_value += 2
    if "android.intent.action.view" in lowered or "action_view" in lowered:
        evidence.append("ACTION_VIEW navigation")
        score_value += 1
    if not redirect_literals:
        # Generic URI parsing is too broad; require a specific combination
        # that could represent the newer YouTube redirect path.
        if not (
            "Landroid/net/Uri;->parse(Ljava/lang/String;)Landroid/net/Uri;" in body
            and "Landroid/net/Uri;->getQueryParameter(Ljava/lang/String;)Ljava/lang/String;" in body
            and ("youtube.com" in lowered or "redir_token" in lowered)
        ):
            return None
    if score_value < 5:
        return None

    return {
        "owner": method.owner,
        "path": method.path,
        "declaration": method.declaration,
        "flags": method.flags,
        "name": method.name,
        "descriptor": method.descriptor,
        "body_lines": len(method.lines),
        "score": score_value,
        "evidence": evidence,
        "redirect_string_literals": redirect_literals[:20],
        "snippet": method.lines[:300],
    }


def add_top_candidate(rows: list[dict], candidate: dict, limit: int = 25) -> None:
    rows.append(candidate)
    rows.sort(key=lambda row: (-row["score"], row["path"], row["declaration"]))
    if len(rows) > limit:
        rows.pop()


VIDEO_LENGTH_MATCHER_OPCODES = (
    "move-result-wide", "cmp-long", "if-lez", "iget-object",
    "check-cast", "invoke-virtual", "move-result-wide", "goto",
    "invoke-virtual", "move-result-wide", "const/4", "invoke-virtual",
)


def instruction_opcodes(method: Method) -> list[tuple[str, int]]:
    """Return executable smali opcodes and their source line indices."""
    result = []
    for line_index, line in enumerate(method.lines):
        stripped = line.strip()
        if not stripped or stripped.startswith((".", ":", "#")):
            continue
        opcode = stripped.split(None, 1)[0]
        if re.fullmatch(r"[a-z][a-z0-9_/-]*", opcode):
            result.append((opcode, line_index))
    return result


def find_video_length_method_candidates(methods: list[Method]) -> dict:
    """Resolve the exact same-class method sequence used by VideoInformationPatch."""
    parent_methods = [
        method for method in methods
        if "timed_markers_width" in method.text and method.descriptor.endswith(")V")
    ]
    owners = sorted({method.owner for method in parent_methods})
    candidates = []
    near_matches = []
    class_methods = [method for method in methods if method.owner in owners]
    for method in class_methods:
        opcodes = instruction_opcodes(method)
        values = [opcode for opcode, _ in opcodes]
        width = len(VIDEO_LENGTH_MATCHER_OPCODES)
        for start in range(0, len(values) - width + 1):
            if tuple(values[start:start + width]) != VIDEO_LENGTH_MATCHER_OPCODES:
                continue
            line_index = opcodes[start][1]
            candidates.append({
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "flags": method.flags,
                "descriptor": method.descriptor,
                "class_method_count": method.class_method_count,
                "opcode_sequence_start_index": start,
                "smali_source_line_index": line_index,
                "snippet": method.lines[max(0, line_index - 5):line_index + 20],
            })

        # Find the longest ordered subsequence of the upstream opcode chain
        # in each method. This is diagnostic only, not an automatic match.
        dp = [0] * (width + 1)
        matched_positions = [[] for _ in range(width + 1)]
        for index, opcode in enumerate(values):
            for pattern_index in range(width - 1, -1, -1):
                if opcode == VIDEO_LENGTH_MATCHER_OPCODES[pattern_index] and dp[pattern_index] + 1 > dp[pattern_index + 1]:
                    dp[pattern_index + 1] = dp[pattern_index] + 1
                    matched_positions[pattern_index + 1] = matched_positions[pattern_index] + [index]
        score = dp[width]
        if score >= 6:
            matched_instruction_indices = matched_positions[score]
            source_indices = [opcodes[index][1] for index in matched_instruction_indices]
            near_matches.append({
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "flags": method.flags,
                "descriptor": method.descriptor,
                "class_method_count": method.class_method_count,
                "matched_opcode_count": score,
                "required_opcode_count": width,
                "matched_upstream_opcodes": [
                    VIDEO_LENGTH_MATCHER_OPCODES[
                        next((i for i, candidate in enumerate(VIDEO_LENGTH_MATCHER_OPCODES)
                              if candidate == opcodes[index][0]), 0)
                    ]
                    for index in matched_instruction_indices
                ],
                "matched_smali_source_line_indices": source_indices,
                "matched_contexts": [
                    {
                        "pattern_index": pattern_index,
                        "opcode": opcodes[instruction_index][0],
                        "source_line_index": opcodes[instruction_index][1],
                        "context": method.lines[
                            max(0, opcodes[instruction_index][1] - 5):
                            min(len(method.lines), opcodes[instruction_index][1] + 6)
                        ],
                    }
                    for pattern_index, instruction_index in enumerate(matched_instruction_indices)
                ],
                "last_match_instruction_index": matched_instruction_indices[-1],
                "injection_register_instruction_index": (
                    matched_instruction_indices[-1] - 2
                    if matched_instruction_indices[-1] >= 2 else None
                ),
                "injection_register_instruction": (
                    method.lines[opcodes[matched_instruction_indices[-1] - 2][1]].strip()
                    if matched_instruction_indices[-1] >= 2 else None
                ),
                "final_match_instruction_window": [
                    {
                        "instruction_index": index,
                        "opcode": opcodes[index][0],
                        "source_line_index": opcodes[index][1],
                        "instruction": method.lines[opcodes[index][1]].strip(),
                    }
                    for index in range(
                        max(0, matched_instruction_indices[-1] - 5),
                        min(len(opcodes), matched_instruction_indices[-1] + 4),
                    )
                ],
                "snippet": method.lines[
                    max(0, opcodes[matched_instruction_indices[0]][1] - 8):
                    min(len(method.lines), opcodes[matched_instruction_indices[-1]][1] + 12)
                ],
            })

    near_matches.sort(
        key=lambda row: (-row["matched_opcode_count"], row["path"], row["declaration"])
    )
    return {
        "upstream_parent_anchor": "timed_markers_width",
        "upstream_child_opcode_sequence": list(VIDEO_LENGTH_MATCHER_OPCODES),
        "parent_methods": [
            {
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "descriptor": method.descriptor,
                "class_method_count": method.class_method_count,
                "snippet": method.lines[:180],
            }
            for method in parent_methods
        ],
        "parent_owner_classes": owners,
        "parent_owner_class_method_inventory": [
            {
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "flags": method.flags,
                "descriptor": method.descriptor,
                "class_method_count": method.class_method_count,
                "body_lines": len(method.lines),
                "opcode_count": len(instruction_opcodes(method)),
            }
            for method in class_methods
        ],
        "candidates_same_parent_owner": candidates,
        "candidate_count": len(candidates),
        "near_matches_same_parent_owner": near_matches[:15],
    }


def find_video_length_dependency_methods(
    methods: list[Method], candidate_report: dict, decoded_root: Path
) -> dict:
    """Resolve long/boolean methods called by ordered near-match seekbar methods."""
    candidate_keys = {
        (row["owner"], row["declaration"])
        for row in candidate_report.get("near_matches_same_parent_owner", [])[:10]
    }
    invoke_re = re.compile(
        r"(?P<owner>L[^,\s{}]+;)->(?P<name>[^\s(]+)(?P<descriptor>\(.*)$"
    )
    targets: dict[tuple[str, str, str], list[dict]] = {}
    candidate_rows = []
    for method in methods:
        if (method.owner, method.declaration) not in candidate_keys:
            continue
        candidate_rows.append({
            "owner": method.owner,
            "path": method.path,
            "declaration": method.declaration,
            "descriptor": method.descriptor,
            "body_lines": len(method.lines),
        })
        for line_number, line in enumerate(method.lines, 1):
            stripped = line.strip()
            if not stripped.startswith("invoke-"):
                continue
            match = invoke_re.search(stripped)
            if not match:
                continue
            owner = match.group("owner")
            name = match.group("name")
            descriptor = match.group("descriptor")
            return_type = descriptor.split(")", 1)[-1]
            if return_type not in {"J", "Z"}:
                continue
            key = (owner, name, descriptor)
            targets.setdefault(key, []).append({
                "caller_owner": method.owner,
                "caller_declaration": method.declaration,
                "line_in_method": line_number,
                "instruction": stripped,
            })

    definitions = []
    for owner, name, descriptor in sorted(targets):
        matches = [
            method for method in methods
            if (method.owner, method.name, method.descriptor) == (owner, name, descriptor)
        ]
        definitions.append({
            "target": f"{owner}->{name}{descriptor}",
            "return_type": descriptor.split(")", 1)[-1],
            "call_sites": targets[(owner, name, descriptor)],
            "definition_count": len(matches),
            "definitions": [
                {
                    "owner": method.owner,
                    "path": method.path,
                    "declaration": method.declaration,
                    "flags": method.flags,
                    "descriptor": method.descriptor,
                    "body_lines": len(method.lines),
                    "snippet": method.lines[:400],
                }
                for method in matches[:4]
            ],
        })

    owner_metadata = {}
    for owner in sorted({key[0] for key in targets}):
        source_method = next((method for method in methods if method.owner == owner), None)
        if source_method is None:
            continue
        source_path = decoded_root / source_method.path
        if not source_path.is_file():
            continue
        try:
            source_lines = source_path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        owner_metadata[owner] = {
            "path": source_method.path,
            "class_header_and_fields": [
                line.strip() for line in source_lines
                if line.startswith((".class ", ".super ", ".implements ", ".field "))
            ][:120],
        }

    return {
        "scope": "direct invoke targets returning long (J) or boolean (Z) from ordered near-match methods; report-only",
        "candidate_methods": candidate_rows,
        "referenced_method_definitions": definitions,
        "referenced_owner_metadata": owner_metadata,
    }


def find_video_length_interface_implementations(
    methods: list[Method], dependency_report: dict, decoded_root: Path
) -> dict:
    """Resolve concrete class methods for interface calls made by duration dependencies."""
    owner_metadata = dependency_report.get("referenced_owner_metadata", {})
    interface_owners = set()
    for owner, metadata in owner_metadata.items():
        class_line = next(
            (line for line in metadata.get("class_header_and_fields", [])
             if line.startswith(".class ")),
            "",
        )
        if "interface" in class_line.split():
            interface_owners.add(owner)

    invoke_re = re.compile(
        r"(?P<owner>L[^,\s{}]+;)->(?P<name>[^\s(]+)(?P<descriptor>\(.*)$"
    )
    interface_targets: dict[tuple[str, str, str], list[dict]] = {}
    for dependency in dependency_report.get("referenced_method_definitions", []):
        for definition in dependency.get("definitions", []):
            for line_number, line in enumerate(definition.get("snippet", []), 1):
                stripped = line.strip()
                if not stripped.startswith("invoke-"):
                    continue
                match = invoke_re.search(stripped)
                if not match or match.group("owner") not in interface_owners:
                    continue
                key = (match.group("owner"), match.group("name"), match.group("descriptor"))
                interface_targets.setdefault(key, []).append({
                    "dependency_target": dependency["target"],
                    "dependency_method": definition.get("declaration"),
                    "line_in_method": line_number,
                    "instruction": stripped,
                })

    implementers: dict[str, set[str]] = {owner: set() for owner in interface_owners}
    class_re = re.compile(r"^\.class\s+.*?\s(L[^\s]+;)")
    for path in sorted(decoded_root.glob("smali*/**/*.smali")):
        try:
            header = path.read_text(encoding="utf-8", errors="replace").splitlines()[:80]
        except OSError:
            continue
        class_match = next(
            (class_re.match(line) for line in header
             if line.startswith(".class ") and class_re.match(line)),
            None,
        )
        if class_match is None:
            continue
        class_owner = class_match.group(1)
        implemented = {
            line.split(None, 1)[1].strip()
            for line in header if line.startswith(".implements ")
        }
        for interface_owner in interface_owners.intersection(implemented):
            implementers[interface_owner].add(class_owner)

    methods_by_owner: dict[str, list[Method]] = {}
    for method in methods:
        if method.owner in {owner for values in implementers.values() for owner in values}:
            methods_by_owner.setdefault(method.owner, []).append(method)

    resolved = []
    for interface_owner, name, descriptor in sorted(interface_targets):
        owners = sorted(implementers.get(interface_owner, set()))
        matches = [
            method
            for class_owner in owners
            for method in methods_by_owner.get(class_owner, [])
            if method.name == name and method.descriptor == descriptor
        ]
        resolved.append({
            "interface_target": f"{interface_owner}->{name}{descriptor}",
            "call_sites": interface_targets[(interface_owner, name, descriptor)],
            "implementer_classes": owners,
            "implementation_count": len(matches),
            "implementations": [
                {
                    "owner": method.owner,
                    "path": method.path,
                    "declaration": method.declaration,
                    "flags": method.flags,
                    "descriptor": method.descriptor,
                    "snippet": method.lines[:240],
                }
                for method in matches[:12]
            ],
        })

    return {
        "scope": "interface calls inside resolved video-length dependency methods; concrete overrides only",
        "interface_owners": sorted(interface_owners),
        "referenced_interface_methods": resolved,
    }



def find_video_length_context_report(methods: list[Method], decoded_root: Path) -> dict:
    """Trace seekbar duration-related callers and timeline fields; analysis only."""
    traced_owners = {"Larcm;", "Larco;", "Larct;", "Larcy;"}
    seekbar_owner = "Ljol;"
    invoke_re = re.compile(
        r"(?P<owner>L[^,\s{}]+;)->(?P<name>[^\s(]+)(?P<descriptor>\(.*)$"
    )
    field_re = re.compile(r"(?P<owner>L[^,\s]+;)->(?P<field>[A-Za-z0-9_$]+):(?P<type>[JZ])")
    call_sites: list[dict] = []
    field_uses: dict[str, dict] = {}
    calls_by_seekbar_method: dict[str, int] = {}
    max_call_sites = 800

    def executable(line: str) -> bool:
        stripped = line.strip()
        return bool(stripped) and not stripped.startswith((".", ":", "#"))

    trace_markers = tuple(owner + "->" for owner in traced_owners)
    for method in methods:
        if not any(marker in line for marker in trace_markers for line in method.lines):
            continue
        executable_indexes = [
            index for index, line in enumerate(method.lines) if executable(line)
        ]
        position_by_line = {line_index: pos for pos, line_index in enumerate(executable_indexes)}

        for line_index, line in enumerate(method.lines):
            stripped = line.strip()
            field_match = field_re.search(stripped)
            if field_match and field_match.group("owner") in traced_owners:
                field_owner = field_match.group("owner")
                owner_field = field_match.group("field")
                field_type = field_match.group("type")
                key = field_owner + "->" + owner_field + ":" + field_type
                row = field_uses.setdefault(key, {
                    "owner": field_owner,
                    "field": owner_field,
                    "type": field_type,
                    "read_count": 0,
                    "write_count": 0,
                    "other_reference_count": 0,
                    "samples": [],
                })
                if stripped.startswith(("iget", "sget")):
                    row["read_count"] += 1
                    access = "read"
                elif stripped.startswith(("iput", "sput")):
                    row["write_count"] += 1
                    access = "write"
                else:
                    row["other_reference_count"] += 1
                    access = "reference"
                if len(row["samples"]) < 120:
                    row["samples"].append({
                        "access": access,
                        "caller_owner": method.owner,
                        "caller_declaration": method.declaration,
                        "path": method.path,
                        "source_line_index": line_index,
                        "instruction": stripped,
                        "context": method.lines[max(0, line_index - 3):min(len(method.lines), line_index + 4)],
                    })

            if not stripped.startswith("invoke-"):
                continue
            match = invoke_re.search(stripped)
            if not match:
                continue
            target_owner = match.group("owner")
            if target_owner not in traced_owners:
                continue
            descriptor = match.group("descriptor")
            return_type = descriptor.split(")", 1)[-1]
            if return_type not in {"J", "Z"}:
                continue

            pos = position_by_line.get(line_index)
            following = executable_indexes[pos + 1:pos + 19] if pos is not None else []
            following_instructions = [method.lines[index].strip() for index in following]
            result_instruction = following_instructions[0] if following_instructions else None
            result_register = None
            result_kind = None
            if result_instruction:
                result_match = re.match(r"(move-result-wide|move-result)\s+([vp]\d+)", result_instruction)
                if result_match:
                    result_kind, result_register = result_match.groups()

            register_uses = []
            if result_register:
                register_index = int(result_register[1:])
                partner = result_register[0] + str(register_index + 1) if result_kind == "move-result-wide" else None
                for instruction in following_instructions[1:]:
                    if re.search(rf"(?<![A-Za-z0-9_]){re.escape(result_register)}(?![A-Za-z0-9_])", instruction) or (
                        partner and re.search(rf"(?<![A-Za-z0-9_]){re.escape(partner)}(?![A-Za-z0-9_])", instruction)
                    ):
                        register_uses.append(instruction)
                    if len(register_uses) >= 12:
                        break

            row = {
                "target": target_owner + "->" + match.group("name") + descriptor,
                "return_type": return_type,
                "caller_owner": method.owner,
                "caller_declaration": method.declaration,
                "caller_path": method.path,
                "source_line_index": line_index,
                "invoke_instruction": stripped,
                "result_instruction": result_instruction,
                "result_register": result_register,
                "result_register_kind": result_kind,
                "subsequent_instructions": following_instructions[:18],
                "result_register_uses": register_uses,
                "context": method.lines[max(0, line_index - 5):min(len(method.lines), line_index + 13)],
            }
            if len(call_sites) < max_call_sites:
                call_sites.append(row)
            if method.owner == seekbar_owner:
                key = method.declaration
                calls_by_seekbar_method[key] = calls_by_seekbar_method.get(key, 0) + 1

    class_metadata: dict[str, list[str]] = {}
    for owner in sorted(traced_owners | {seekbar_owner}):
        source_method = next((method for method in methods if method.owner == owner), None)
        if source_method is None:
            continue
        source_path = decoded_root / source_method.path
        if not source_path.is_file():
            continue
        try:
            source_lines = source_path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        class_metadata[owner] = [
            line.strip() for line in source_lines
            if line.startswith((".class ", ".super ", ".implements ", ".field "))
        ][:240]

    target_definitions = []
    for method in methods:
        if method.owner not in traced_owners:
            continue
        return_type = method.descriptor.split(")", 1)[-1]
        if return_type not in {"J", "Z"}:
            continue
        if len(target_definitions) >= 160:
            break
        target_definitions.append({
            "owner": method.owner,
            "path": method.path,
            "declaration": method.declaration,
            "descriptor": method.descriptor,
            "body_lines": len(method.lines),
            "snippet": method.lines[:240],
        })

    timeline_field_mutators: dict[tuple[str, str, str], dict] = {}
    for method in methods:
        write_instructions = []
        for line_index, line in enumerate(method.lines):
            stripped = line.strip()
            field_match = field_re.search(stripped)
            if (
                field_match
                and field_match.group("owner") == "Larco;"
                and field_match.group("type") == "J"
                and stripped.startswith(("iput-wide", "sput-wide"))
            ):
                write_instructions.append({
                    "source_line_index": line_index,
                    "instruction": stripped,
                })
        if not write_instructions:
            continue
        key = (method.owner, method.name, method.descriptor)
        timeline_field_mutators[key] = {
            "target": method.owner + "->" + method.name + method.descriptor,
            "owner": method.owner,
            "path": method.path,
            "declaration": method.declaration,
            "descriptor": method.descriptor,
            "write_instructions": write_instructions,
            "snippet": method.lines[:800],
        }

    mutator_invoke_re = re.compile(
        r"(?P<owner>L[^,\s{}]+;)->(?P<name>[^\s(]+)(?P<descriptor>\(.*)$"
    )
    timeline_field_mutator_call_sites: dict[str, list[dict]] = {
        row["target"]: [] for row in timeline_field_mutators.values()
    }
    mutator_targets = set(timeline_field_mutator_call_sites)
    for method in methods:
        for line_index, line in enumerate(method.lines):
            stripped = line.strip()
            if not stripped.startswith("invoke-"):
                continue
            match = mutator_invoke_re.search(stripped)
            if not match:
                continue
            target = match.group("owner") + "->" + match.group("name") + match.group("descriptor")
            if target not in mutator_targets:
                continue
            rows = timeline_field_mutator_call_sites[target]
            if len(rows) < 80:
                rows.append({
                    "caller_owner": method.owner,
                    "caller_declaration": method.declaration,
                    "caller_path": method.path,
                    "source_line_index": line_index,
                    "instruction": stripped,
                    "context": method.lines[max(0, line_index - 5):min(len(method.lines), line_index + 9)],
                })

    ordered_fields = sorted(
        field_uses.values(),
        key=lambda row: (-(row["read_count"] + row["write_count"] + row["other_reference_count"]), row["field"]),
    )
    seekbar_long_methods = [
        {
            "owner": method.owner,
            "path": method.path,
            "declaration": method.declaration,
            "descriptor": method.descriptor,
            "body_lines": len(method.lines),
            "snippet": method.lines[:320],
        }
        for method in methods
        if method.owner == seekbar_owner and method.descriptor.split(")", 1)[-1] == "J"
    ]
    return {
        "scope": "report-only trace of Ljol seekbar calls, Larcm/Larco/Larct/Larcy long/boolean methods, and timeline-owner J/Z field references",
        "seekbar_owner_method_count": sum(1 for method in methods if method.owner == seekbar_owner),
        "seekbar_methods_with_traced_calls": calls_by_seekbar_method,
        "relevant_call_site_count": len(call_sites),
        "relevant_call_sites": call_sites,
        "timeline_field_count": len(ordered_fields),
        "timeline_field_usage": ordered_fields,
        "timeline_field_mutators": list(timeline_field_mutators.values()),
        "timeline_field_mutator_call_sites": timeline_field_mutator_call_sites,
        "seekbar_long_return_method_definitions": seekbar_long_methods,
        "target_owner_class_metadata": class_metadata,
        "target_owner_long_boolean_method_definitions": target_definitions,
        "not_proven": [
            "semantic meaning of Larco fields is not inferred from names or arithmetic alone",
            "a register use is contextual evidence, not full control-flow or SSA proof",
            "no patch target is selected and no APK is modified",
        ],
    }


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

    public_resources = parse_public_resources(args.decoded_root)
    r_class_resources = parse_r_class_resources(args.decoded_root)
    resources = merge_resources(public_resources, r_class_resources)
    resource_ids_by_group = {
        group: {
            name: rid
            for name in names
            for values in resources.values()
            if (rid := values.get(name))
        }
        for group, names in RESOURCE_NAMES.items()
    }
    all_resource_ids = {
        name: rid
        for resource_map in resource_ids_by_group.values()
        for name, rid in resource_map.items()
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
    fingerprint_matches: dict[str, list[dict]] = {}
    url_redirect_candidates: list[dict] = []
    url_redirect_candidate_count = 0
    redirect_pattern_owner = "Lbrpx;"
    redirect_pattern_owner_methods: list[dict] = []
    redirect_pattern_call_sites: list[dict] = []
    dependency_flag_candidates: list[dict] = []
    method_count = 0
    for method in parse_methods(args.decoded_root):
        method_count += 1
        body = method.text
        if method.owner == redirect_pattern_owner and len(redirect_pattern_owner_methods) < 100:
            redirect_pattern_owner_methods.append({
                "owner": method.owner,
                "path": method.path,
                "declaration": method.declaration,
                "flags": method.flags,
                "descriptor": method.descriptor,
                "snippet": method.lines[:500],
            })
        for instruction_index, instruction in enumerate(method.lines):
            stripped_instruction = instruction.strip()
            if redirect_pattern_owner + "->" in stripped_instruction and len(redirect_pattern_call_sites) < 500:
                redirect_pattern_call_sites.append({
                    "caller_owner": method.owner,
                    "caller_path": method.path,
                    "caller_declaration": method.declaration,
                    "instruction_index": instruction_index,
                    "instruction": stripped_instruction,
                    "snippet": method.lines[max(0, instruction_index - 10):min(len(method.lines), instruction_index + 18)],
                    "caller_full_method": method.lines[:2000],
                })
        redirect_candidate = url_redirect_candidate(method)
        if redirect_candidate is not None:
            url_redirect_candidate_count += 1
            add_top_candidate(url_redirect_candidates, redirect_candidate, limit=100)
        id_hits_by_group = {
            group: [name for name, rid in resource_map.items() if rid in body]
            for group, resource_map in resource_ids_by_group.items()
        }
        for group in groups:
            points, evidence = score(method, group)
            scoped_hits = id_hits_by_group.get(group, [])
            if group in ("video_quality", "seekbar", "theme_and_seekbar_color"):
                evidence.extend("resource ID reference: " + name for name in scoped_hits)
                points += len(scoped_hits)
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
                "snippet": method.lines[:180],
            }
            add_top_candidate(groups[group], row)
        if hex(45419603) in body or "45419603" in body:
            if len(dependency_flag_candidates) < 100:
                return_type = method.descriptor.split(")", 1)[-1]
                dependency_flag_candidates.append({
                    "owner": method.owner,
                    "path": method.path,
                    "declaration": method.declaration,
                    "descriptor": method.descriptor,
                    "return_type": return_type,
                    "return_type_matches_official_prefix_L": return_type.startswith("L"),
                    "flags": method.flags,
                    "snippet": method.lines[:240],
                })
        labels = exact_fingerprint_labels(method, all_resource_ids)
        for label in labels:
            rows = fingerprint_matches.setdefault(label, [])
            if len(rows) < 12:
                rows.append({
                    "owner": method.owner,
                    "path": method.path,
                    "declaration": method.declaration,
                    "flags": method.flags,
                    "descriptor": method.descriptor,
                    "body_lines": len(method.lines),
                    "snippet": method.lines[:600],
                })
        for anchor in literal_anchors:
            if anchor in body and len(occurrences[anchor]) < 100:
                occurrences[anchor].append({
                    "owner": method.owner,
                    "path": method.path,
                    "declaration": method.declaration,
                    "descriptor": method.descriptor,
                    "flags": method.flags,
                    "snippet": method.lines[:250],
                })

    # The official VideoIdPatch resolves getVideoIdMethodMatch on the
    # immutable ClassDef selected by videoIdParentMethodMatch. Global matches
    # are insufficient, so emit every method in each parent-owner class and
    # mark which methods satisfy the child fingerprint in that same owner.
    video_id_parent_rows = fingerprint_matches.get("Video ID / videoIdParentMethodMatch", [])
    video_id_parent_owners = sorted({row["owner"] for row in video_id_parent_rows})
    video_id_parent_owner_classes: dict[str, list[dict]] = {
        owner: [] for owner in video_id_parent_owners
    }
    for method in parse_methods(args.decoded_root):
        if method.owner not in video_id_parent_owner_classes:
            continue
        labels = exact_fingerprint_labels(method, all_resource_ids)
        relevant = [
            line.strip() for line in method.lines
            if any(token in line for token in (
                "invoke-interface", "Ljava/lang/String;", "Ljava/util/Map;->put",
                "move-result-object", "return-void", "videoId", "video_id",
                "watchEndpoint", "playerResponse", "getVideoId",
            ))
        ]
        video_id_parent_owner_classes[method.owner].append({
            "owner": method.owner,
            "path": method.path,
            "declaration": method.declaration,
            "flags": method.flags,
            "descriptor": method.descriptor,
            "class_method_count": method.class_method_count,
            "body_lines": len(method.lines),
            "matches_getVideoIdMethodMatch": (
                "Video ID / getVideoIdMethodMatch" in labels
                or "Video ID / getVideoIdMethodMatch 21.39.525 current-ID state" in labels
            ),
            "relevant_instruction_lines": relevant[:160],
            "snippet": method.lines[:240],
        })

    # Resolve call sites and class metadata for plausible Video ID paths.
    # This is still report-only: call graph evidence must be reviewed before
    # changing the upstream hook semantics.
    video_id_reference_targets = [
        "Larca;->p(Larst;)[Lbtqh;",
        "Larca;->j(Laqmi;)V",
        "Larca;->q(Ljava/lang/String;Lasdb;)V",
        "Lapni;->e(Lapnh;)V",
        "Ljmo;->h(Laqmi;)V",
        "Ljmo;->kw(Lgfi;)V",
        "Lncm;->l(Lapjs;)V",
    ]
    video_id_call_sites: dict[str, list[dict]] = {
        target: [] for target in video_id_reference_targets
    }
    for method in parse_methods(args.decoded_root):
        for line_number, line in enumerate(method.lines, 1):
            if "->" not in line:
                continue
            for target in video_id_reference_targets:
                if target in line and len(video_id_call_sites[target]) < 80:
                    video_id_call_sites[target].append({
                        "caller_owner": method.owner,
                        "caller_declaration": method.declaration,
                        "caller_path": method.path,
                        "line_in_method": line_number,
                        "instruction": line.strip(),
                    })

    video_id_class_metadata: dict[str, dict] = {}
    for owner in sorted(set(video_id_parent_owners) | {"Lapni;", "Ljmo;", "Lncm;"}):
        methods_for_owner = (
            video_id_parent_owner_classes.get(owner, [])
        )
        source_path = next(
            (args.decoded_root / item["path"] for item in methods_for_owner),
            None,
        )
        if source_path is None:
            for method in parse_methods(args.decoded_root):
                if method.owner == owner:
                    source_path = args.decoded_root / method.path
                    break
        if source_path is None or not source_path.is_file():
            continue
        try:
            source_lines = source_path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        metadata_lines = [
            line.strip() for line in source_lines
            if line.startswith((".class ", ".super ", ".implements ", ".field "))
        ]
        video_id_class_metadata[owner] = {
            "path": str(source_path.relative_to(args.decoded_root)),
            "header_and_fields": metadata_lines[:180],
        }

    feature_resources = []
    wanted = set().union(*RESOURCE_NAMES.values())
    for rtype, values in sorted(resources.items()):
        for name, rid in sorted(values.items()):
            if name in wanted:
                feature_resources.append({"type": rtype, "name": name, "id": rid})
    all_methods = list(parse_methods(args.decoded_root))
    video_length_method_candidates = find_video_length_method_candidates(all_methods)
    video_length_dependency_methods = find_video_length_dependency_methods(
        all_methods, video_length_method_candidates, args.decoded_root
    )
    video_length_interface_implementations = find_video_length_interface_implementations(
        all_methods, video_length_dependency_methods, args.decoded_root
    )
    video_length_context_report = find_video_length_context_report(
        all_methods, args.decoded_root
    )
    report = {
        "report_schema_version": 3,
        "source_policy": "candidate discovery only; no automatic patch application",
        "official_patch_source": OFFICIAL_SOURCE,
        "stock_apk": args.stock_apk.name,
        "stock_apk_sha256": actual_hash,
        "smali_method_count": method_count,
        "public_resource_count": sum(len(values) for values in public_resources.values()),
        "r_class_resource_count": sum(len(values) for values in r_class_resources.values()),
        "feature_resources": feature_resources,
        "fingerprint_matches": fingerprint_matches,
        "redirect_pattern_class_usage": {
            "target_owner": redirect_pattern_owner,
            "owner_method_count": len(redirect_pattern_owner_methods),
            "owner_methods": redirect_pattern_owner_methods,
            "reference_call_site_count": len(redirect_pattern_call_sites),
            "reference_call_sites": redirect_pattern_call_sites,
            "interpretation": "Class and call-site inventory only. Review every use to establish whether a redirect pattern is used for YouTube sharing URLs or an unrelated redirect path."
        },
        "url_redirect_candidate_audit": {
            "scope": "report-only candidates combining YouTube redirect literals and Android Uri handling; no compatibility or hook-safety conclusion",
            "candidate_count": url_redirect_candidate_count,
            "top_candidates": url_redirect_candidates,
        },
        "video_id_parent_owner_classes": video_id_parent_owner_classes,
        "video_id_class_metadata": video_id_class_metadata,
        "video_id_call_sites": video_id_call_sites,
        "video_id_child_candidates_same_parent_owner": {
            owner: [
                method["declaration"]
                for method in methods
                if method["matches_getVideoIdMethodMatch"]
            ]
            for owner, methods in video_id_parent_owner_classes.items()
        },
        "video_length_method_candidates": video_length_method_candidates,
        "video_length_dependency_methods": video_length_dependency_methods,
        "video_length_interface_implementations": video_length_interface_implementations,
        "video_length_context_report": video_length_context_report,
        "candidate_limit_per_group": 25,
        "groups": groups,
        "literal_occurrences": occurrences,
        "dependency_flags": {
            "litho_converter_buffer_upb": {
                "decimal": 45419603,
                "hex": hex(45419603),
                "candidate_methods": dependency_flag_candidates,
            }
        },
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
        "R-class resource identifiers: " + str(report["r_class_resource_count"]),
        "",
        "Candidate discovery only. This report does not prove patch compatibility or runtime correctness.",
        "",
        "## Target resource identifiers",
    ]
    for item in feature_resources:
        markdown.append("- " + item["type"] + " " + item["name"] + " -> " + item["id"])
    markdown.extend(["", "## Candidate methods close to pinned upstream fingerprints", ""])
    if not fingerprint_matches:
        markdown.append("No method matched the strict initial predicates.")
    for label, rows in sorted(fingerprint_matches.items()):
        for index, item in enumerate(rows, 1):
            markdown.extend([
                "### " + label + " / match " + str(index),
                "Owner: " + item["owner"],
                "File: " + item["path"],
                "Method: " + item["declaration"],
                "SMALI:",
                *item["snippet"],
                "",
            ])
    markdown.extend(["", "## Redirect pattern class Lbrpx; — all methods and use sites", ""])
    markdown.append("Methods in class: " + str(len(redirect_pattern_owner_methods)))
    for item in redirect_pattern_owner_methods:
        markdown.extend([
            "### " + item["declaration"],
            "File: " + item["path"],
            *item["snippet"],
            "",
        ])
    markdown.append("References to Lbrpx;: " + str(len(redirect_pattern_call_sites)))
    for item in redirect_pattern_call_sites:
        markdown.extend([
            "### " + item["caller_owner"] + " " + item["caller_declaration"],
            "File: " + item["caller_path"],
            "Instruction: " + item["instruction"],
            *item["snippet"],
            "",
        ])
    markdown.extend(["", "## URL redirect / Uri handling candidates", ""])
    markdown.append("Report-only candidates. A method match does not prove it handles share redirects; account/deep-link paths must be excluded by inspection.")
    markdown.append("Candidate methods: " + str(url_redirect_candidate_count))
    for index, item in enumerate(url_redirect_candidates, 1):
        markdown.extend([
            "### Candidate " + str(index) + " (score " + str(item["score"]) + ")",
            "Owner: " + item["owner"],
            "File: " + item["path"],
            "Method: " + item["declaration"],
            "Evidence: " + ", ".join(item["evidence"]),
            "Redirect literals: " + ", ".join(item["redirect_string_literals"]),
            "SMALI:",
            *item["snippet"],
            "",
        ])
    markdown.extend(["", "## Video ID parent-owner class inventory", ""])
    if not video_id_parent_owner_classes:
        markdown.append("No parent-owner class was found by the Video ID parent fingerprint.")
    for owner, methods in video_id_parent_owner_classes.items():
        markdown.extend(["### " + owner + " (" + str(len(methods)) + " declared methods)", ""])
        for item in methods:
            markdown.extend([
                "- " + item["declaration"],
                "  - child matcher in this owner: " + str(item["matches_getVideoIdMethodMatch"]),
                "  - descriptor: " + item["descriptor"],
                "  - relevant instructions:",
                *["    " + line for line in item["relevant_instruction_lines"]],
                "",
            ])
    markdown.extend(["", "## Video ID call-site analysis", ""])
    for owner, item in video_id_class_metadata.items():
        markdown.extend(["### Class " + owner, ""])
        markdown.extend(item["header_and_fields"])
        markdown.append("")
    for target, call_sites in video_id_call_sites.items():
        markdown.extend(["### References to " + target + " (" + str(len(call_sites)) + ")", ""])
        for call_site in call_sites:
            markdown.append(
                "- " + call_site["caller_owner"] + " " + call_site["caller_declaration"]
                + " :: " + call_site["instruction"]
            )
        markdown.append("")
    markdown.extend(["", "## Video length method candidates for VideoInformationPatch", ""])
    markdown.append("Parent owners: " + ", ".join(video_length_method_candidates["parent_owner_classes"]))
    markdown.append("Candidate count: " + str(video_length_method_candidates["candidate_count"]))
    for item in video_length_method_candidates["parent_methods"]:
        markdown.extend(["### Parent " + item["declaration"], *item["snippet"], ""])
    for item in video_length_method_candidates["candidates_same_parent_owner"]:
        markdown.extend(["### Exact candidate " + item["declaration"], *item["snippet"], ""])
    if not video_length_method_candidates["candidates_same_parent_owner"]:
        markdown.append("No same-owner method matched the complete 12-opcode sequence.")
    markdown.extend(["", "### Interface implementations referenced by dependency methods", ""])
    if not video_length_interface_implementations["referenced_interface_methods"]:
        markdown.append("No concrete interface implementation references were resolved.")
    for item in video_length_interface_implementations["referenced_interface_methods"]:
        markdown.extend([
            "#### " + item["interface_target"],
            "Implementing classes: " + ", ".join(item["implementer_classes"]),
            "Matching implementations: " + str(item["implementation_count"]),
        ])
        for implementation in item["implementations"]:
            markdown.extend([
                "##### " + implementation["owner"] + " " + implementation["declaration"],
                *implementation["snippet"],
                "",
            ])
    markdown.extend(["", "## Seekbar duration callsites and timeline field trace", ""])
    markdown.append("Relevant call sites: " + str(video_length_context_report["relevant_call_site_count"]))
    for call_site in video_length_context_report["relevant_call_sites"]:
        if call_site["caller_owner"] != "Ljol;":
            continue
        markdown.extend([
            "### " + call_site["caller_declaration"],
            "Target: " + call_site["target"],
            "Result: " + str(call_site["result_instruction"]),
            "Register uses: " + ", ".join(call_site["result_register_uses"]),
            *call_site["context"],
            "",
        ])
    markdown.append("### Timeline field accesses")
    for item in video_length_context_report["timeline_field_usage"]:
        markdown.append(
            "- " + item["owner"] + "->" + item["field"] + ":" + item["type"]
            + " reads=" + str(item["read_count"])
            + " writes=" + str(item["write_count"])
            + " other_refs=" + str(item["other_reference_count"])
        )
    markdown.append("### Timeline field-mutating methods")
    for item in video_length_context_report["timeline_field_mutators"]:
        markdown.extend([
            "#### " + item["target"],
            "Writes: " + "; ".join(row["instruction"] for row in item["write_instructions"]),
            *item["snippet"],
            "",
        ])
        for call_site in video_length_context_report["timeline_field_mutator_call_sites"].get(item["target"], []):
            markdown.extend([
                "Call site: " + call_site["caller_owner"] + " " + call_site["caller_declaration"],
                call_site["instruction"],
                *call_site["context"],
                "",
            ])

    markdown.append("### Ljol long-returning methods")
    for item in video_length_context_report["seekbar_long_return_method_definitions"]:
        markdown.extend([
            "#### " + item["declaration"],
            *item["snippet"],
            "",
        ])
    markdown.append("No semantic field mapping or patch target is inferred by this report.")

    markdown.extend(["", "### Near matches (ordered subsequence only; diagnostic)", ""])
    for item in video_length_method_candidates["near_matches_same_parent_owner"]:
        markdown.extend([
            "#### " + str(item["matched_opcode_count"]) + "/"
            + str(item["required_opcode_count"]) + " opcodes: " + item["declaration"],
            *item["snippet"],
            "",
        ])
        markdown.extend(["", "## Litho dependency flag candidates", ""])
    for item in dependency_flag_candidates:
        markdown.extend([
            "### " + item["owner"] + " " + item["declaration"],
            "File: " + item["path"],
            *item["snippet"],
            "",
        ])
    if not dependency_flag_candidates:
        markdown.append("No method with the required Litho UPB flag literal and object return type was found.")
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
    print("R_CLASS_RESOURCE_COUNT=" + str(report["r_class_resource_count"]))
    for label, rows in sorted(fingerprint_matches.items()):
        print("UPSTREAM_FINGERPRINT_CANDIDATE=" + label + "|" + str(len(rows)))
        for row in rows[:5]:
            print("UPSTREAM_FINGERPRINT_MATCH=" + row["owner"] + "|" + row["declaration"])
    for target, call_sites in video_id_call_sites.items():
        print("VIDEO_ID_CALL_SITE_COUNT=" + target + "|" + str(len(call_sites)))
        for item in call_sites[:10]:
            print("VIDEO_ID_CALL_SITE=" + target + "|" + item["caller_owner"] + "|" + item["caller_declaration"])
    for owner, methods in video_id_parent_owner_classes.items():
        print("VIDEO_ID_PARENT_OWNER_CLASS_METHODS=" + owner + "|" + str(len(methods)))
        child_matches = [item for item in methods if item["matches_getVideoIdMethodMatch"]]
        print("VIDEO_ID_CHILD_MATCHES_IN_PARENT_OWNER=" + owner + "|" + str(len(child_matches)))
        for item in child_matches:
            print("VIDEO_ID_CHILD_MATCH_IN_PARENT_OWNER=" + owner + "|" + item["declaration"])
    for group, candidates in groups.items():
        print(group.upper() + "_CANDIDATE_COUNT=" + str(len(candidates)))
        for row in candidates[:5]:
            print(group.upper() + "_CANDIDATE=" + row["owner"] + "|" + row["declaration"]
                  + "|score=" + str(row["score"]))
    print("VIDEO_LENGTH_PARENT_OWNER_CLASSES=" + ",".join(video_length_method_candidates["parent_owner_classes"]))
    print("VIDEO_LENGTH_METHOD_CANDIDATE_COUNT=" + str(video_length_method_candidates["candidate_count"]))
    print("VIDEO_LENGTH_RELEVANT_CALL_SITE_COUNT=" + str(video_length_context_report["relevant_call_site_count"]))
    for method, count in sorted(video_length_context_report["seekbar_methods_with_traced_calls"].items()):
        print("VIDEO_LENGTH_SEEKBAR_METHOD_CALLS=" + method + "|" + str(count))
    for field in video_length_context_report["timeline_field_usage"]:
        print("TIMELINE_FIELD_USAGE=" + field["owner"] + "->" + field["field"] + ":" + field["type"]
              + "|reads=" + str(field["read_count"])
              + "|writes=" + str(field["write_count"]))
    print("VIDEO_LENGTH_PARENT_CLASS_METHOD_COUNT=" + str(len(video_length_method_candidates["parent_owner_class_method_inventory"])))
    for item in video_length_method_candidates["near_matches_same_parent_owner"][:15]:
        print("VIDEO_LENGTH_NEAR_MATCH=" + item["owner"] + "|" + item["declaration"]
              + "|ordered_opcodes=" + str(item["matched_opcode_count"]) + "/" + str(item["required_opcode_count"]))
    for item in video_length_method_candidates["candidates_same_parent_owner"]:
        print("VIDEO_LENGTH_METHOD_CANDIDATE=" + item["owner"] + "|" + item["declaration"])
    print("REDIRECT_PATTERN_OWNER_METHOD_COUNT=" + str(len(redirect_pattern_owner_methods)))
    print("REDIRECT_PATTERN_REFERENCE_CALL_SITE_COUNT=" + str(len(redirect_pattern_call_sites)))
    for item in redirect_pattern_owner_methods:
        print("REDIRECT_PATTERN_OWNER_METHOD=" + item["owner"] + "|" + item["declaration"])
    for item in redirect_pattern_call_sites:
        print("REDIRECT_PATTERN_CALL_SITE=" + item["caller_owner"] + "|" + item["caller_declaration"]
              + "|" + item["instruction"])
    print("URL_REDIRECT_CANDIDATE_COUNT=" + str(url_redirect_candidate_count))
    for row in url_redirect_candidates[:20]:
        print("URL_REDIRECT_CANDIDATE=" + row["owner"] + "|" + row["declaration"]
              + "|score=" + str(row["score"]) + "|evidence=" + ",".join(row["evidence"]))
    print("FEATURE_DEX_AUDIT_RESULT=COMPLETE_CANDIDATES_ONLY")
    print("JSON_REPORT=" + str(json_path))
    print("MARKDOWN_REPORT=" + str(md_path))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
