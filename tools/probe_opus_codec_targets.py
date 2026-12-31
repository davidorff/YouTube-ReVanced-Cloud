#!/usr/bin/env python3
"""Evidence-only scanner for OPUS codec fingerprints in decoded YouTube smali."""
from __future__ import annotations
import argparse, json, re
from pathlib import Path

METHOD_START = re.compile(r"^\s*\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
OPCODE = re.compile(r"^\s*([a-z][a-z0-9_-]*)\b")
STRING = re.compile(r'const-string(?:/jumbo)?\s+[^,]+,\s*"(.*)"')
TARGET = "Audio track id %s not in audio streams"
def scan(root: Path):
    methods=[]
    for path in sorted(root.glob("smali*/**/*.smali")):
        try: lines=path.read_text(encoding="utf-8",errors="replace").splitlines()
        except OSError: continue
        owner=""
        for i,line in enumerate(lines):
            if line.startswith(".class "):
                m=re.search(r"(L[^;]+;)",line)
                if m: owner=m.group(1)
            m=METHOD_START.match(line)
            if not m: continue
            flags=m.group(1).split(); name=m.group(2); descriptor=m.group(3)
            body=[]; j=i+1
            while j<len(lines) and not lines[j].strip().startswith(".end method"):
                body.append(lines[j]); j+=1
            ops=[]; strings=[]
            for b in body:
                op=OPCODE.match(b)
                if op and not b.lstrip().startswith((".",":,")): ops.append(op.group(1))
                sm=STRING.search(b)
                if sm: strings.append(sm.group(1))
            seq=[]
            for k in range(max(0,len(ops)-3)):
                if ops[k:k+4]==["new-instance","new-instance","invoke-static","move-result-object"]:
                    seq.append(k)
            if TARGET in strings or seq or "itag" in strings or ("public" in flags and "static" in flags and descriptor.endswith(")Ljava/lang/Object;")):
                methods.append({
                    "owner":owner,"name":name,"descriptor":descriptor,"flags":flags,
                    "path":path.relative_to(root).as_posix(),"strings":strings,
                    "opcode_count":len(ops),"selector_sequences":seq,
                    "opcode_window":ops[:100] if seq else [],
                    "body":body[:180] if (TARGET in strings or seq or "itag" in strings) else [],
                })
    return methods
def main():
    p=argparse.ArgumentParser()
    p.add_argument("--decoded-root",type=Path,required=True)
    p.add_argument("--output-dir",type=Path,required=True)
    a=p.parse_args()
    if not a.decoded_root.is_dir(): raise SystemExit("Decoded APK directory missing")
    rows=scan(a.decoded_root)
    target=[x for x in rows if TARGET in x["strings"]]
    seq=[x for x in rows if x["selector_sequences"]]
    itag=[x for x in rows if "itag" in x["strings"]]
    report={"target":"YouTube 21.39.525 / versionCode 1561299928","stock_apk_sha256":"6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807",
            "method_candidates":len(rows),"exact_error_string_methods":target,"opcode_sequence_methods":seq,"itag_string_methods":itag,
            "note":"Discovery evidence only. Candidate methods must be reviewed against actual method descriptors, flags, control flow and invocation references before changing the patch."}
    a.output_dir.mkdir(parents=True,exist_ok=True)
    (a.output_dir/"opus-dex-evidence.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
    lines=["# OPUS DEX evidence — YouTube 21.39.525","","This is discovery evidence, not proof that a candidate is safe to patch.","",
           f"- Exact error-string methods: {len(target)}",f"- Methods with target four-opcode sequence: {len(seq)}",f"- Methods containing `itag`: {len(itag)}",""]
    for label,items in [("Exact error string",target),("Four-opcode sequence",seq),("itag anchor",itag)]:
        lines += [f"## {label}",""]
        for x in items:
            lines += [f"### `{x['owner']}->{x['name']}{x['descriptor']}`",
                      f"- flags: `{' '.join(x['flags'])}`",
                      f"- smali: `{x['path']}`",
                      f"- strings: `{x['strings']}`",
                      f"- sequence indices: `{x['selector_sequences']}`","",
                      "```smali",*x["body"],"```",""]
    (a.output_dir/"opus-dex-evidence.md").write_text("\n".join(lines),encoding="utf-8")
    print(f"OPUS_ERROR_STRING_METHODS={len(target)}")
    print(f"OPUS_OPCODE_SEQUENCE_METHODS={len(seq)}")
    print(f"OPUS_ITAG_METHODS={len(itag)}")
    print("OPUS_DEX_EVIDENCE_REPORT=CREATED")
if __name__=="__main__": raise SystemExit(main())
