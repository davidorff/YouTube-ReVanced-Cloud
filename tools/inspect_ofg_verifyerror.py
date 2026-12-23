from __future__ import annotations
import difflib, re, sys
from pathlib import Path

ROOTS = {"stock": Path(sys.argv[1]), "candidate": Path(sys.argv[2])}
OUT = Path(sys.argv[3])
OWNER = "Lofg;"
TARGET = "E()V"

def parse_class(path):
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    match = re.search(r"(L[^ ]+;)$", next((x for x in lines if x.startswith(".class ")), ""))
    owner = match.group(1) if match else ""
    methods = {}
    i = 0
    while i < len(lines):
        if not lines[i].startswith(".method "):
            i += 1
            continue
        start = i
        end = next((j for j in range(start + 1, len(lines)) if lines[j] == ".end method"), start)
        decl = lines[start]
        signature = decl.split()[-1] if decl.split() else decl
        methods[signature] = {"declaration": decl, "body": lines[start:end + 1]}
        i = end + 1
    return owner, methods

def find_class(root):
    found = []
    for path in sorted(root.glob("smali*/**/*.smali")):
        try:
            owner, methods = parse_class(path)
        except OSError:
            continue
        if owner == OWNER:
            found.append((path, methods))
    return found

def executable_lines(body):
    skip = (".line ", ".local ", ".end local", ".restart local", ".param ",
            ".prologue", ".epilogue", ".source ", ".catch ", ".catchall ")
    for i, line in enumerate(body):
        s = line.strip()
        if not s or s.startswith(("#", ":", ".")) or s.startswith(skip):
            continue
        yield i, s

def move_result_pairs(body):
    insns = list(executable_lines(body))
    return [(insns[k - 1][1] if k else "<METHOD-ENTRY>", insn)
            for k, (_, insn) in enumerate(insns) if insn.startswith("move-result")]

def main():
    report = []
    emit = report.append
    emit("YouTube 21.39.525 — ofg.E()V VerifyError DEX comparison")
    emit(f"TARGET_DESCRIPTOR={OWNER}")
    emit(f"TARGET_METHOD={TARGET}")
    found = {}
    for label, root in ROOTS.items():
        matches = find_class(root)
        emit(f"\n{label.upper()}_TARGET_CLASS_MATCHES={len(matches)}")
        if not matches:
            continue
        path, methods = matches[0]
        found[label] = (path, methods)
        emit(f"{label.upper()}_CLASS_FILE={path.relative_to(root)}")
        emit(f"{label.upper()}_METHOD_COUNT={len(methods)}")
        emit(f"{label.upper()}_E_METHOD_PRESENT={TARGET in methods}")
        emit(f"{label.upper()}_E_NAMED_METHODS=" + ";".join(k for k in methods if k.startswith("E(")))
        if TARGET in methods:
            body = methods[TARGET]["body"]
            emit(f"{label.upper()}_E_DECLARATION={methods[TARGET]['declaration']}")
            emit(f"{label.upper()}_E_BODY_LINES={len(body)}")
            for previous, result in move_result_pairs(body):
                emit(f"{label.upper()}_MOVE_RESULT_PAIR previous=[{previous}] result=[{result}]")
            refs = [x.strip() for x in body if "Lapp/revanced/" in x]
            emit(f"{label.upper()}_E_REVANCED_REFERENCE_COUNT={len(refs)}")
            for item in refs:
                emit(f"{label.upper()}_E_REVANCED_REF={item}")

    if "stock" in found and "candidate" in found:
        sm, cm = found["stock"][1], found["candidate"][1]
        emit("\n=== METHOD SET DIFFERENCES IN Lofg; ===")
        keys = sorted(set(sm) | set(cm))
        changed = [k for k in keys if k not in sm or k not in cm or sm[k]["body"] != cm[k]["body"]]
        emit(f"CHANGED_METHOD_COUNT={len(changed)}")
        for key in changed:
            emit(f"CHANGED_METHOD={key}")
        if TARGET in sm and TARGET in cm:
            emit("\n=== STOCK OFG.E()V ===")
            emit("\n".join(sm[TARGET]["body"]))
            emit("\n=== CANDIDATE OFG.E()V ===")
            emit("\n".join(cm[TARGET]["body"]))
            emit("\n=== UNIFIED DIFF STOCK -> CANDIDATE OFG.E()V ===")
            emit("\n".join(difflib.unified_diff(sm[TARGET]["body"], cm[TARGET]["body"],
                fromfile="stock/ofg.smali:E()V", tofile="v9979/ofg.smali:E()V", lineterm="")))
        else:
            emit("TARGET_METHOD_DIFF=NOT_POSSIBLE_METHOD_MISSING")

    OUT.write_text("\n".join(report) + "\n", encoding="utf-8")
    print(f"REPORT_PATH={OUT}")
    print(f"REPORT_BYTES={OUT.stat().st_size}")
    complete = ("stock" in found and "candidate" in found and TARGET in found["stock"][1]
                and TARGET in found["candidate"][1])
    print("OFG_VERIFYERROR_DEX_COMPARISON=COMPLETE" if complete else "OFG_VERIFYERROR_DEX_COMPARISON=INCOMPLETE")
    print("\n".join(report[-min(len(report), 220):]))

if __name__ == "__main__":
    main()
