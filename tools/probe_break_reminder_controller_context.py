#!/usr/bin/env python3
"""Report-only playback-controller and MDX API discovery for YouTube 21.39.525."""
from __future__ import annotations
import argparse, json, re
from pathlib import Path

CLASS_RE=re.compile(r"^\.class\s+(.*?)\s+(L[^\s]+;)")
METHOD_RE=re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
STRING_RE=re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s*"((?:\\.|[^"])*)"\s*$')
REF_RE=re.compile(r"(L[^;\s]+;->[^\s,]+)")
MDX_ANCHOR="MdxDirector setVideoStage ad should be null when videoStage is not an Ad state "
PLAYER_ANCHOR="playVideo called on player response with no videoStreamingData."
TARGET_CLASSES={"Laoga;","Laorc;","Lasgd;","Larkw;","Lascr;","Laqlx;","Lasfp;","Lasfq;"}
INTERESTING=re.compile(r"pause|play|state|status|command|control|media|player|video|resume|stop|toggle",re.I)

def parse(root):
    classes, all_methods={},[]
    for file in sorted(root.glob("smali*/**/*.smali")):
        try: lines=file.read_text(encoding="utf-8",errors="replace").splitlines()
        except OSError: continue
        owner=""
        for line in lines:
            m=CLASS_RE.match(line)
            if m: owner=m.group(2); break
        if not owner: continue
        methods=[]; i=0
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
                s=line.strip()
                if s and not s.startswith((".",":","#")):
                    op=s.split(None,1)[0]; row["opcodes"].append(op)
                    if op.startswith("invoke-"):
                        rm=REF_RE.search(s)
                        if rm: row["invokes"].append(rm.group(1))
            methods.append(row); all_methods.append(row); i=end+1
        classes[owner]=methods
    return classes,all_methods

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--decoded-root",type=Path,required=True)
    ap.add_argument("--output-dir",type=Path,required=True)
    args=ap.parse_args()
    if not args.decoded_root.is_dir() or not list(args.decoded_root.glob("smali*/**/*.smali")):
        raise SystemExit("Decoded APK directory missing or contains no smali files.")
    classes,methods=parse(args.decoded_root)
    anchors={"local_player":[m for m in methods if PLAYER_ANCHOR in m["strings"]],
             "mdx_director":[m for m in methods if MDX_ANCHOR in m["strings"]]}
    owners={}
    for label,hits in anchors.items():
        owners[label]=sorted({m["owner"] for m in hits})
    target_owners=set(TARGET_CLASSES)
    for vals in owners.values(): target_owners.update(vals)
    # Include classes whose direct methods are called by the known LocalDirector.
    target_owners.update({"Lascd;","Lasgs;"})
    inventories={}
    for owner in sorted(target_owners):
        rows=classes.get(owner,[])
        if not rows: continue
        inventories[owner]=rows
    callsite_refs={"Lascd;->H()V","Laoga;->i()V","Laoga;->m()V","Laoga;->l()V"}
    callsites=[]
    for m in methods:
        matched=[r for r in m["invokes"] if r in callsite_refs]
        if matched:
            callsites.append({"owner":m["owner"],"name":m["name"],"descriptor":m["descriptor"],
                              "path":m["path"],"matched_refs":matched,"body":m["body"][:160]})
    mdx_method_bodies=[]
    for owner in owners["mdx_director"]:
        for m in classes.get(owner,[]):
            if m["name"] in ("<init>","<clinit>") or INTERESTING.search(m["name"]) or any(INTERESTING.search(x) for x in m["invokes"]):
                mdx_method_bodies.append(m)
    report={
      "target":{"youtube_version":"21.39.525","version_code":"1561299928",
                "stock_apk_sha256":"6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"},
      "counts":{"classes":len(classes),"methods":len(methods)},
      "anchor_owners":owners,
      "controller_class_inventories":inventories,
      "pause_play_callsites":callsites,
      "mdx_candidate_methods":mdx_method_bodies,
      "warning":"Discovery only; do not invoke a method until bytecode semantics and caller context are verified."
    }
    args.output_dir.mkdir(parents=True,exist_ok=True)
    (args.output_dir/"break-reminder-controller-context.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
    lines=["Break Reminder controller-context DEX discovery","Target: YouTube 21.39.525 / versionCode 1561299928",
           "Classes: {}; methods: {}".format(len(classes),len(methods))]
    for label,vals in owners.items(): lines += ["","## "+label,"owners: "+", ".join(vals)]
    for owner,rows in inventories.items():
        lines += ["","## Class "+owner]
        for m in rows:
            lines += ["","### "+m["name"]+m["descriptor"]+" ["+",".join(m["flags"])+"]"]
            lines += m["body"]
    lines += ["","## Call sites"]
    for m in callsites:
        lines += ["","### "+m["owner"]+"->"+m["name"]+m["descriptor"]+" refs="+", ".join(m["matched_refs"])]
        lines += m["body"]
    (args.output_dir/"break-reminder-controller-context.md").write_text("\n".join(lines)+"\n",encoding="utf-8")
    print("BREAK_REMINDER_CONTROLLER_CONTEXT_SCAN=PASS")
    print("LOCAL_PLAYER_OWNERS={}".format(len(owners["local_player"])))
    print("MDX_DIRECTOR_OWNERS={}".format(len(owners["mdx_director"])))
    print("PAUSE_PLAY_CALLSITES={}".format(len(callsites)))
    return 0
if __name__=="__main__": raise SystemExit(main())
