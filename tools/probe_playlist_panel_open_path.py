#!/usr/bin/env python3
"""Report-only probe for the fullscreen playlist engagement-panel open path."""
from __future__ import annotations
import argparse, json, re
from pathlib import Path

CLASS_RE = re.compile(r"^\.class\s+.*?\s+(L[^\s]+;)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
RESOURCE_RE = re.compile(r"L[^;\s]+/R\$(id|layout|string|dimen);->([A-Za-z0-9_]+):I")
INVOKE_RE = re.compile(r"^\s*invoke-[^\s]+\s+\{[^}]*\},\s*(L[^;]+;->[^\s]+)")
CONST_RE = re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s*"((?:\\.|[^"])*)"\s*$')

SOURCE_CLASSES = {"Lanzb;", "Lrow;", "Libv;", "Libx;", "Libw;", "Libu;", "Lajur;", "Lajtg;", "Lqwy;", "Lqma;", "Lqly;", "Lqmq;"}

TARGET_CLASSES = {
    "Lajrz;", "Lajsd;", "Lajsb;", "Lajsc;", "Lajrl;",
    "Lblpa;", "Lbloy;", "Lajwp;", "Lacam;",
    "Lauyj;", "Lauyl;", "Lqxx;", "Lqxs;",
}
TARGET_TOKENS = (
    "WATCH_SHOW_PLAYLIST_ENGAGEMENT_PANEL_ON_UI_READY_HANDLER",
    "WATCH_FULLSCREEN_ENGAGEMENT_PANEL_OVERLAY",
    "fullscreen_engagement_panel_holder",
    "compact_playlist_panel",
    "playlist_panel_video_item",
    "playlist_engagement_panel",
    "show_playlist_videos",
)

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--decoded-root",required=True,type=Path)
    ap.add_argument("--output-dir",required=True,type=Path)
    a=ap.parse_args()
    root=a.decoded_root
    if not root.is_dir(): raise SystemExit(f"Missing decoded root: {root}")

    files=sorted(root.glob("smali*/**/*.smali"))
    class_rows=[]
    method_rows=[]
    token_files=[]
    global_callsite_rows=[]
    dispatch_rows=[]
    for path in files:
        try: lines=path.read_text(encoding="utf-8",errors="replace").splitlines()
        except OSError: continue
        class_desc=next((m.group(1) for x in lines if (m:=CLASS_RE.match(x))),"UNKNOWN")
        raw="\n".join(lines)
        if class_desc in TARGET_CLASSES or class_desc in SOURCE_CLASSES or any(token in raw for token in TARGET_TOKENS):
            selected=[]
            for line in lines:
                if any(token in line for token in TARGET_TOKENS):
                    selected.append(line.strip())
            class_rows.append({
                "descriptor":class_desc,
                "path":str(path.relative_to(root)),
                "matched_tokens":selected[:100],
                "source":raw[:160000],
            })
        if any(token in raw for token in TARGET_TOKENS):
            token_files.append({"descriptor":class_desc,"path":str(path.relative_to(root)),
                                "tokens":[t for t in TARGET_TOKENS if t in raw]})

        i=0
        while i<len(lines):
            m=METHOD_RE.match(lines[i])
            if not m:
                i+=1; continue
            flags=m.group(1).split(); name=m.group(2); desc=m.group(3)
            end=i+1
            while end<len(lines) and lines[end].strip()!=".end method": end+=1
            body=lines[i:min(end+1,len(lines))]
            invokes=[im.group(1) for line in body if (im:=INVOKE_RE.match(line))]
            resources=sorted(set(f"{k}/{v}" for line in body for k,v in RESOURCE_RE.findall(line)))
            strings=[]
            for line in body:
                sm=CONST_RE.match(line)
                if sm:
                    strings.append(sm.group(1))
            joined="\n".join(body)
            joined = "\\n".join(body)
            if class_desc == "Libu;":
                for sw in re.finditer(r"(?m)^\\s*\\.packed-switch\\s+(0x[0-9a-fA-F]+)\\s*\\n(.*?)^\\s*\\.end packed-switch", joined, re.S):
                    first = int(sw.group(1), 16)
                    labels = re.findall(r"(?m)^\\s*(:[A-Za-z0-9_]+)\\s*$", sw.group(2))
                    target_value = 0x24f
                    if first <= target_value < first + len(labels):
                        label = labels[target_value - first]
                        lines_body = joined.splitlines()
                        try:
                            label_index = lines_body.index("    " + label)
                        except ValueError:
                            label_index = next((idx for idx, line in enumerate(lines_body) if line.strip() == label), 0)
                        case_body = []
                        for line in lines_body[label_index:]:
                            if case_body and (line.strip().startswith(":pswitch_") or line.strip().startswith(":sswitch_")):
                                break
                            if line.strip().startswith(":pswitch_data") or line.strip().startswith(":sswitch_data"):
                                break
                            case_body.append(line)
                        dispatch_rows.append({
                            "signature": class_desc + "->" + name + desc,
                            "path": str(path.relative_to(root)),
                            "switch_first_key": hex(first),
                            "switch_case_count": len(labels),
                            "requested_factory_id": hex(target_value),
                            "mapped_label": label,
                            "case_body": case_body[:500],
                            "case_body_truncated": len(case_body) > 500
                        })
                for sw in re.finditer(r"(?m)^\\s*\\.sparse-switch\\s*\\n(.*?)^\\s*\\.end sparse-switch", joined, re.S):
                    for key, label in re.findall(r"(?m)^\\s*(0x[0-9a-fA-F]+)\\s*->\\s*(:[A-Za-z0-9_]+)", sw.group(1)):
                        if int(key, 16) == 0x24f:
                            dispatch_rows.append({
                                "signature": class_desc + "->" + name + desc,
                                "path": str(path.relative_to(root)),
                                "switch_kind": "sparse",
                                "requested_factory_id": "0x24f",
                                "mapped_label": label,
                                "body": body[:1800]
                            })
            special_patterns = (
                "Lauyj;->d:Lauyj;",
                "Lauyl;->d:Lauyl;",
                "Lacam;->Z(Lblpa;)Z",
                "Lacam;->aa(Lbelj;)Z",
                "Lajrz;->N(Lblpa;)Z",
                "Lajrz;->B(Lbelj;Lbgqv;ZLbcxo;ZLauak;)V",
                "Lajrz;->U(Lbcxo;Lajrj;ZZ)Lajrl;",
                "Lanzb;->bU(",
                "Libv;->dW:Lbslj;",
                "Lrow;->c(Lbuws;Z)Laemh;",
                "Libv;->kf:Lbslj;",
                "Libv;->cX:Lbslj;",
                "Lajtg;-><init>(Laupl;Ljava/util/Map;)V",
                "Lajur;-><init>(Lajwd;Lajwe;Lajwf;Laupl;Lataz;Landroid/content/Context;Lakbk;Laxxl;Lmut;)V",
                "engagement-panel-playlist",
            )
            matched_special = [ref for ref in special_patterns if ref in joined]
            if matched_special:
                global_callsite_rows.append({
                    "signature": class_desc + "->" + name + desc,
                    "path": str(path.relative_to(root)),
                    "matches": matched_special,
                    "resources": resources,
                    "strings": strings[:80],
                    "invokes": invokes,
                    "body": body[:1800],
                    "body_truncated": len(body) > 1800,
                })
            if class_desc == "Lanzb;" and name == "bU" and desc.startswith("(Lbcxo;Lajrz;Lajwf;Lajrj;Ljava/lang/String;ZLjava/util/Map;)"):
                global_callsite_rows.append({
                    "signature": class_desc + "->" + name + desc,
                    "path": str(path.relative_to(root)),
                    "matches": ["FULL_B_U_PRESENTER_METHOD"],
                    "resources": resources,
                    "strings": strings[:120],
                    "invokes": invokes,
                    "body": body,
                    "body_truncated": False,
                })
            target=(
                any(("Lajrz;->"+x+"(") in inv for inv in invokes for x in ("U","e","f","E","B"))
                or any("Lajsd;->a(Ljava/lang/String;)Lajsb;" in inv for inv in invokes)
                or any("Lacam;->W(Lblpa;)" in inv for inv in invokes)
                or any("Lajwp;->w(Lbcxo;)" in inv for inv in invokes)
                or any(t in joined for t in TARGET_TOKENS)
                or class_desc in TARGET_CLASSES
            )
            if target:
                method_rows.append({
                    "signature":f"{class_desc}->{name}{desc}",
                    "path":str(path.relative_to(root)),
                    "flags":flags,
                    "resources":resources,
                    "strings":strings[:100],
                    "invokes":invokes,
                    "body":body[:2600],
                    "body_truncated":len(body)>2600,
                })
            i=end+1

    a.output_dir.mkdir(parents=True,exist_ok=True)
    out={
        "decoded_smali_files":len(files),
        "target_classes":class_rows,
        "target_methods":method_rows,
        "token_files":token_files,
        "global_callsite_rows":global_callsite_rows,
        "dispatch_rows":dispatch_rows,
    }
    jp=a.output_dir/"v10001-playlist-panel-open-path-probe.json"
    mp=a.output_dir/"v10001-playlist-panel-open-path-probe.md"
    jp.write_text(json.dumps(out,indent=2,ensure_ascii=False),encoding="utf-8")
    md=[
        "# YouTube 21.39.525 playlist-panel open-path probe",
        f"Decoded Smali files: {len(files)}",
        f"Relevant classes: {len(class_rows)}",
        f"Relevant methods: {len(method_rows)}",
        "", "## Files containing target tokens",
    ]
    for f in token_files:
        md.append(f"- {f['descriptor']} ({f['path']}): {', '.join(f['tokens'])}")
    fence=chr(96)*3
    for c in class_rows:
        md += ["", f"## CLASS {c['descriptor']} ({c['path']})",
               "Matched: "+", ".join(c["matched_tokens"]), fence+"smali", c["source"], fence]
    for m in method_rows:
        md += ["", f"## METHOD {m['signature']} ({m['path']})",
               "Flags: "+", ".join(m["flags"]),
               "Resources: "+", ".join(m["resources"]),
               "Strings: "+", ".join(m["strings"]),
               "Invokes: "+", ".join(m["invokes"]),
               fence+"smali", "\n".join(m["body"]), fence]
    mp.write_text("\n".join(md)+"\n",encoding="utf-8")
    print(f"PLAYLIST_OPEN_PATH_PROBE_FILES={len(files)}")
    print(f"PLAYLIST_OPEN_PATH_TARGET_CLASSES={len(class_rows)}")
    print(f"PLAYLIST_OPEN_PATH_TARGET_METHODS={len(method_rows)}")
    print(f"PLAYLIST_OPEN_PATH_GLOBAL_CALLSITES={len(global_callsite_rows)}")
    print(f"PLAYLIST_FACTORY_ID_24F_DISPATCHES={len(dispatch_rows)}")
    print(f"PLAYLIST_OPEN_PATH_JSON={jp}")
    print(f"PLAYLIST_OPEN_PATH_MARKDOWN={mp}")
    return 0

if __name__=="__main__":
    raise SystemExit(main())
