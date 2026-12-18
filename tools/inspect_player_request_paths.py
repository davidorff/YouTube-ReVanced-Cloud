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
    target_owners = {"Lakqf;", "Lakqq;", "Lakoo;", "Lakqn;", "Lakrc;", "Lakon;", "Lbaqi;", "Larof;", "Lpek;", "Lakgy;", "Lafhs;", "Lapjs;"}
    owner_methods = {owner: [] for owner in target_owners}
    reference_needles = {
        "Lakqf_constructor": "Lakqf;-><init>",
        "Lakqq_uri_builder": "Lakqq;->l()Landroid/net/Uri$Builder;",
        "Lakqq_url_string": "Lakqq;->d()Ljava/lang/String;",
        "Lakqq_headers": "Lakqq;->e()Ljava/util/Map;",
        "Lakqq_response_body": "Lakqq;->p()[B",
        "Lakqq_execute": "Lakqq;->a(Lbaqi;)Lcom/google/protobuf/MessageLite;",
        "Lakpz_factory": "Lakpz;->c(Lakqf;Lcom/google/protobuf/MessageLite;",
        "Lakrc_constructor": "Lakrc;-><init>(Larvf;Lapjs;Ljava/lang/String;Lbaqi;Z)V",
        "Larof_player_constructor": "Larof;-><init>(Larvf;Lapjs;ZLffq;Ljava/util/Set;Lbsja;Larjm;)V",
        "Larof_request_body": "Larof;->a()Lbaqi;",
        "Larof_route_methods": "Larof;->",
        "Lakrc_body_builder": "Lakrc;->a()Lbaqi;",
        "Lakon_player_request": "Lakon;->a()Lakpy;",
        "Lakqq_constructor": "Lakqq;-><init>(",
        "Lakqq_proto_body": "Lakqq;->k()[B",
        "Lakqq_request_context": "Lakqq;->W()Lapjs;",
        "Lakqq_route_context": "Lakqq;->X()Lapjs;",
        "Lakqq_header_map": "Lakqq;->e()Ljava/util/Map;",
        "Lakqq_url": "Lakqq;->d()Ljava/lang/String;",
        "Lakqf_request_proto": "Lakqf;->a()Lbaqi;",
        "Larvf_endpoint_dispatch": "Larvf;->y(Lapjs;Ljava/lang/String;)",
        "Lakoo_query_parameters": "Lakoo;->m()Ljava/util/Map;",
        "Lakoo_request_future": "Lakoo;->k()Lcom/google/common/util/concurrent/ListenableFuture;",
        "Lakgy_player_request": "Lakgy;->bM(Lapjs;)",
        "Lafhs_cronet_dispatch": "Lafhs;->aN(",
    }
    reference_hits = {name: [] for name in reference_needles}
    key_asig_candidates = []
    endpoint_constructor_candidates = []
    player_route_constructor_candidates = []
    special_methods = []
    for row in methods:
        path, owner, declaration, body = row
        block_text = "\n".join(body)
        if owner in target_owners:
            owner_methods[owner].append(row)
        for name, needle in reference_needles.items():
            matching_lines = [
                (line_no, line.strip())
                for line_no, line in enumerate(body, 1)
                if needle in line
            ]
            if matching_lines:
                reference_hits[name].append((row, matching_lines))
        sig = parse_method_signature(declaration)
        literals = set(re.findall(r'const-string(?:/jumbo)?\s+\w+,\s+"([^"]+)"', block_text))
        if "key" in literals and "asig" in literals:
            key_asig_candidates.append((row, sig, literals))
        if any(token in block_text for token in (
            "Landroid/net/Uri$Builder;->appendEncodedPath",
            "Landroid/net/Uri$Builder;->appendPath",
            "Landroid/net/Uri$Builder;->appendQueryParameter",
            "Landroid/net/Uri$Builder;->build()Landroid/net/Uri;"
        )) and ("Lakoo;" in block_text or "Lakqf;" in block_text or "youtubei/v1" in block_text):
            endpoint_constructor_candidates.append(row)
        if "Lakqf;-><init>" in block_text and any(
            term in literal.lower() for literal in literals for term in ("player", "get_watch", "initplayback")
        ):
            player_route_constructor_candidates.append((row, sorted(literals)))
        if (
            (owner == "Lakqq;" and any(token in declaration for token in (
                "m()Ljava/util/Map;", "p()[B", "a(Lbaqi;)"
            )))
            or (owner == "Lakgy;" and "bM(Lapjs;)" in declaration)
            or (owner == "Lakoo;" and "k()Lcom/google/common/util/concurrent/ListenableFuture;" in declaration)
            or (owner == "Lakqq;" and "constructor <init>" in declaration)
            or (owner == "Lakpg;" and any(name in declaration for name in (" A()Ljava/util/List;", " ac()V", " i()Ljava/util/Map;", " x()Ljava/lang/String;", "rm()[B")))
            or (owner == "Lakpz;" and " c(Lakqf;Lcom/google/protobuf/MessageLite;" in declaration)
            or (owner == "Larvf;" and " y(Lapjs;Ljava/lang/String;)" in declaration)
            or (owner == "Ldxs;" and " nA()Ljava/lang/Object;" in declaration)
            or (owner == "Laero;" and " e(Laery;)V" in declaration)
            or (owner == "Larof;" and "constructor <init>" in declaration)
            or (owner == "Lakqf;" and "a()Lbaqi;" in declaration)
            or (owner == "Larof;" and "a()Lbaqi;" in declaration)
            or (owner == "Lbaqi;" and "getVideoId()Ljava/lang/String;" in declaration)
            or (owner == "Lakrc;" and any(token in declaration for token in ("constructor <init>", "a()Lbaqi;")))
            or (owner == "Larof;" and any(token in declaration for token in ("constructor <init>", "a()Lbaqi;")))
            or (owner == "Larof;" and any(token in declaration for token in ("V()Laeww;", "X()L")))
            or (owner == "Lakon;" and "a()Lakpy;" in declaration)
            or (owner == "Lbaqi;" and "build()Lcom/google/protobuf/MessageLite;" in declaration)
        ):
            special_methods.append(row)

    video_id_getters = [row for row in methods if "getVideoId()Ljava/lang/String;" in row[2]]
    larof_builders = [
        row for row in owner_methods.get("Larof;", [])
        if "a()Lbaqi;" in row[2]
    ]
    print(f"LAROF_PLAYER_BODY_BUILDER_COUNT={len(larof_builders)}")
    for builder_index, row in enumerate(larof_builders, 1):
        path, owner, declaration, body = row
        print(f"\n=== LAROF_PLAYER_BODY_BUILDER_{builder_index} ===")
        print(f"SMALI_FILE={path.relative_to(root)}")
        print(f"DECLARATION={declaration}")
        important = re.compile(
            r"video.?id|getVideoId|setVideoId|MessageLite|Lcom/google/protobuf|"
            r"build\\(\\)Lcom/google/protobuf/MessageLite|videoId|playerRequest|"
            r"->a\\(\\)Lbaqi;|->build\\(\\)Lcom/google/protobuf/MessageLite;",
            re.IGNORECASE,
        )
        interesting = [
            i for i, line in enumerate(body)
            if important.search(line)
        ]
        shown = set()
        for i in interesting:
            start = max(0, i - 4)
            end = min(len(body), i + 5)
            for j in range(start, end):
                if j in shown:
                    continue
                shown.add(j)
                print(f"BODY[{j + 1}]={body[j].strip()[:700]}")
        print(f"LAROF_BUILDER_RELEVANT_LINE_COUNT={len(shown)}")

    larof_callers = [
        (row, [(n, line.strip()) for n, line in enumerate(row[3], 1) if "Larof;->a()Lbaqi;" in line])
        for row in methods
    ]
    larof_callers = [(row, calls) for row, calls in larof_callers if calls]
    print(f"LAROF_BODY_FACTORY_CALLER_METHOD_COUNT={len(larof_callers)}")
    for row, calls in larof_callers[:80]:
        path, owner, declaration, body = row
        print(f"LAROF_BODY_FACTORY_CALLER={path.relative_to(root)}:{owner}:{declaration}")
        for n, line in calls:
            print(f"  BODY[{n}]={line[:600]}")
    print(f"VIDEO_ID_STRING_GETTER_METHOD_COUNT={len(video_id_getters)}")
    for index, row in enumerate(video_id_getters[:200], 1):
        path, owner, declaration, body = row
        print(f"VIDEO_ID_GETTER_{index}={path.relative_to(root)}:{owner}:{declaration}")
        for line_no, line in enumerate(body, 1):
            if line.strip().startswith(("iget", "return-object", "invoke-", "move-result")):
                print(f"  BODY[{line_no}]={line.strip()[:400]}")

    print("\n=== FOCUSED INNER TUBE CALL GRAPH SUMMARY ===")
    for owner in sorted(target_owners):
        print(f"TARGET_OWNER_METHOD_COUNT[{owner}]={len(owner_methods[owner])}")
    for name in reference_needles:
        print(f"REFERENCE_HIT_COUNT[{name}]={len(reference_hits[name])}")
    print(f"KEY_ASIG_METHOD_COUNT={len(key_asig_candidates)}")
    print(f"INNER_TUBE_URI_CONSTRUCTOR_METHOD_COUNT={len(endpoint_constructor_candidates)}")
    print(f"PLAYER_ROUTE_CONSTRUCTOR_CANDIDATE_COUNT={len(player_route_constructor_candidates)}")
    print(f"SPECIAL_REQUEST_METHOD_COUNT={len(special_methods)}")

    for owner in sorted(target_owners):
        if not owner_methods[owner]:
            continue
        print(f"\n=== TARGET_OWNER {owner} ===")
        owner_path = owner_methods[owner][0][0]
        owner_lines = owner_path.read_text(encoding="utf-8", errors="replace").splitlines()
        for field_line in owner_lines:
            if field_line.startswith(".field "):
                print(f"FIELD[{owner}]={field_line.strip()}")
        for row in owner_methods[owner][:40]:
            path, method_owner, declaration, body = row
            if len(body) <= 100:
                emit_method(f"OWNER_METHOD {owner}", root, row)
            else:
                print(f"OWNER_METHOD[{owner}]={path.relative_to(root)}:{declaration}:BODY_LINES={len(body)}")

    for name, entries in reference_hits.items():
        print(f"\n=== REFERENCE CALLERS {name} ===")
        for row, matching_lines in entries[:100]:
            path, owner, declaration, body = row
            print(f"CALLER={path.relative_to(root)}:{owner}:{declaration}")
            for line_no, line in matching_lines:
                start_context = max(1, line_no - 2)
                end_context = min(len(body), line_no + 2)
                for context_no in range(start_context, end_context + 1):
                    print(f"  BODY[{context_no}]={body[context_no - 1].strip()[:500]}")

    for row in special_methods:
        emit_method("SPECIAL_INNERTUBE_REQUEST_METHOD", root, row)
    for row, literals in player_route_constructor_candidates[:100]:
        path, owner, declaration, body = row
        print(f"\n=== PLAYER_ROUTE_CONSTRUCTOR ===")
        print(f"CALLER={path.relative_to(root)}:{owner}:{declaration}")
        print(f"ROUTE_LITERALS={';'.join(literals)}")
        for line_no, line in enumerate(body, 1):
            if "Lakqf;-><init>" in line or any(
                token in line.lower() for token in ('player', 'get_watch', 'initplayback')
            ):
                print(f"  BODY[{line_no}]={line.strip()[:700]}")

    for index, (row, sig, literals) in enumerate(key_asig_candidates[:80], 1):
        emit_method(f"KEY_ASIG_URI_CANDIDATE_{index}", root, row)
        print(f"KEY_ASIG_RETURN_TYPE={sig['return'] if sig else 'UNKNOWN'}")
        print(f"KEY_ASIG_METHOD_LITERALS={';'.join(sorted(literals))}")
    for index, row in enumerate(endpoint_constructor_candidates[:80], 1):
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
