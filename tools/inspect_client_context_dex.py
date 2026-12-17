#!/usr/bin/env python3
"""Inspect official YouTube DEX for ClientContextHookPatch replacement fingerprints."""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
output = Path(sys.argv[2])
client_info = "Lcom/google/protos/youtube/api/innertube/InnertubeContext$ClientInfo;"
old_marker = "Authentication changed while request was being made"
endpoint_markers = (
    "browseId", "guide", "reel/create_reel_items",
    "reel/reel_item_watch", "reel/reel_watch_sequence", "searchFormData",
)
smali = sorted(root.glob("smali*/**/*.smali"))
classes = {}
methods = []

for path in smali:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        continue
    class_line = next((x for x in lines if x.startswith(".class ")), "")
    match = re.search(r"(L[^ ]+;)$", class_line)
    owner = match.group(1) if match else "UNKNOWN"
    fields = [x for x in lines if x.startswith(".field ")]
    classes[owner] = fields

    i = 0
    while i < len(lines):
        if not lines[i].startswith(".method "):
            i += 1
            continue
        start = i
        end = next(
            (j for j in range(start + 1, len(lines)) if lines[j] == ".end method"),
            start,
        )
        methods.append((path.relative_to(root), owner, lines[start], lines[start:end + 1]))
        i = end + 1

report = []


def add(value=""):
    report.append(str(value))


add("CLIENT_CONTEXT_DEX_INSPECTION=START")
add(f"SMALI_FILE_COUNT={len(smali)}")
add(f"CLASS_COUNT={len(classes)}")
add(f"METHOD_COUNT={len(methods)}")
add(f"CLIENT_INFO_DESCRIPTOR={client_info}")

old = [m for m in methods if old_marker in "\n".join(m[3])]
add(f"OLD_AUTHENTICATION_LISTENER_EXACT_MATCH_COUNT={len(old)}")
for n, (path, owner, declaration, body) in enumerate(old, 1):
    add(f"\n=== OLD_AUTH_LISTENER_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add("\n".join(body))

# Locate the method shape used by the old dummy ClientContext body matcher.
# In that method, the owner of the IGET_OBJECT field named instance is the
# builder class returned by the missing authentication listener getter.
instance_ref = re.compile(
    r"\b(?:iget|sget)-object\s+[^,]+,\s*[^,]+,\s*(L[^;]+;)->instance:(\S+)"
)
dummy_methods = []
builder_owners = {}
for path, owner, declaration, body in methods:
    text = "\n".join(body)
    if "10.29" not in text or client_info not in text or "iput-object" not in text:
        continue
    dummy_methods.append((path, owner, declaration, body))
    for builder_owner, field_type in instance_ref.findall(text):
        builder_owners.setdefault(builder_owner, set()).add(field_type)

add(f"\nDUMMY_CLIENT_CONTEXT_METHOD_CANDIDATE_COUNT={len(dummy_methods)}")
for n, (path, owner, declaration, body) in enumerate(dummy_methods[:40], 1):
    add(f"\n=== DUMMY_CLIENT_CONTEXT_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add("\n".join(body))

add(f"\nMESSAGE_LITE_BUILDER_OWNER_CANDIDATE_COUNT={len(builder_owners)}")
for owner, field_types in sorted(builder_owners.items()):
    add(f"\nBUILDER_OWNER={owner}")
    add(f"INSTANCE_FIELD_TYPES={';'.join(sorted(field_types))}")
    for field in classes.get(owner, []):
        add(f"BUILDER_FIELD={field}")

# Replacement candidates for the original private-final-void listener matcher:
# a no-argument invoke-virtual whose return type is one of the builder owners.
noarg_object_call = re.compile(r"->([^\s(]+)\(\)(L[^ ]+;)")
listeners = []
for path, owner, declaration, body in methods:
    if (
        ")V" not in declaration
        or not re.search(r"\bprivate\b", declaration)
        or not re.search(r"\bfinal\b", declaration)
    ):
        continue
    matches = []
    for line in body:
        if "invoke-virtual" not in line:
            continue
        match = noarg_object_call.search(line)
        if match and match.group(2) in builder_owners:
            matches.append((match.group(2), line.strip()))
    if matches:
        listeners.append((path, owner, declaration, body, matches))

add(f"\nPRIVATE_FINAL_VOID_LISTENER_CANDIDATE_COUNT={len(listeners)}")
for n, (path, owner, declaration, body, matches) in enumerate(listeners, 1):
    add(f"\n=== AUTH_LISTENER_CANDIDATE_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    for returned_owner, call in matches:
        add(f"BUILDER_RETURN_OWNER={returned_owner}\nBUILDER_CALL={call}")
    add("\n".join(body))

# Inventory ClientInfo field declarations and every method which refers to it.
client_info_fields = [
    (owner, field)
    for owner, fields in classes.items()
    for field in fields
    if client_info in field
]
client_info_methods = [
    method for method in methods if client_info in "\n".join(method[3])
]
add(f"\nCLIENT_INFO_FIELD_DECLARATION_COUNT={len(client_info_fields)}")
for owner, field in client_info_fields[:250]:
    add(f"CLIENT_INFO_FIELD owner={owner} {field}")
add(f"\nCLIENT_INFO_REFERENCING_METHOD_COUNT={len(client_info_methods)}")
for n, (path, owner, declaration, body) in enumerate(client_info_methods[:100], 1):
    add(f"\n=== CLIENT_INFO_METHOD_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add("\n".join(body))

# The constructor and endpoint markers used by the upstream patch must also be
# audited; a listener-only replacement is insufficient if these changed too.
structural_markers = (
    "Android Wear", "Android Automotive", "Android",
    *endpoint_markers,
)
structural = [
    method
    for method in methods
    if any(marker in "\n".join(method[3]) for marker in structural_markers)
]
add(f"\nCONSTRUCTOR_AND_ENDPOINT_MARKER_METHOD_COUNT={len(structural)}")
for n, (path, owner, declaration, body) in enumerate(structural[:120], 1):
    add(f"\n=== STRUCTURAL_MARKER_METHOD_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add("\n".join(body))

add("\nCLIENT_CONTEXT_DEX_INSPECTION=COMPLETE")
output.write_text("\n".join(report) + "\n", encoding="utf-8")
print("\n".join(report))
print(f"INSPECTION_REPORT={output}")
