#!/usr/bin/env python3
"""Reject DEX smali where move-result consumes a void or invalid producer."""
from __future__ import annotations

import re
import sys
from pathlib import Path

INVOKE_PREFIXES = (
    "invoke-virtual", "invoke-super", "invoke-direct", "invoke-static",
    "invoke-interface", "invoke-polymorphic", "invoke-custom",
)
MOVE_RESULT_KIND = {
    "move-result": "primitive",
    "move-result-object": "object",
    "move-result-wide": "wide",
}
METHOD_RETURN_RE = re.compile(r"->[^\s(]+\([^)]*\)(\[*L[^;]+;|\[*[VZBSCIJFD])")


def executable_instructions(lines: list[str]):
    for line_number, raw in enumerate(lines, 1):
        text = raw.strip()
        if not text or text.startswith(("#", ".", ":")):
            continue
        yield line_number, text


def return_descriptor(instruction: str) -> str | None:
    match = METHOD_RETURN_RE.search(instruction)
    return match.group(1) if match else None


def check_file(path: Path) -> list[str]:
    errors: list[str] = []
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as exc:
        return [f"{path}: unable to read smali: {exc}"]

    owner_match = re.search(
        r"^\.class\s+.*?\s+(L[^ ]+;)\s*$", "\n".join(lines), re.M
    )
    owner = owner_match.group(1) if owner_match else path.stem

    i = 0
    while i < len(lines):
        if not lines[i].startswith(".method "):
            i += 1
            continue

        declaration = lines[i].strip()
        method = declaration.split()[-1] if declaration.split() else declaration
        end = next(
            (j for j in range(i + 1, len(lines))
             if lines[j].strip() == ".end method"),
            len(lines),
        )
        instructions = list(executable_instructions(lines[i + 1:end]))

        if owner == "Lofg;" and method == "E()V":
            overlay_calls = [
                (idx, instruction)
                for idx, (_, instruction) in enumerate(instructions)
                if "HidePlayerOverlayButtonsPatch;->hidePlayerControlButtonsBackground(Landroid/view/View;)V"
                in instruction
            ]
            if len(overlay_calls) != 1:
                errors.append(
                    f"{path}:{i + 1} {owner}->{method}: expected exactly one "
                    f"hidePlayerControlButtonsBackground hook; found {len(overlay_calls)}"
                )
            else:
                call_index, call_instruction = overlay_calls[0]
                if call_index == 0:
                    errors.append(
                        f"{path}:{i + 1} {owner}->{method}: player-background hook "
                        "has no preceding inflate result"
                    )
                else:
                    previous_instruction = instructions[call_index - 1][1]
                    result_match = re.match(
                        r"^move-result-object\s+([vp]\d+)$",
                        previous_instruction,
                    )
                    register_match = re.search(
                        r"invoke-static\s+\{\s*([vp]\d+)\s*\}",
                        call_instruction,
                    )
                    if not result_match or not register_match or result_match.group(1) != register_match.group(1):
                        errors.append(
                            f"{path}:{i + 1} {owner}->{method}: player-background "
                            f"void hook must immediately follow move-result-object "
                            f"with the same register; previous={previous_instruction}; "
                            f"call={call_instruction}"
                        )

        for index, (line_no, instruction) in enumerate(instructions):
            opcode = instruction.split(None, 1)[0]
            if opcode not in MOVE_RESULT_KIND:
                continue

            if index == 0:
                errors.append(
                    f"{path}:{i + 1 + line_no} {owner}->{method}: "
                    f"{opcode} has no preceding result producer"
                )
                continue

            prev_line, producer = instructions[index - 1]
            producer_opcode = producer.split(None, 1)[0]

            if producer_opcode.startswith(INVOKE_PREFIXES):
                result_type = return_descriptor(producer)
                if result_type is None:
                    # invoke-custom uses a call-site descriptor rather than
                    # a conventional owner->method descriptor.
                    if producer_opcode != "invoke-custom":
                        errors.append(
                            f"{path}:{i + 1 + line_no} {owner}->{method}: "
                            f"cannot resolve producer return type: {producer}"
                        )
                    continue

                if result_type == "V":
                    errors.append(
                        f"{path}:{i + 1 + line_no} {owner}->{method}: "
                        f"{opcode} follows void call at method line "
                        f"{i + 1 + prev_line}: {producer}"
                    )
                    continue

                expected = (
                    "object" if result_type.startswith(("L", "["))
                    else "wide" if result_type in ("J", "D")
                    else "primitive"
                )
                actual = MOVE_RESULT_KIND[opcode]
                if actual != expected:
                    errors.append(
                        f"{path}:{i + 1 + line_no} {owner}->{method}: "
                        f"{opcode} mismatches producer return {result_type}: "
                        f"{producer}"
                    )

            elif producer_opcode.startswith("filled-new-array"):
                if MOVE_RESULT_KIND[opcode] != "object":
                    errors.append(
                        f"{path}:{i + 1 + line_no} {owner}->{method}: "
                        f"{opcode} mismatches filled-new-array result"
                    )
            else:
                errors.append(
                    f"{path}:{i + 1 + line_no} {owner}->{method}: "
                    f"{opcode} is not immediately preceded by an "
                    f"invoke/filled-new-array instruction; previous={producer}"
                )

        i = end + 1

    return errors



def check_ofg_autoplay_free_registers(path: Path) -> list[str]:
    """Ensure autoplay Boolean results never overwrite the resource-ID register."""
    errors: list[str] = []
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as exc:
        return [f"{path}: unable to read target class: {exc}"]

    method_start = next(
        (i for i, line in enumerate(lines)
         if line.strip().startswith(".method ") and re.search(r"\bE\(\)V$", line.strip())),
        None,
    )
    if method_start is None:
        return [f"{path}: Lofg;->E()V not found for autoplay register-liveness audit"]

    method_end = next(
        (j for j in range(method_start + 1, len(lines))
         if lines[j].strip() == ".end method"),
        len(lines),
    )
    instructions = list(executable_instructions(lines[method_start + 1:method_end]))

    required = (
        ("HidePlayerOverlayButtonsPatch", "hideAutoplayButton"),
        ("HideAutoplayPreviewPatch", "hideAutoplayPreview"),
    )
    for owner, method_name in required:
        needle = f"->{method_name}()Z"
        matches = [
            (index, line_no, instruction)
            for index, (line_no, instruction) in enumerate(instructions)
            if needle in instruction and owner in instruction
        ]
        if len(matches) != 1:
            errors.append(
                f"{path}:{method_start + 1} {owner}->{method_name}: "
                f"expected exactly one call in Lofg;->E()V, found {len(matches)}"
            )
            continue

        index, line_no, call = matches[0]
        if index + 3 >= len(instructions):
            errors.append(
                f"{path}:{method_start + 1} {owner}->{method_name}: "
                "injected result/branch/resource sequence is truncated"
            )
            continue

        # executable_instructions yields (source_line_number, instruction_text).
        _, result_instruction = instructions[index + 1]
        _, branch_instruction = instructions[index + 2]
        _, resource_instruction = instructions[index + 3]

        result_match = re.match(r"^move-result\s+([vp]\d+)$", result_instruction)
        branch_match = re.match(r"^if-nez\s+([vp]\d+)\s*,", branch_instruction)
        resource_match = re.match(
            r"^const(?:/4|/16|/high16)?\s+([vp]\d+)\s*,",
            resource_instruction,
        )

        if not result_match:
            errors.append(
                f"{path}:{instructions[index + 1][0]} {owner}->{method_name}: "
                f"expected primitive move-result immediately after call; got={result_instruction}"
            )
            continue
        if not branch_match or branch_match.group(1) != result_match.group(1):
            errors.append(
                f"{path}:{instructions[index + 2][0]} {owner}->{method_name}: "
                f"if-nez must consume the Boolean result register; got={branch_instruction}"
            )
            continue
        if not resource_match:
            errors.append(
                f"{path}:{instructions[index + 3][0]} {owner}->{method_name}: "
                f"expected original resource-ID const after branch; got={resource_instruction}"
            )
            continue

        result_register = result_match.group(1)
        resource_register = resource_match.group(1)
        result_index = int(result_register[1:])
        if result_index >= 16:
            errors.append(
                f"{path}:{line_no} {owner}->{method_name}: result register "
                f"{result_register} exceeds the 4-bit if-nez operand range"
            )
            continue
        if result_register == resource_register:
            errors.append(
                f"{path}:{line_no} {owner}->{method_name}: Boolean result reuses "
                f"resource-ID register {resource_register}; unsafe at ART type merges"
            )
            continue

        print(
            f"OFG_AUTOPLAY_FREE_REGISTER=PASS owner={owner} "
            f"result={result_register} resource={resource_register} "
            f"if_nez_register_bits=4"
        )

    return errors


def main() -> int:
    valid_options = {
        "--require-player-overlay-hook",
        "--require-ofg-autoplay-free-registers",
    }
    options = sys.argv[2:]
    if len(sys.argv) < 2 or any(option not in valid_options for option in options) or len(options) != len(set(options)):
        print(
            "Usage: verify_dex_move_result_pairing.py <apktool-decoded-root> "
            "[--require-player-overlay-hook] [--require-ofg-autoplay-free-registers]",
            file=sys.stderr,
        )
        return 2

    require_player_overlay_hook = "--require-player-overlay-hook" in options
    require_ofg_autoplay_free_registers = "--require-ofg-autoplay-free-registers" in options
    root = Path(sys.argv[1])
    files = sorted(
        path for path in root.glob("smali*/**/*.smali")
        if path.is_file()
    )
    if not files:
        print(
            f"DEX_MOVE_RESULT_PAIRING=FAIL no smali files under {root}",
            file=sys.stderr,
        )
        return 2

    errors: list[str] = []
    for path in files:
        errors.extend(check_file(path))

    ofg_files = [path for path in files if path.name == "ofg.smali"]
    if require_player_overlay_hook:
        if len(ofg_files) != 1:
            errors.append(
                f"expected exactly one ofg.smali class for target hook audit; found {len(ofg_files)}"
            )
        else:
            ofg_text = ofg_files[0].read_text(encoding="utf-8", errors="replace")
            ofg_method = re.search(
                r"(?s)^\.method public final E\(\)V(.*?)^\.end method$",
                ofg_text,
                re.M,
            )
            if not ofg_method:
                errors.append("Lofg;->E()V was not found for target hook audit")
            elif "HidePlayerOverlayButtonsPatch;->hidePlayerControlButtonsBackground(Landroid/view/View;)V" not in ofg_method.group(1):
                errors.append("Lofg;->E()V is missing the player-background hook")

    if require_ofg_autoplay_free_registers:
        if len(ofg_files) != 1:
            errors.append(
                f"expected exactly one ofg.smali class for autoplay register audit; found {len(ofg_files)}"
            )
        else:
            errors.extend(check_ofg_autoplay_free_registers(ofg_files[0]))

    print(f"DEX_MOVE_RESULT_PAIRING_SMALI_FILES={len(files)}")
    if errors:
        print(f"DEX_MOVE_RESULT_PAIRING_ERROR_COUNT={len(errors)}")
        for error in errors[:250]:
            print(f"DEX_MOVE_RESULT_PAIRING_ERROR={error}")
        if len(errors) > 250:
            print(f"DEX_MOVE_RESULT_PAIRING_TRUNCATED={len(errors) - 250}")
        print("DEX_MOVE_RESULT_PAIRING=FAIL")
        return 1

    print("DEX_MOVE_RESULT_PAIRING_ERROR_COUNT=0")
    print("DEX_MOVE_RESULT_PAIRING=PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
