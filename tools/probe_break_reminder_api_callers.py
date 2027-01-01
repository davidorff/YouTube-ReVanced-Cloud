#!/usr/bin/env python3
"""Find all native LocalDirector/MDX pause call sites in YouTube 21.39.525."""
from __future__ import annotations
import argparse,json,re
from pathlib import Path
CLASS_RE=re.compile(r"^\.class\s+(.*?)\s+(L[^\s]+;)")
METHOD_RE=re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
REF_RE=re.compile(r"(L[^;\s]+;->[^\s,]+)")
TARGET_CLASSES={"Lascd;","Laoga;","Lanfr;","Laxnc;","Lanhg;"}
TARGET_CALLS={
 "Lascd;->aw(I)V","Lascd;->s()V","Lascd;->e()V",
 "Laoga;->H(I)V","Laoga;->I(I)V",
 "Lanfr;->dk(I)V","Lanfr;->aw(I)V","Lanfr;->au(Z)V",
 "Laxnc;->aW(I)Ljava/lang/String;",
}
def parse(root):
 classes={}; methods=[]
 for path in sorted(root.glob("smali*/**/*.smali")):
  try: lines=path.read_text(encoding="utf-8",errors="replace").splitlines()
  except OSError: continue
  owner=""
  for line in lines:
   m=CLASS_RE.match(line)
   if m: owner=m.group(2); break
  if not owner: continue
  i=0; rows=[]
  while i<len(lines):
   m=METHOD_RE.match(lines[i])
   if not m: i+=1; continue
   end=i+1
   while end<len(lines) and lines[end].strip()!=".end method": end+=1
   body=lines[i:min(end+1,len(lines))]
   refs=[]
   for line in body:
    if "invoke-" in line:
     rm=REF_RE.search(line)
     if rm: refs.append(rm.group(1))
   row={"owner":owner,"name":m.group(2),"descriptor":m.group(3),
        "flags":m.group(1).split(),"path":str(path.relative_to(root)).replace("\\","/"),
        "body":body,"invokes":refs}
   rows.append(row); methods.append(row); i=end+1
  if owner in TARGET_CLASSES: classes[owner]=rows
 callers=[]
 for m in methods:
  matching=sorted(set(m["invokes"])&TARGET_CALLS)
  if matching:
   contexts=[]
   for i,line in enumerate(m["body"]):
    rm=REF_RE.search(line)
    if rm and rm.group(1) in matching:
     contexts.append({"invoke_index":i,"invoke":line.strip(),
                      "before":m["body"][max(0,i-12):i],
                      "after":m["body"][i:min(len(m["body"]),i+10)]})
   callers.append({"owner":m["owner"],"name":m["name"],"descriptor":m["descriptor"],
                   "flags":m["flags"],"path":m["path"],"matching_refs":matching,
                   "contexts":contexts,"body":m["body"] if m["owner"] in TARGET_CLASSES else []})
 return classes,callers,len(methods)
def main():
 ap=argparse.ArgumentParser(); ap.add_argument("--decoded-root",type=Path,required=True); ap.add_argument("--output-dir",type=Path,required=True)
 a=ap.parse_args()
 if not a.decoded_root.is_dir() or not list(a.decoded_root.glob("smali*/**/*.smali")): raise SystemExit("No decoded smali tree")
 classes,callers,count=parse(a.decoded_root)
 report={"target":{"youtube":"21.39.525","versionCode":"1561299928","stockSha256":"6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"},
         "methodCount":count,"classMethodCounts":{k:len(v) for k,v in classes.items()},
         "classes":classes,"callers":callers,
         "note":"Raw call-site evidence only. Pause reason values and MDX command codes must be interpreted from the included method bodies."}
 a.output_dir.mkdir(parents=True,exist_ok=True)
 (a.output_dir/"break-reminder-api-callers.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
 lines=["Break Reminder player and MDX API caller evidence",
        "YouTube 21.39.525 / versionCode 1561299928",
        "Decoded methods scanned: {}".format(count)]
 for owner,rows in classes.items():
  lines += ["","## "+owner,"method count: "+str(len(rows))]
  for m in rows:
   if m["name"] in {"aw","s","e","H","I","dk","aW","D","Y","T","S"}:
    lines += ["","### "+owner+"->"+m["name"]+m["descriptor"]+" ["+",".join(m["flags"])+"]"]
    lines += m["body"]
 lines += ["","## All matching call sites"]
 for m in callers:
  lines += ["","### "+m["owner"]+"->"+m["name"]+m["descriptor"]+" refs="+", ".join(m["matching_refs"])]
  for ctx in m["contexts"]:
   lines += ["","SMALI"]+ctx["before"]+[ctx["invoke"]]+ctx["after"]+["END SMALI"]
 (a.output_dir/"break-reminder-api-callers.md").write_text("\n".join(lines)+"\n",encoding="utf-8")
 print("BREAK_REMINDER_API_CALLERS_SCAN=PASS classes={} callers={}".format(len(classes),len(callers)))
 print("LOCAL_PAUSE_CALLERS={}".format(sum(1 for x in callers if "Lascd;->aw(I)V" in x["matching_refs"])))
 print("MDX_PLAY_PAUSE_CALLERS={}".format(sum(1 for x in callers if "Lanfr;->dk(I)V" in x["matching_refs"])))
 return 0
if __name__=="__main__": raise SystemExit(main())
