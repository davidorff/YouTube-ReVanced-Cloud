#!/usr/bin/env python3
"""Inspect official YouTube DEX for ClientContextHookPatch replacement fingerprints."""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
output = Path(sys.argv[2])
client_info = "Lcom/google/protos/youtube/api/innertube/InnertubeContext$ClientInfo;"
inner_tube_context = "Lcom/google/protos/youtube/api/innertube/InnertubeContext$InnerTubeContext;"
old_marker = "Authentication changed while request was being made"
endpoint_markers = (
    "browseId", "guide", "reel/create_reel_items",
    "reel/reel_item_watch", "reel/reel_watch_sequence", "searchFormData",
)
auth_terms = re.compile(
    r"authentication|authenticate|authorization|oauth|credential|"
    r"auth state|auth changed|sign in|sign out|signed in|signed out|"
    r"request was being made|identity token|refresh token",
    re.I,
)
smali = sorted(root.glob("smali*/**/*.smali"))
classes = {}
methods = []
class_headers = {}
class_metadata = {}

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
    class_headers[owner] = class_line
    class_metadata[owner] = [x for x in lines if x.startswith(('.super ', '.implements '))]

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
add(f"INNER_TUBE_CONTEXT_DESCRIPTOR={inner_tube_context}")

old = [m for m in methods if old_marker in "\n".join(m[3])]
add(f"OLD_AUTHENTICATION_LISTENER_EXACT_MATCH_COUNT={len(old)}")
for n, (path, owner, declaration, body) in enumerate(old, 1):
    add(f"\n=== OLD_AUTH_LISTENER_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add("\n".join(body))

# The first matching IGET_OBJECT field named "instance" is the field captured
# by the upstream composingFirstMethod fingerprint (instruction index 0).
instance_ref = re.compile(
    r"\b(?:iget|sget)-object\s+[^,]+,\s*[^,]+,\s*(L[^;]+;)->instance:(\S+)"
)
dummy_methods = []
first_instance_refs = []
builder_owners = {}
for path, owner, declaration, body in methods:
    text = "\n".join(body)
    if "10.29" not in text or client_info not in text or "iput-object" not in text:
        continue
    dummy_methods.append((path, owner, declaration, body))
    refs = instance_ref.findall(text)
    if refs:
        first_instance_refs.append((path, owner, declaration, refs[0]))
        builder_owner, field_type = refs[0]
        builder_owners.setdefault(builder_owner, set()).add(field_type)

add(f"\nDUMMY_CLIENT_CONTEXT_METHOD_CANDIDATE_COUNT={len(dummy_methods)}")
for n, (path, owner, declaration, body) in enumerate(dummy_methods[:20], 1):
    add(f"\n=== DUMMY_CLIENT_CONTEXT_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add("\n".join(body))

add(f"\nFIRST_INSTANCE_FIELD_REFERENCE_COUNT={len(first_instance_refs)}")
for path, owner, declaration, ref in first_instance_refs:
    add(f"FIRST_INSTANCE_FIELD file={path} method_owner={owner} method={declaration} field_owner={ref[0]} field_type={ref[1]}")

add(f"\nMESSAGE_LITE_BUILDER_OWNER_CANDIDATE_COUNT={len(builder_owners)}")
for owner, field_types in sorted(builder_owners.items()):
    add(f"\nBUILDER_OWNER={owner}")
    add(f"INSTANCE_FIELD_TYPES={';'.join(sorted(field_types))}")
    add(f"BUILDER_CLASS_HEADER={class_headers.get(owner, 'NOT_FOUND')}")
    for field in classes.get(owner, []):
        add(f"BUILDER_FIELD={field}")

# Candidate listener methods must return the first builder-owner type. Retain
# all method declarations and report semantic strings separately.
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

# Scan the entire DEX for authentication/identity/session strings. This is
# broader than the obsolete literal and can identify replacement callbacks.
auth_string_methods = []
auth_string_count = 0
for path, owner, declaration, body in methods:
    hits = []
    for line in body:
        if "const-string" in line:
            match = re.search(r'"([^"]*)"', line)
            if match and auth_terms.search(match.group(1)):
                hits.append(match.group(1))
    if hits:
        auth_string_count += len(hits)
        auth_string_methods.append((path, owner, declaration, hits, body))

add(f"\nAUTHENTICATION_RELATED_STRING_COUNT={auth_string_count}")
add(f"AUTHENTICATION_RELATED_STRING_METHOD_COUNT={len(auth_string_methods)}")
for n, (path, owner, declaration, hits, body) in enumerate(auth_string_methods[:250], 1):
    add(f"\n=== AUTH_STRING_METHOD_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    for hit in hits:
        add(f"AUTH_STRING={hit}")
    add("\n".join(body))

# Audit endpoint markers independently; the old report's Android substring
# filter could hide these behind a generic first-N limit.
endpoint_hits = []
for path, owner, declaration, body in methods:
    text = "\n".join(body)
    hits = [marker for marker in endpoint_markers if marker in text]
    if hits:
        endpoint_hits.append((path, owner, declaration, hits, body))
add(f"\nENDPOINT_MARKER_METHOD_COUNT={len(endpoint_hits)}")
for n, (path, owner, declaration, hits, body) in enumerate(endpoint_hits, 1):
    add(f"\n=== ENDPOINT_MARKER_METHOD_{n} ===\nFILE={path}\nOWNER={owner}\nMETHOD={declaration}")
    add(f"ENDPOINT_MARKERS={';'.join(hits)}")
    add("\n".join(body))

# Enumerate key classes in full. Their call sites and inheritance are needed to
# prove whether Lakoo.H() can safely replace the old listener-discovered method.
key_classes = {
    "Lbaou;", "Lakoo;", "Lakqv;", "Lakqf;", "Lakrc;", "Larny;",
    "Laoci;", "Lakox;", "Lkse;",
}
for target in sorted(key_classes):
    add(f"\n=== KEY_CLASS_{target} ===")
    add(f"CLASS_HEADER={class_headers.get(target, 'NOT_FOUND')}")
    for field in classes.get(target, []):
        add(f"FIELD={field}")
    target_methods = [m for m in methods if m[1] == target]
    add(f"METHOD_COUNT={len(target_methods)}")
    for path, owner, declaration, body in target_methods:
        add(f"\n--- KEY_METHOD file={path} owner={owner} method={declaration} ---")
        add("\n".join(body))

# Exact caller inventory for candidate context-builder accessors and suspected
# callback entry points. Method owners in call sites are retained for hierarchy
# and compatibility analysis.
reference_patterns = (
    "Lakoo;->H()Lbaou;",
    "Lakqv;->f(Lbfsc;)V",
    "Larny;->i(Lbaou;)V",
)
for reference in reference_patterns:
    callsites = []
    for path, owner, declaration, body in methods:
        for index, line in enumerate(body):
            if reference in line:
                callsites.append((path, owner, declaration, index + 1, line.strip()))
    add(f"\nREFERENCE_CALLSITE_COUNT {reference} = {len(callsites)}")
    for path, owner, declaration, index, line in callsites[:500]:
        add(f"CALLSITE reference={reference} file={path} owner={owner} method={declaration} body_line={index} instruction={line}")

# Determine whether the endpoint request classes can inherit the generic
# Lakoo.H()Lbaou; builder accessor used by internal request-context handlers.
endpoint_classes = {
    "Laktg;", "Lakwl;", "Lakrc;", "Lasuk;", "Lasum;", "Lalba;",
    "Lakoo;", "Lakqf;", "Lakqv;", "Lakqq;", "Laof;", "Larnj;", "Larnx;",
}
add("\n=== ENDPOINT_CLASS_HIERARCHY_AND_METHOD_INVENTORY ===")
for target in sorted(endpoint_classes):
    add(f"\nENDPOINT_CLASS={target}")
    add(f"CLASS_HEADER={class_headers.get(target, 'NOT_FOUND')}")
    for item in class_metadata.get(target, []):
        add(f"CLASS_TYPE={item}")
    for field in classes.get(target, []):
        add(f"FIELD={field}")
    target_methods = [m for m in methods if m[1] == target]
    add(f"METHOD_COUNT={len(target_methods)}")
    for path, owner, declaration, body in target_methods:
        add(f"METHOD_DECLARATION file={path} owner={owner} method={declaration}")
        # Retain full bodies only for constructor/getter and no-argument
        # protected-final void injection candidates.
        if (
            "constructor <init>" in declaration
            or declaration.endswith("H()Lbaou;")
            or declaration.endswith("km()Ljava/lang/String;")
            or re.search(r"\bprotected\b.*\bfinal\b.*\(\)V$", declaration)
        ):
            add("\n".join(body))

# Enumerate endpoint-like string constants, including possible replacements
# for the missing reel/create_reel_items endpoint literal.
reel_strings = []
for path, owner, declaration, body in methods:
    for line in body:
        if "const-string" not in line:
            continue
        match = re.search(r'"([^"]*)"', line)
        if match and match.group(1).lower().startswith("reel/"):
            reel_strings.append((path, owner, declaration, match.group(1)))
add(f"\nREEL_ENDPOINT_STRING_COUNT={len(reel_strings)}")
for path, owner, declaration, value in reel_strings:
    add(f"REEL_ENDPOINT_STRING file={path} owner={owner} method={declaration} value={value}")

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
# audited; endpoint markers above are not subject to this truncation.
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
