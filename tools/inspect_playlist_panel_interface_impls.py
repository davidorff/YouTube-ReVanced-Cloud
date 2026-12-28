#!/usr/bin/env python3
"""Find concrete EngagementPanel interface implementations and their update methods."""
from __future__ import annotations
import re
import sys
from pathlib import Path

if len(sys.argv) != 3:
    raise SystemExit("Usage: inspect_playlist_panel_interface_impls.py <decoded-root> <report>")
root = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted(root.glob("smali*/**/*.smali"))
targets = {
    "l(Lbelj;Lbgqv;Lauak;)V",
    "mm(Laton;)V",
    "y(Lbelj;Lbcxo;)Z",
    "J()Lbelj;",
    "mk()Landroid/view/View;",
    "a(Lajrl;Ljava/util/Map;)V",
    "a(Lajrl;Ljava/util/Map;)",
    "<init>",
}
records = []
callback_records = []
class_total = 0
impl_total = 0
callback_impl_total = 0
for path in files:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        continue
    class_line = next((x for x in lines if x.startswith(".class ")), "")
    mm = re.search(r"(L[^ ]+;)$", class_line)
    owner = mm.group(1) if mm else "UNKNOWN"
    super_line = next((x for x in lines if x.startswith(".super ")), "")
    implements = [x.split(None,1)[1] for x in lines if x.startswith(".implements ")]
    methods=[]
    i=0
    while i<len(lines):
        if not lines[i].startswith(".method "):
            i+=1; continue
        start=i
        end=next((j for j in range(start+1,len(lines)) if lines[j]==".end method"),start)
        decl=lines[start]
        if any(t in decl for t in targets):
            methods.append((decl,lines[start:end+1]))
        i=end+1
    class_total += 1
    if "Lajrl;" in implements:
        impl_total += 1
        if methods:
            records.append((path.relative_to(root).as_posix(),owner,super_line,implements,methods))
    if "Lajwf;" in implements:
        callback_impl_total += 1
        selected = [(d,b) for d,b in methods if "a(Lajrl;Ljava/util/Map;)V" in d]
        if selected:
            callback_records.append((path.relative_to(root).as_posix(),owner,super_line,implements,selected))
# Also collect likely base classes with exact methods when no direct interface marker.
direct_owners={r[1] for r in records}
report=[]
def add(s=""): report.append(str(s))
add("PLAYLIST_PANEL_INTERFACE_IMPL_AUDIT=START")
add(f"SMALI_FILE_COUNT={len(files)}")
add(f"CLASS_COUNT={class_total}")
add(f"DIRECT_LAJRL_IMPLEMENTER_COUNT={impl_total}")
add(f"IMPLEMENTERS_WITH_TARGET_METHODS={len(records)}")
add(f"DIRECT_LAJWF_CALLBACK_IMPLEMENTER_COUNT={callback_impl_total}")
add(f"CALLBACK_IMPLEMENTERS_WITH_TARGET_METHOD={len(callback_records)}")
for n,(rel,owner,sup,impls,methods) in enumerate(records,1):
    add(f"\n=== IMPLEMENTER_{n} ===")
    add(f"FILE={rel}")
    add(f"OWNER={owner}")
    add(f"SUPER={sup}")
    add(f"IMPLEMENTS={';'.join(impls)}")
    for decl,body in methods:
        add(f"\n--- METHOD {decl} ---")
        add("\n".join(body))
        add("--- END METHOD ---")
    add(f"=== END_IMPLEMENTER_{n} ===")
for n,(rel,owner,sup,impls,methods) in enumerate(callback_records,1):
    add(f"\n=== LAJWF_CALLBACK_IMPLEMENTER_{n} ===")
    add(f"FILE={rel}")
    add(f"OWNER={owner}")
    add(f"SUPER={sup}")
    add(f"IMPLEMENTS={';'.join(impls)}")
    for decl,body in methods:
        add(f"\n--- METHOD {decl} ---")
        add("\n".join(body))
        add("--- END METHOD ---")
    add(f"=== END_LAJWF_CALLBACK_IMPLEMENTER_{n} ===")
add("\nPLAYLIST_PANEL_INTERFACE_IMPL_AUDIT=COMPLETE")
out.parent.mkdir(parents=True,exist_ok=True)
out.write_text("\n".join(report)+"\n",encoding="utf-8")
print(f"SMALI_FILE_COUNT={len(files)}")
print(f"DIRECT_LAJRL_IMPLEMENTER_COUNT={impl_total}")
print(f"DIRECT_LAJWF_CALLBACK_IMPLEMENTER_COUNT={callback_impl_total}")
print(f"CALLBACK_IMPLEMENTERS_WITH_TARGET_METHOD={len(callback_records)}")
print(f"IMPLEMENTERS_WITH_TARGET_METHODS={len(records)}")
for n,(rel,owner,sup,impls,methods) in enumerate(records,1):
    print(f"IMPLEMENTER_{n}={owner} FILE={rel} METHODS={len(methods)}")
for n,(rel,owner,sup,impls,methods) in enumerate(callback_records,1):
    print(f"CALLBACK_IMPLEMENTER_{n}={owner} FILE={rel} METHODS={len(methods)}")
print("PLAYLIST_PANEL_INTERFACE_IMPL_AUDIT=COMPLETE")
