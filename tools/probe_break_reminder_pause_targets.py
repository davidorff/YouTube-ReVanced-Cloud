#!/usr/bin/env python3
"""Report-only discovery of YouTube 21.39.525 native playback-controller APIs."""
from __future__ import annotations
import argparse, json, re
from pathlib import Path
CLASS_RE=re.compile(r"^\.class\s+(.*?)\s+(L[^\s]+;)")
METHOD_RE=re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
STRING_RE=re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s*"((?:\\.|[^"])*)"\s*$')
REF_RE=re.compile(r"(L[^;\s]+;->[^\s,]+)")
PLAYER_ANCHORS=("playVideo called on player response with no videoStreamingData.",)
MDX_ANCHORS=("MdxDirector setVideoStage ad should be null when videoStage is not an Ad state",)
SEEK_ANCHORS=("Attempting to seek during an ad","currentPositionMs.")
INTERESTING=re.compile(r"pause|play|state|status|command|control|media|player|video|resume|stop|toggle|seek",re.I)

def signature_parameters(desc):
    m=re.match(r"^\((.*?)\)",desc)
    return m.group(1) if m else ""

def parse(root):
    classes, methods={},[]
    for file in sorted(root.glob("smali*/**/*.smali")):
        try: lines=file.read_text(encoding="utf-8",errors="replace").splitlines()
        except OSError: continue
        owner=""
        for line in lines:
            m=CLASS_RE.match(line)
            if m: owner=m.group(2); break
        if not owner: continue
        i=0; owner_methods=[]
        while i<len(lines):
            m=METHOD_RE.match(lines[i])
            if not m: i+=1; continue
            end=i+1
            while end<len(lines) and lines[end].strip()!=".end method": end+=1
            body=lines[i:min(end+1,len(lines))]
            row={"owner":owner,"name":m.group(2),"descriptor":m.group(3),
                 "flags":m.group(1).split(),"path":str(file.relative_to(root)).replace("\\","/"),
                 "body":body,"strings":[],"invokes":[],"opcodes":[]}
            for line in body:
                sm=STRING_RE.match(line)
                if sm: row["strings"].append(sm.group(1).replace("\\'","'"))
                stripped=line.strip()
                if stripped and not stripped.startswith((". ", ".", ":", "#")):
                    opcode=stripped.split(None,1)[0]; row["opcodes"].append(opcode)
                    if opcode.startswith("invoke-"):
                        rm=REF_RE.search(stripped)
                        if rm: row["invokes"].append(rm.group(1))
            methods.append(row); owner_methods.append(row); i=end+1
        classes[owner]=owner_methods
    return classes,methods

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--decoded-root",type=Path,required=True)
    ap.add_argument("--output-dir",type=Path,required=True)
    args=ap.parse_args()
    if not args.decoded_root.is_dir() or not list(args.decoded_root.glob("smali*/**/*.smali")):
        raise SystemExit("Decoded APK directory missing or contains no smali files.")
    classes,all_methods=parse(args.decoded_root)
    found={}
    for label,values in (("player_controller",PLAYER_ANCHORS),("mdx_player_director",MDX_ANCHORS)):
        hits=[m for m in all_methods if any(a in m["strings"] for a in values)]
        owners=sorted({m["owner"] for m in hits})
        found[label]={"anchor_methods":[{k:m[k] for k in ("owner","name","descriptor","flags","path","strings","body")} for m in hits],
                      "owner_count":len(owners),"owners":[]}
        for owner in owners:
            siblings=classes.get(owner,[])
            seek_hits=[m for m in siblings if any(a in s for s in m["strings"] for a in SEEK_ANCHORS)]
            relative_hits=[m for m in siblings if signature_parameters(m["descriptor"]).startswith("J")
                           and "add-long/2addr" in m["opcodes"] and "invoke-virtual" in m["opcodes"]]
            found[label]["owners"].append({
                "owner":owner,"class_path":siblings[0]["path"] if siblings else "",
                "method_count":len(siblings),
                "seek_method_candidates":[{k:m[k] for k in ("name","descriptor","flags","strings","invokes","body")} for m in seek_hits],
                "relative_seek_candidates":[{k:m[k] for k in ("name","descriptor","flags","strings","invokes","body")} for m in relative_hits],
                "all_methods":[{k:m[k] for k in ("name","descriptor","flags","strings","invokes","opcodes","body")} for m in siblings]})
    explicit=[]
    for m in all_methods:
        refs=[r for r in m["invokes"] if INTERESTING.search(r)]
        if INTERESTING.search(m["name"]) or refs:
            explicit.append({"owner":m["owner"],"name":m["name"],"descriptor":m["descriptor"],
                             "flags":m["flags"],"path":m["path"],"strings":m["strings"],
                             "interesting_invokes":refs[:30],"body":m["body"][:100]})
    report={"target":{"youtube_version":"21.39.525","version_code":"1561299928",
                      "stock_apk_sha256":"6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"},
            "counts":{"classes":len(classes),"methods":len(all_methods)},"controllers":found,
            "explicit_playback_method_candidates":explicit[:250],
            "warning":"Discovery only. No method is safe to invoke until native pause semantics and state guards are reviewed."}
    args.output_dir.mkdir(parents=True,exist_ok=True)
    (args.output_dir/"break-reminder-pause-dex-evidence.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
    lines=["Break Reminder native playback-controller DEX discovery",
           "Target YouTube 21.39.525 / versionCode 1561299928",
           "Decoded classes: {}; methods: {}".format(len(classes),len(all_methods)),
           "Discovery report only; no method is declared safe to invoke."]
    for label,block in found.items():
        lines += ["","## "+label,"Anchor owner count: "+str(block["owner_count"])]
        for owner in block["owners"]:
            lines += ["","### "+owner["owner"]+" ("+str(owner["method_count"])+" methods)"]
            for section,key in (("Seek method candidates","seek_method_candidates"),("Relative seek candidates","relative_seek_candidates"),("Full native class method inventory","all_methods")):
                lines += ["","#### "+section]
                for m in owner[key]:
                    lines += ["","##### "+m["name"]+m["descriptor"]+" flags="+",".join(m["flags"])]
                    lines += m["body"]
    lines += ["","## Explicit play/pause method leads"]
    for m in explicit[:200]:
        lines.append("- "+m["owner"]+"->"+m["name"]+m["descriptor"]+" path="+m["path"])
    (args.output_dir/"break-reminder-pause-dex-evidence.md").write_text("\n".join(lines)+"\n",encoding="utf-8")
    print("BREAK_REMINDER_PAUSE_DEX_SCAN=PASS classes={} methods={}".format(len(classes),len(all_methods)))
    print("PLAYER_CONTROLLER_ANCHOR_OWNERS={}".format(found["player_controller"]["owner_count"]))
    print("MDX_DIRECTOR_ANCHOR_OWNERS={}".format(found["mdx_player_director"]["owner_count"]))
    return 0

if __name__=="__main__": raise SystemExit(main())
