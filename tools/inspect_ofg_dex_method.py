#!/usr/bin/env python3
"""Print the full Lofg.E()V DEX disassembly from a pinned APK."""
from __future__ import annotations
import argparse, hashlib, re, subprocess, sys
from pathlib import Path

CLASS_RE = re.compile(r"Class descriptor\s*:\s*'Lofg;'")
NAME_RE = re.compile(r"^\s*name\s*:\s*'([^']+)'")
TYPE_RE = re.compile(r"^\s*type\s*:\s*'([^']+)'")
MARKER_RE = re.compile(r"^\s*#\d+\s*:\s*\(in Lofg;\)\s*$")
ADDR_RE = re.compile(r"^\s*(0x[0-9a-fA-F]+):")

def main() -> int:
    p=argparse.ArgumentParser()
    p.add_argument("--dexdump",required=True,type=Path)
    p.add_argument("--dex",required=True,type=Path)
    p.add_argument("--output",required=True,type=Path)
    a=p.parse_args()
    for f in (a.dexdump,a.dex):
        if not f.is_file():
            print(f"INPUT_MISSING={f}",file=sys.stderr); return 2
    r=subprocess.run([str(a.dexdump),"-d",str(a.dex)],capture_output=True,
                     text=True,encoding="utf-8",errors="replace")
    if r.returncode:
        print(f"DEXDUMP_EXIT={r.returncode}\n{r.stderr[-8000:]}",file=sys.stderr)
        return r.returncode or 1
    lines=r.stdout.splitlines()
    cs=next((i for i,x in enumerate(lines) if CLASS_RE.search(x)),None)
    if cs is None:
        print("DEX_CLASS_NOT_FOUND=Lofg;",file=sys.stderr); return 3
    ce=next((i for i in range(cs+1,len(lines)) if "Class descriptor" in lines[i]),len(lines))
    found=[]
    for i in range(cs,ce):
        m=NAME_RE.match(lines[i])
        if not m or m.group(1)!="E": continue
        tm=next((TYPE_RE.match(lines[j]) for j in range(i+1,min(i+8,ce))
                 if TYPE_RE.match(lines[j])),None)
        if tm and tm.group(1)=="()V": found.append(i)
    if len(found)!=1:
        print(f"DEX_METHOD_MATCH_COUNT=Lofg;->E()V:{len(found)}",file=sys.stderr); return 4
    ni=found[0]
    markers=[i for i in range(cs,ni) if MARKER_RE.match(lines[i])]
    ms=markers[-1] if markers else max(cs,ni-10)
    next_name=next((i for i in range(ni+1,ce) if NAME_RE.match(lines[i])),ce)
    me=next((i for i in range(next_name,ce) if MARKER_RE.match(lines[i])),ce)
    method=lines[ms:me]
    if not any("insns size" in x for x in method):
        print("DEX_METHOD_HAS_NO_CODE=Lofg;->E()V",file=sys.stderr); return 5
    target=0x386
    addresses=[(int(m.group(1),16),i,x) for i,x in enumerate(method)
               if (m:=ADDR_RE.match(x))]
    near=[x for addr,_,x in addresses if abs(addr-target)<=0x30]
    output=[
      "=== PINNED FINAL APK DEX METHOD DIAGNOSTIC ===",
      f"DEX_FILE={a.dex.name}",
      f"DEX_SHA256={hashlib.sha256(a.dex.read_bytes()).hexdigest()}",
      "DEX_CLASS=Lofg;","DEX_METHOD=Lofg;->E()V",
      f"DEX_METHOD_LINE_COUNT={len(method)}",
      "ART_REPORTED_CODE_UNIT_OFFSET=0x386",
      "=== COMPLETE OFG.E()V DEXDUMP ===",*method,
      "=== INSTRUCTIONS_WITHIN_0x30_CODE_UNITS_OF_ART_PC ===",*near,
      "=== END OF DIAGNOSTIC ==="
    ]
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text("\n".join(output)+"\n",encoding="utf-8")
    print("\n".join(output))
    print(f"DEX_DIAGNOSTIC_REPORT={a.output}")
    print(f"DEX_DIAGNOSTIC_REPORT_BYTES={a.output.stat().st_size}")
    return 0

if __name__=="__main__":
    raise SystemExit(main())
