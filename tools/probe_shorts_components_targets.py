#!/usr/bin/env python3
"""Read-only DEX/resource probe for the upstream Shorts Components patch."""
from __future__ import annotations
import argparse, json, re
from pathlib import Path

CLASS_RE = re.compile(r"^\.class\s+(.*?)\s+(L[^\s]+;)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
STRING_RE = re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s*"((?:\\.|[^"])*)"\s*$')
INT_RE = re.compile(r"^\s*const(?:/4|/16|/high16)?\s+[vp]\d+,\s*(0x[0-9a-fA-F]+|-?\d+)\s*$")
WIDE_RE = re.compile(r"^\s*const-wide(?:/16|/32|/high16)?\s+[vp]\d+,\s*(0x[0-9a-fA-F]+|-?\d+)\s*$")
REF_RE = re.compile(r"(L[^;\s]+;->[^\s,]+)")

RESOURCE_NAMES = [
    "reel_dyn_remix", "reel_dyn_share", "reel_right_dislike_icon",
    "reel_right_like_icon", "right_comment", "reel_feedback_like",
    "reel_feedback_pause", "reel_feedback_play", "reel_forced_mute_button",
    "reel_player_footer", "reel_player_right_pivot_v2_size", "bottom_bar_container",
    "reel_watch_player", "reel_time_bar_played_color",
]
FLAGS = {
    "shorts_hud": 45644023,
    "shorts_experimental_player": 45677719,
    "render_next_ui": 45649743,
    "shorts_fullscreen": 45398938,
    "shorts_timestamp_primary": 45627350,
    "shorts_timestamp_secondary": 45638282,
    "shorts_timestamp_tertiary": 45638187,
    "shorts_timestamp_quaternary": 45643039,
    "shorts_timestamp_clear_display": 45649743,
    "shorts_clear_mode": 45643040,
}
START_STRINGS = {
    "com.google.android.apps.youtube.app.endpoint.flags",
    "ReelWatchFragmentArgs",
    "reels_fragment_descriptor",
}
REEL_ENUM_STRINGS = {
    "REEL_LOOP_BEHAVIOR_UNKNOWN",
    "REEL_LOOP_BEHAVIOR_SINGLE_PLAY",
    "REEL_LOOP_BEHAVIOR_REPEAT",
    "REEL_LOOP_BEHAVIOR_END_SCREEN",
}

def decode_string(raw):
    return raw.replace("\\'", "'").replace('\\"', '"')

def desc_parts(desc):
    m = re.match(r"^\((.*?)\)(.+)$", desc)
    return (m.group(1), m.group(2)) if m else ("", "")

def parse_methods(root):
    methods=[]
    for file in sorted(root.glob("smali*/**/*.smali")):
        try:
            lines=file.read_text(encoding="utf-8",errors="replace").splitlines()
        except OSError:
            continue
        owner=""
        for line in lines:
            match=CLASS_RE.match(line)
            if match:
                owner=match.group(2)
                break
        if not owner:
            continue
        i=0
        while i<len(lines):
            match=METHOD_RE.match(lines[i])
            if not match:
                i+=1
                continue
            end=i+1
            while end<len(lines) and lines[end].strip()!=".end method":
                end+=1
            body=lines[i:min(end+1,len(lines))]
            strings=set()
            literals=set()
            invokes=[]
            for line in body:
                sm=STRING_RE.match(line)
                if sm:
                    strings.add(decode_string(sm.group(1)))
                for pattern in (INT_RE,WIDE_RE):
                    nm=pattern.match(line)
                    if nm:
                        try:
                            literals.add(int(nm.group(1),0))
                        except ValueError:
                            pass
                if line.strip().startswith("invoke-"):
                    rm=REF_RE.search(line)
                    if rm:
                        invokes.append(rm.group(1))
            instructions=[line.strip() for line in body
                          if line.strip() and not line.strip().startswith((".",":","#"))]
            methods.append({
                "owner":owner, "name":match.group(2), "descriptor":match.group(3),
                "flags":match.group(1).split(),
                "path":str(file.relative_to(root)).replace("\\","/"),
                "strings":sorted(strings), "literals":sorted(literals),
                "invokes":invokes,
                "opcodes":[line.split(None,1)[0] for line in instructions],
                "body":body,
            })
            i=end+1
    return methods

def load_resources(root):
    values={}
    for path in root.glob("res/values*/public.xml"):
        try:
            contents=path.read_text(encoding="utf-8",errors="replace")
        except OSError:
            continue
        for typ,name,value in re.findall(
            r'<public\s+type="([^"]+)"\s+name="([^"]+)"\s+id="(0x[0-9a-fA-F]+)"',
            contents
        ):
            try:
                number=int(value,16)
            except ValueError:
                continue
            values.setdefault(name,set()).add(number)
    return values

def ordered_subsequence(actual, expected):
    index=0
    for opcode in actual:
        if index<len(expected) and (
            opcode==expected[index] or
            (expected[index]=="const" and opcode.startswith("const"))
        ):
            index+=1
    return index==len(expected)

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--decoded-root",type=Path,required=True)
    parser.add_argument("--output-dir",type=Path,required=True)
    args=parser.parse_args()
    if not args.decoded_root.is_dir() or not list(args.decoded_root.glob("smali*/**/*.smali")):
        raise SystemExit("Decoded APK directory is missing.")
    methods=parse_methods(args.decoded_root)
    resources=load_resources(args.decoded_root)
    resource_map={name:sorted(resources.get(name,set())) for name in RESOURCE_NAMES}
    missing=[name for name,ids in resource_map.items() if not ids]

    def has_resource_literals(method,names):
        expected={rid for name in names for rid in resources.get(name,set())}
        return bool(expected) and expected.issubset(set(method["literals"]))

    reports={}
    def collect(key,predicate):
        matches=[method for method in methods if predicate(method)]
        reports[key]={
            "count":len(matches),
            "matches":[{key:method[key] for key in
                ("owner","name","descriptor","flags","path","strings","literals","invokes","opcodes","body")}
                for method in matches[:20]],
        }

    collect("shorts_button_fingerprint",
        lambda m:m["descriptor"].endswith(")V") and has_resource_literals(m,[
            "reel_dyn_remix","reel_dyn_share","reel_right_dislike_icon",
            "reel_right_like_icon","right_comment"]))
    collect("component_context_parser_fingerprint",
        lambda m:desc_parts(m["descriptor"])[1].startswith("L") and
        {"Failed to parse Element proto.","Cannot read theme key from model."}.issubset(set(m["strings"])))
    collect("tree_node_result_list_fingerprint",
        lambda m:{"private","final"}.issubset(set(m["flags"])) and
        desc_parts(m["descriptor"])[1]=="Ljava/util/List;" and
        any("->nCopies(" in ref for ref in m["invokes"]))
    collect("shorts_bottom_bar_container_fingerprint",
        lambda m:m["descriptor"]=="(Landroid/view/View;Landroid/os/Bundle;)V" and
        {"public","final"}.issubset(set(m["flags"])) and
        has_resource_literals(m,["bottom_bar_container"]) and
        any("->getHeight()I" in ref for ref in m["invokes"]))
    collect("modern_render_bottom_navigation_bar_fingerprint",
        lambda m:m["descriptor"]=="(Ljava/lang/Class;Ljava/lang/Object;I)[Ljava/lang/Class;" and
        {"public","final"}.issubset(set(m["flags"])) and
        "RPCAC" in m["strings"])
    collect("set_pivot_bar_visibility_parent_fingerprint",
        lambda m:"FEnotifications_inbox" in m["strings"] and
        desc_parts(m["descriptor"])[0].endswith("Z"))
    collect("set_pivot_bar_visibility_child_fingerprint",
        lambda m:m["descriptor"]=="(Z)V" and
        {"private","final"}.issubset(set(m["flags"])) and
        ordered_subsequence(m["opcodes"],["check-cast","if-eqz"]))
    collect("reel_feedback_fingerprint",
        lambda m:m["descriptor"].endswith(")V") and has_resource_literals(m,[
            "reel_feedback_like","reel_feedback_pause","reel_feedback_play"]))
    paused_header=[
        m for m in methods
        if desc_parts(m["descriptor"])[1]=="Landroid/view/View;" and
        "r_pfcv" in m["strings"] and
        ordered_subsequence(m["opcodes"],[
            "if-nez","iget-object","const","invoke-virtual","move-result-object"])
    ]
    reports["shorts_paused_header_fingerprint"]={
        "count":len(paused_header),
        "matches":[{key:m[key] for key in
            ("owner","name","descriptor","flags","path","strings","literals","invokes","opcodes","body")}
            for m in paused_header[:20]],
    }
    collect("modern_shorts_playback_start_intent",
        lambda m:START_STRINGS.issubset(set(m["strings"])) and
        desc_parts(m["descriptor"])[1]=="V" and
        desc_parts(m["descriptor"])[0].startswith("L") and
        all(x in desc_parts(m["descriptor"])[0] for x in
            ("Ljava/util/Map;","J","Ljava/lang/String;")) and
        "protected" in m["flags"] and "final" in m["flags"])
    collect("reel_enum_constructor",
        lambda m:{"static","constructor"}.issubset(set(m["flags"])) and
        REEL_ENUM_STRINGS.issubset(set(m["strings"])))

    # Extended 540 / Morphe Shorts selector reference uses the same three-mode
    # enum and a playback-start descriptor string conversion before opening
    # the regular player. Record that exact dependency for target validation.
    collect("playback_start_descriptor_to_string",
        lambda m:m["name"]=="toString" and
        m["descriptor"]=="()Ljava/lang/String;" and
        {"public","final"}.issubset(set(m["flags"])) and
        "PlaybackStartDescriptor:" in m["strings"] and
        "Ljava/util/Locale;->getDefault()Ljava/util/Locale;" in m["invokes"] and
        any(ref.endswith("()Ljava/lang/String;") for ref in m["invokes"]))

    # Upstream openShortsInRegularPlayerPatch depends on this target's
    # 19.46+ fullscreen feature-flag method. It must be a unique method that
    # accepts a controller instance and Optional, returns void, and retains
    # the full-screen flag literal with the surrounding move-result pair.
    def fullscreen_portrait_candidate(m):
        params,ret=desc_parts(m["descriptor"])
        if ret!="V" or not params.endswith("Lj$/util/Optional;"):
            return False
        if "45666112" not in [str(x) for x in m["literals"]]:
            return False
        return m["opcodes"].count("move-result")>=2
    collect("open_videos_fullscreen_portrait_hook",fullscreen_portrait_candidate)
    collect("shorts_toolbar_fingerprint",
        lambda m:m["descriptor"].endswith(")V") and
        "Null topBarButtons" in m["strings"] and "iput-boolean" in m["opcodes"])
    collect("shorts_bottom_bar_container",
        lambda m:m["descriptor"]=="(Landroid/view/View;Landroid/os/Bundle;)V" and
        {"public","final"}.issubset(set(m["flags"])) and
        has_resource_literals(m,["bottom_bar_container"]) and
        any("->getHeight()I" in ref for ref in m["invokes"]))
    flag_reports={}
    for name,value in FLAGS.items():
        matches=[m for m in methods if value in m["literals"]]
        flag_reports[name]={
            "literal":value,
            "method_count":len(matches),
            "methods":[{k:m[k] for k in ("owner","name","descriptor","flags","path","strings","literals")}
                       for m in matches[:30]],
        }
    feature_flag_fps={
        "shorts_hud":(45644023,"()Z"),
        "shorts_experimental_player":(45677719,"()Z"),
        "render_next_ui":(45649743,"()Z"),
    }
    for key,(value,descriptor) in feature_flag_fps.items():
        reports[key]={
            "count":sum(1 for m in methods if value in m["literals"] and
                        m["descriptor"]==descriptor and
                        {"public","final"}.issubset(set(m["flags"]))),
            "matches":[{k:m[k] for k in ("owner","name","descriptor","flags","path","strings","literals","invokes","body")}
                       for m in methods if value in m["literals"] and
                       m["descriptor"]==descriptor and
                       {"public","final"}.issubset(set(m["flags"]))][:20],
        }
    # Inspect class-local candidate methods for fingerprints that are resolved
    # through the class of a parent method. Global counts can be misleading.
    contextual_owners = set()
    for key in (
        "set_pivot_bar_visibility_parent_fingerprint",
        "modern_render_bottom_navigation_bar_fingerprint",
        "component_context_parser_fingerprint",
        "shorts_bottom_bar_container_fingerprint",
    ):
        contextual_owners.update(
            item["owner"] for item in reports.get(key, {}).get("matches", [])
        )

    def method_summary(method, include_body=False):
        keys = (
            "owner", "name", "descriptor", "flags", "path",
            "strings", "literals", "invokes", "opcodes",
        )
        result = {key: method[key] for key in keys}
        if include_body:
            result["body"] = method["body"]
        return result

    contextual_class_methods = {
        owner: [
            method_summary(method, include_body=(
                method["descriptor"] in ("(Z)V", "(Ljava/lang/String;)V")
                or any("PivotBar" in ref for ref in method["invokes"])
                or any(text in method["strings"] for text in
                       ("FEnotifications_inbox", "RPCAC"))
            ))
            for method in methods if method["owner"] == owner
        ]
        for owner in sorted(contextual_owners)
    }

    parent_owner = next(iter(
        reports.get("set_pivot_bar_visibility_parent_fingerprint", {}).get("matches", [])
    ), {}).get("owner")
    render_owner = next(iter(
        reports.get("modern_render_bottom_navigation_bar_fingerprint", {}).get("matches", [])
    ), {}).get("owner")

    def pivot_child_fingerprint(method):
        return (
            method["descriptor"] == "(Z)V"
            and {"private", "final"}.issubset(set(method["flags"]))
            and ordered_subsequence(method["opcodes"], ["check-cast", "if-eqz"])
        )

    def render_method_fingerprint(method):
        return (
            method["descriptor"] == "(Ljava/lang/String;)V"
            and ordered_subsequence(method["opcodes"], [
                "iget-object", "monitor-enter", "iget-object", "if-eqz",
                "invoke-interface", "monitor-exit", "return-void",
                "move-exception", "monitor-exit", "throw"
            ])
        )

    class_local_checks = {
        "setPivotBarVisibilityParentOwner": parent_owner,
        "setPivotBarVisibilityChildFingerprintMatchesInParentOwner": [
            method_summary(method, include_body=True)
            for method in methods
            if parent_owner and method["owner"] == parent_owner
            and pivot_child_fingerprint(method)
        ],
        "modernRenderBottomNavigationBarParentOwner": render_owner,
        "renderBottomNavigationBarMethodMatchesInParentOwner": [
            method_summary(method, include_body=True)
            for method in methods
            if render_owner and method["owner"] == render_owner
            and render_method_fingerprint(method)
        ],
    }

    conversion_context_markers = {
        "ConversionContext{containerInternal=",
        ", gridColumnCount=",
        ", gridColumnIndex=",
        ", templateLoggerFactory=",
        ", rootDisposableContainer=",
        ", elementId=",
        ", identifierProperty=",
    }
    conversion_context_to_string = [
        method_summary(method, include_body=True)
        for method in methods
        if method["name"] == "toString"
        and method["descriptor"] == "()Ljava/lang/String;"
        and conversion_context_markers.issubset(set(method["strings"]))
    ]

    # Inspect the concrete 21.39.525 PlaybackStartDescriptor wrapper used by
    # kuk.f(Larkf;Map;JString)V. The upstream 20.x toString fingerprint is
    # absent in 21.39.525, so record the full wrapper/payload method context
    # and all call sites before deriving an exact video-ID accessor.
    descriptor_owner_methods = {}
    for owner in ("Larkf;", "Lbcxo;"):
        descriptor_owner_methods[owner] = [
            method_summary(method, include_body=True)
            for method in methods if method["owner"] == owner
        ]

    descriptor_reference_call_sites = [
        method_summary(method, include_body=True)
        for method in methods
        if any(
            "Larkf;" in reference or "Lbcxo;" in reference
            for reference in method["invokes"]
        )
    ]

    descriptor_related_methods = [
        method_summary(method, include_body=True)
        for method in methods
        if any(
            needle.lower() in value.lower()
            for needle in (
                "PlaybackStartDescriptor", "videoId", "video_id",
                "watchEndpoint", "video_id"
            )
            for value in method["strings"]
        )
    ]

    descriptor_owner_field_declarations = {}
    for owner in ("Larkf;", "Lbcxo;"):
        declaration_files = [
            path for path in args.decoded_root.glob("smali*/**/*.smali")
            if re.search(r"(?m)^\\.class\\s+.*?\\s+" + re.escape(owner) + r"$", 
                         path.read_text(encoding="utf-8", errors="replace"))
        ]
        field_lines = []
        for declaration_file in declaration_files:
            contents = declaration_file.read_text(encoding="utf-8", errors="replace")
            field_lines.extend(
                line.strip() for line in contents.splitlines()
                if line.strip().startswith(".field ")
            )
        descriptor_owner_field_declarations[owner] = field_lines

    optional_xml={}
    for folder,needle in (("xml","shorts-shortcut"),("layout","button_shorts_container")):
        for path in (args.decoded_root/"res"/folder).glob("*.xml"):
            try: txt=path.read_text(encoding="utf-8",errors="replace")
            except OSError: continue
            if needle in txt:
                optional_xml[path.relative_to(args.decoded_root).as_posix()]=needle
    report={
        "target":{"youtube":"21.39.525","versionCode":"1561299928",
                  "stockSha256":"6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"},
        "counts":{"methods":len(methods),"resourceNames":len(resources)},
        "resources":{"mapped":resource_map,"missing":missing,"optionalShortcutWidgetXml":optional_xml},
        "fingerprints":reports,
        "contextualClassMethods":contextual_class_methods,
        "classLocalChecks":class_local_checks,
        "conversionContextToStringMatches":conversion_context_to_string,
        "shortsPlaybackDescriptorOwnerMethods":descriptor_owner_methods,
        "shortsPlaybackDescriptorOwnerFields":descriptor_owner_field_declarations,
        "shortsPlaybackDescriptorReferenceCallSites":descriptor_reference_call_sites,
        "shortsPlaybackDescriptorRelatedMethods":descriptor_related_methods,
        "featureFlagLiterals":flag_reports,
        "warning":"Read-only DEX/resource preflight. A fingerprint match is not proof that a patch applies; verify with the patcher and final APK."
    }
    args.output_dir.mkdir(parents=True,exist_ok=True)
    (args.output_dir/"shorts-components-dex-preflight.json").write_text(
        json.dumps(report,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
    lines=[
        "# Upstream Shorts Components DEX/resource preflight",
        "Target: YouTube 21.39.525 / versionCode 1561299928",
        "Decoded methods: {}; resource names: {}".format(len(methods),len(resources)),
        "",
        "| Fingerprint | Candidates |",
        "|---|---:|",
    ]
    for key,value in reports.items():
        lines.append("| {} | {} |".format(key,value["count"]))
    lines += ["","## Required resource IDs"]
    for name,ids in resource_map.items():
        lines.append("- {}: {}".format(name,ids))
    lines += ["","Missing resource names: "+(", ".join(missing) or "none"),
              "Optional shortcut/widget XML anchors: "+json.dumps(optional_xml,ensure_ascii=False)]
    for key,value in reports.items():
        lines += ["","## "+key,"","Candidate count: "+str(value["count"])]
        for method in value["matches"]:
            lines += ["","### {}->{}{} [{}]".format(
                method["owner"],method["name"],method["descriptor"],",".join(method["flags"])),
                "File: "+method["path"],
                "Strings: "+json.dumps(method["strings"],ensure_ascii=False),
                "Literals: "+str(method["literals"]),
                "Invokes: "+json.dumps(method["invokes"],ensure_ascii=False),
                "SMALI"]+method["body"]+["END SMALI"]
    lines += ["","## Class-local fingerprint context"]
    lines.append("Parent owner (pivot-bar visibility): {}".format(class_local_checks["setPivotBarVisibilityParentOwner"]))
    lines.append("Child fingerprint matches inside parent owner: {}".format(len(class_local_checks["setPivotBarVisibilityChildFingerprintMatchesInParentOwner"])))
    lines.append("Parent owner (modern bottom-nav render): {}".format(class_local_checks["modernRenderBottomNavigationBarParentOwner"]))
    lines.append("Render-method fingerprint matches inside parent owner: {}".format(len(class_local_checks["renderBottomNavigationBarMethodMatchesInParentOwner"])))
    lines.append("ConversionContext.toString fingerprint candidates: {}".format(len(conversion_context_to_string)))
    for owner,owner_methods in contextual_class_methods.items():
        lines += ["","### Owner {}".format(owner)]
        for method in owner_methods:
            lines.append("- {}{} [{}] {}".format(method["name"],method["descriptor"],",".join(method["flags"]),method["path"]))
            lines.append("  invokes: "+json.dumps(method["invokes"],ensure_ascii=False))
            lines.append("  strings: "+json.dumps(method["strings"],ensure_ascii=False))
            if "body" in method:
                lines.append("  SMALI:")
                lines.extend("    "+line for line in method["body"])
    for method in class_local_checks["setPivotBarVisibilityChildFingerprintMatchesInParentOwner"]:
        lines += ["","#### Pivot-bar child match in parent class","SMALI"]+method["body"]+["END SMALI"]
    for method in class_local_checks["renderBottomNavigationBarMethodMatchesInParentOwner"]:
        lines += ["","#### Render-bottom-navigation method match in parent class","SMALI"]+method["body"]+["END SMALI"]
    for method in conversion_context_to_string:
        lines += ["","#### ConversionContext.toString candidate","SMALI"]+method["body"]+["END SMALI"]

    lines += ["","## Shorts playback descriptor owner fields and methods"]
    for owner,field_lines in descriptor_owner_field_declarations.items():
        lines += ["","### "+owner+" fields"]
        lines.extend("    "+line for line in field_lines)
        lines += ["","### "+owner+" methods"]
        for method in descriptor_owner_methods[owner]:
            lines.append("#### {}{} [{}]".format(method["owner"],method["name"]+method["descriptor"],",".join(method["flags"])))
            lines.extend(method["body"])
    lines += ["","## Shorts playback descriptor call sites"]
    for method in descriptor_reference_call_sites:
        lines += ["","### {}->{}{}".format(method["owner"],method["name"],method["descriptor"])]
        lines.extend(method["body"])
    lines += ["","## Shorts playback descriptor related strings"]
    for method in descriptor_related_methods:
        lines += ["","### {}->{}{}".format(method["owner"],method["name"],method["descriptor"])]
        lines.append("Strings: "+json.dumps(method["strings"],ensure_ascii=False))
        lines.extend(method["body"])
    lines += ["","## Shorts feature flag literals"]
    for key,value in flag_reports.items():
        lines.append("- {} ({}): {} methods".format(key,value["literal"],value["method_count"]))
        for method in value["methods"][:10]:
            lines.append("  - {}->{}{}".format(method["owner"],method["name"],method["descriptor"]))
    (args.output_dir/"shorts-components-dex-preflight.md").write_text(
        "\n".join(lines)+"\n",encoding="utf-8")
    print("SHORTS_COMPONENTS_DEX_PREFLIGHT=PASS")
    print("SHORTS_COMPONENTS_METHODS={}".format(len(methods)))
    print("SHORTS_COMPONENTS_MISSING_RESOURCES={}".format(len(missing)))
    print("OPEN_SHORTS_PLAYBACK_ENTRY_CANDIDATES={}".format(reports["modern_shorts_playback_start_intent"]["count"]))
    print("OPEN_SHORTS_PLAYBACK_DESCRIPTOR_TO_STRING_CANDIDATES={}".format(reports["playback_start_descriptor_to_string"]["count"]))
    print("OPEN_SHORTS_FULLSCREEN_HOOK_CANDIDATES={}".format(reports["open_videos_fullscreen_portrait_hook"]["count"]))
    print("SHORTS_PLAYBACK_DESCRIPTOR_OWNER_LARKF_METHODS={}".format(len(descriptor_owner_methods["Larkf;"])))
    print("SHORTS_PLAYBACK_DESCRIPTOR_OWNER_BCXO_METHODS={}".format(len(descriptor_owner_methods["Lbcxo;"])))
    print("SHORTS_PLAYBACK_DESCRIPTOR_CALL_SITES={}".format(len(descriptor_reference_call_sites)))
    print("SHORTS_PLAYBACK_DESCRIPTOR_RELATED_METHODS={}".format(len(descriptor_related_methods)))
    for key,value in reports.items():
        print("SHORTS_FINGERPRINT_{}_COUNT={}".format(key.upper(),value["count"]))
    return 0

if __name__=="__main__":
    raise SystemExit(main())
