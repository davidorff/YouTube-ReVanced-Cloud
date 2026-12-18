#!/usr/bin/env python3
"""Read-only inventory of YouTube 21.39.525 Player/Cronet request paths.

This scanner does not patch APKs. It inventories the exact upstream ReVanced
Spoof fingerprint and nearby endpoint-construction methods in decoded smali.
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path

URL_BUILDER = "Lorg/chromium/net/CronetEngine;->newUrlRequestBuilder"
URL_BUILDER_RETURNS = {
    "Lorg/chromium/net/UrlRequest;",
    "Lorg/chromium/net/UrlRequest$Builder;",
}
ENDPOINT_TERMS = (
    "youtubei/v1/player",
    "youtubei.googleapis.com",
    "get_watch",
    "initplayback",
    "reel_item_watch",
    "youtubei/v1",
)
TOKEN_RE = re.compile(r"\[(?:\[)*(?:L[^;]+;|[ZBSCIJFD])|L[^;]+;|[ZBSCIJFD]")


def parse_types(desc: str) -> list[str]:
    result: list[str] = []
    i = 0
    while i < len(desc):
        start = i
        while i < len(desc) and desc[i] == "[":
            i += 1
        if i >= len(desc):
            break
        if desc[i] == "L":
            end = desc.find(";", i)
            if end < 0:
                break
            i = end + 1
        else:
            i += 1
        result.append(desc[start:i])
    return result


def parse_method_signature(declaration: str):
    match = re.search(r"\((.*)\)(\S+)$", declaration)
    if not match:
        return None
    prefix = declaration.split("(", 1)[0].split()
    return {
        "flags": prefix[1:],
        "name": prefix[-1] if prefix else "",
        "params": parse_types(match.group(1)),
        "return": match.group(2),
    }


def iter_methods(root: Path):
    for path in sorted(root.glob("smali*/**/*.smali")):
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        class_decl = next((x.strip() for x in lines if x.startswith(".class ")), "")
        owner_match = re.search(r"(L[^ ]+;)$", class_decl)
        owner = owner_match.group(1) if owner_match else "UNKNOWN"
        i = 0
        while i < len(lines):
            if not lines[i].startswith(".method "):
                i += 1
                continue
            start = i
            end = next((j for j in range(start + 1, len(lines)) if lines[j].strip() == ".end method"), start)
            declaration = lines[start].strip()
            body = lines[start:end + 1]
            yield path, owner, declaration, body
            i = end + 1


def emit_method(label: str, root: Path, record, include_body: bool = True):
    path, owner, declaration, body = record
    print(f"\n=== {label} ===")
    print(f"SMALI_FILE={path.relative_to(root)}")
    print(f"OWNER={owner}")
    print(f"DECLARATION={declaration}")
    for n, line in enumerate(body, 1):
        if not line.strip():
            continue
        if include_body:
            print(f"BODY[{n}]={line.strip()[:700]}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("decoded_root", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    root = args.decoded_root.resolve()
    if not root.is_dir():
        raise SystemExit(f"Decoded root does not exist: {root}")

    methods = list(iter_methods(root))
    cronet = []
    exact = []
    endpoint_methods = []
    endpoint_strings = []
    for path, owner, declaration, body in methods:
        block = "\n".join(body)
        sig = parse_method_signature(declaration)
        calls = [line.strip() for line in body if URL_BUILDER in line]
        if calls:
            row = (path, owner, declaration, body)
            cronet.append((row, calls))
            if sig:
                params = sig["params"]
                valid_shape = (
                    len(params) in (6, 7, 8)
                    and len(params) > 1
                    and params[1] == "Ljava/util/Map;"
                    and sig["return"] in URL_BUILDER_RETURNS
                    and "public" in sig["flags"]
                    and "static" in sig["flags"]
                )
                if valid_shape:
                    exact.append((row, calls, sig))
        if any(term in block for term in ENDPOINT_TERMS):
            endpoint_methods.append((path, owner, declaration, body))
        for line_no, line in enumerate(body, 1):
            if not line.startswith(("    const-string", "    const-string/jumbo")):
                continue
            low = line.lower()
            if any(term in low for term in ("youtubei", "get_watch", "initplayback", "player")):
                endpoint_strings.append((path, owner, declaration, line_no, line.strip()))

    print("=== SUMMARY ===")
    print(f"SMALI_METHOD_COUNT={len(methods)}")
    print(f"CRONET_NEW_URL_REQUEST_BUILDER_METHOD_COUNT={len(cronet)}")
    print(f"OFFICIAL_SPOOF_FINGERPRINT_SHAPE_COUNT={len(exact)}")
    print(f"METHODS_CONTAINING_PLAYER_ENDPOINT_TERMS_COUNT={len(endpoint_methods)}")
    print(f"PLAYER_ENDPOINT_STRING_REFERENCE_COUNT={len(endpoint_strings)}")

    for index, (row, calls) in enumerate(cronet, 1):
        emit_method(f"CRONET_BUILDER_CANDIDATE_{index}", root, row)
        for call in calls:
            print(f"CRONET_CALL={call}")
    for index, (row, calls, sig) in enumerate(exact, 1):
        print(f"\n=== OFFICIAL_FINGERPRINT_MATCH_{index} ===")
        print(f"SMALI_FILE={row[0].relative_to(root)}")
        print(f"OWNER={row[1]}")
        print(f"DECLARATION={row[2]}")
        print(f"PARAMETER_COUNT={len(sig['params'])}")
        print(f"PARAMETER_1={sig['params'][1]}")
        print(f"RETURN_TYPE={sig['return']}")
        for call in calls:
            print(f"CRONET_CALL={call}")
    for index, row in enumerate(endpoint_methods[:180], 1):
        emit_method(f"PLAYER_ENDPOINT_METHOD_{index}", root, row)
    for index, entry in enumerate(endpoint_strings[:300], 1):
        path, owner, declaration, line_no, line = entry
        print(f"PLAYER_ENDPOINT_STRING_{index}={path.relative_to(root)}:{owner}:{declaration}:BODY_LINE={line_no}:{line}")


    # Focused call-graph inventory around InnerTube request objects and endpoint construction.
    target_owners = {"Lakqf;", "Lakqq;", "Lakoo;", "Lakqn;", "Lapjs;", "Lpek;", "Lakgy;", "Lafhs;"}
    owner_methods = {owner: [] for owner in target_owners}
    cross_refs = {owner: [] for owner in target_owners}
    key_asig_candidates = []
    endpoint_constructor_candidates = []
    for row in methods:
        path, owner, declaration, body = row
        block = "\n".join(body)
        if owner in target_owners:
            owner_methods[owner].append(row)
        for target in target_owners:
            if target + "->" in block:
                cross_refs[target].append(row)
        sig = parse_method_signature(declaration)
        literals = set(re.findall(r'const-string(?:/jumbo)?\s+\w+,\s+"([^"]+)"', block))
        if "key" in literals and "asig" in literals:
            key_asig_candidates.append((row, sig, literals))
        if any(token in block for token in (
            "Landroid/net/Uri$Builder;->appendEncodedPath",
            "Landroid/net/Uri$Builder;->appendPath",
            "Landroid/net/Uri$Builder;->appendQueryParameter",
            "Landroid/net/Uri$Builder;->build()Landroid/net/Uri;"
        )) and ("Lakoo;" in block or "Lakqf;" in block or "youtubei/v1" in block):
            endpoint_constructor_candidates.append(row)

    print("\n=== FOCUSED INNER TUBE CALL GRAPH SUMMARY ===")
    for owner in sorted(target_owners):
        print(f"TARGET_OWNER_METHOD_COUNT[{owner}]={len(owner_methods[owner])}")
        print(f"CROSS_REFERENCE_METHOD_COUNT[{owner}]={len(cross_refs[owner])}")
    print(f"KEY_ASIG_METHOD_COUNT={len(key_asig_candidates)}")
    print(f"INNER_TUBE_URI_CONSTRUCTOR_METHOD_COUNT={len(endpoint_constructor_candidates)}")

    for owner in sorted(target_owners):
        if not owner_methods[owner] and not cross_refs[owner]:
            continue
        print(f"\n=== TARGET_OWNER {owner} ===")
        owner_path = owner_methods[owner][0][0] if owner_methods[owner] else None
        if owner_path is not None:
            owner_lines = owner_path.read_text(encoding="utf-8", errors="replace").splitlines()
            for field_line in owner_lines:
                if field_line.startswith(".field "):
                    print(f"FIELD[{owner}]={field_line.strip()}")
        for row in owner_methods[owner]:
            emit_method(f"OWNER_METHOD {owner}", root, row)
        print(f"\n=== METHODS_REFERENCING {owner} ===")
        seen = set()
        for row in cross_refs[owner]:
            identity = (str(row[0]), row[1], row[2])
            if identity in seen or row[1] == owner:
                continue
            seen.add(identity)
            emit_method(f"CALLER_OF {owner}", root, row)

    for index, (row, sig, literals) in enumerate(key_asig_candidates, 1):
        emit_method(f"KEY_ASIG_URI_CANDIDATE_{index}", root, row)
        print(f"KEY_ASIG_RETURN_TYPE={sig['return'] if sig else 'UNKNOWN'}")
        print(f"KEY_ASIG_METHOD_LITERALS={';'.join(sorted(literals))}")
    for index, row in enumerate(endpoint_constructor_candidates, 1):
        emit_method(f"INNER_TUBE_URI_CONSTRUCTOR_{index}", root, row)

    # Fail closed only if the stock DEX contains no Cronet builder caller at all.
    if not cronet:
        print("PLAYER_REQUEST_PATH_AUDIT=FAIL_NO_CRONET_BUILDER_CALLERS")
        return 2
    print("PLAYER_REQUEST_PATH_AUDIT=PASS_INVENTORY_ONLY")
    print("NOTE=This is a static inventory; endpoint ownership and runtime selection still require review.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
