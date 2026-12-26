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
    """Verify the overlay guard and the preview guard's post-initialization branch."""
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
        return [f"{path}: Lofg;->E()V not found for autoplay branch audit"]

    method_end = next(
        (j for j in range(method_start + 1, len(lines))
         if lines[j].strip() == ".end method"),
        len(lines),
    )
    method_lines = lines[method_start + 1:method_end]
    instructions = list(executable_instructions(method_lines))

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
        if index < 1 or index + 3 >= len(instructions):
            errors.append(
                f"{path}:{method_start + 1} {owner}->{method_name}: "
                "injected guard sequence is truncated"
            )
            continue

        _, result_instruction = instructions[index + 1]
        _, branch_instruction = instructions[index + 2]
        result_match = re.match(r"^move-result\s+([vp]\d+)$", result_instruction)
        branch_match = re.match(
            r"^if-nez\s+([vp]\d+)\s*,\s*(:[A-Za-z0-9_]+)$",
            branch_instruction,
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

        result_register = result_match.group(1)
        result_index = int(result_register[1:])
        if result_index >= 16:
            errors.append(
                f"{path}:{line_no} {owner}->{method_name}: result register "
                f"{result_register} exceeds the 4-bit if-nez operand range"
            )
            continue

        if method_name == "hideAutoplayButton":
            resource_instruction = instructions[index + 3][1]
            resource_match = re.match(
                r"^const(?:/4|/16|/high16)?\s+([vp]\d+)\s*,",
                resource_instruction,
            )
            if not resource_match:
                errors.append(
                    f"{path}:{instructions[index + 3][0]} {owner}->{method_name}: "
                    f"expected resource-ID const after branch; got={resource_instruction}"
                )
                continue

            resource_register = resource_match.group(1)
            if result_register == resource_register:
                errors.append(
                    f"{path}:{line_no} {owner}->{method_name}: Boolean result reuses "
                    f"resource-ID register {resource_register}"
                )
                continue

            print(
                f"OFG_AUTOPLAY_FREE_REGISTER=PASS owner={owner} "
                f"result={result_register} resource={resource_register} "
                "if_nez_register_bits=4"
            )
            continue

        # The preview guard must be immediately before the existing void
        # Ljzj.g(ViewStub, int) helper, not before the resource const. This keeps
        # the original move/from16 assignment of the helper's integer argument
        # on both sides of the conditional branch.
        helper_instruction = instructions[index + 3][1]
        helper_match = re.match(
            r"^invoke-virtual\s+\{\s*([^}]+)\s*\},\s*"
            r"Ljzj;->g\(Landroid/view/ViewStub;I\)V$",
            helper_instruction,
        )
        if not helper_match:
            errors.append(
                f"{path}:{instructions[index + 3][0]} {owner}->{method_name}: "
                "preview guard must branch only around the void ViewStub helper; "
                f"got={helper_instruction}"
            )
            continue

        helper_registers = [item.strip() for item in helper_match.group(1).split(",")]
        if len(helper_registers) != 3:
            errors.append(
                f"{path}:{instructions[index + 3][0]} {owner}->{method_name}: "
                f"expected receiver, ViewStub and int registers; got={helper_registers}"
            )
            continue

        integer_argument_register = helper_registers[2]
        previous_instruction = instructions[index - 1][1]
        move_match = re.match(
            r"^move(?:/from16|/16)?\s+([vp]\d+)\s*,\s*([vp]\d+)$",
            previous_instruction,
        )
        if not move_match or move_match.group(1) != integer_argument_register:
            errors.append(
                f"{path}:{instructions[index - 1][0]} {owner}->{method_name}: "
                "the helper's integer argument must be initialized immediately "
                "before the preview guard; "
                f"argument={integer_argument_register}; previous={previous_instruction}"
            )
            continue

        if result_register in helper_registers:
            errors.append(
                f"{path}:{line_no} {owner}->{method_name}: scratch result register "
                f"{result_register} aliases a live ViewStub helper argument"
            )
            continue

        # The branch label must resolve to the instruction immediately following
        # the skipped void helper call. It must not jump over the integer move.
        target_label = branch_match.group(2)
        helper_source_line = instructions[index + 3][0] - 1
        next_source_line = (
            instructions[index + 4][0] - 1
            if index + 4 < len(instructions)
            else len(method_lines)
        )
        lines_after_helper = method_lines[helper_source_line + 1:next_source_line + 1]
        labels_after_helper = {raw.strip() for raw in lines_after_helper if raw.strip().startswith(":")}
        if target_label not in labels_after_helper:
            errors.append(
                f"{path}:{instructions[index + 2][0]} {owner}->{method_name}: "
                f"branch target {target_label} is not immediately after helper call; "
                f"labels_after_helper={sorted(labels_after_helper)}"
            )
            continue

        print(
            f"OFG_AUTOPLAY_PREVIEW_HELPER_GUARD=PASS result={result_register} "
            f"integer_argument={integer_argument_register} "
            f"branch_target={target_label} scope=void_helper_only"
        )

    return errors


def check_related_overlay_safe_receiver(path: Path) -> list[str]:
    """Verify Largw.p(IZI)V preserves its receiver outside the clobbered p0 register."""
    errors: list[str] = []
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as exc:
        return [f"{path}: unable to read related-overlay controller: {exc}"]

    method_starts = [
        i for i, line in enumerate(lines)
        if line.strip().startswith(".method ")
        and line.strip().endswith("p(IZI)V")
    ]
    if len(method_starts) != 1:
        return [
            f"{path}: expected exactly one Largw;->p(IZI)V method; "
            f"found {len(method_starts)}"
        ]

    start = method_starts[0]
    end = next(
        (j for j in range(start + 1, len(lines))
         if lines[j].strip() == ".end method"),
        len(lines),
    )
    body = lines[start + 1:end]

    register_directive = next(
        (line.strip() for line in body
         if re.match(r"^\.(?:registers|locals)\s+\d+\s*$", line.strip())),
        None,
    )
    if register_directive is None:
        return [f"{path}:{start + 1}: p(IZI)V has no .registers or .locals directive"]

    register_match = re.match(r"^\.(registers|locals)\s+(\d+)$", register_directive)
    assert register_match is not None
    register_kind, register_value = register_match.group(1), int(register_match.group(2))
    parameter_register_count = 4  # this + int + boolean + int
    local_count = (
        register_value - parameter_register_count
        if register_kind == "registers"
        else register_value
    )
    if local_count <= 2:
        errors.append(
            f"{path}:{start + 1}: expected spare local registers beyond v0/v1; "
            f"kind={register_kind} value={register_value} locals={local_count}"
        )

    instructions = list(executable_instructions(body))
    if not instructions:
        return errors + [f"{path}:{start + 1}: p(IZI)V has no executable instructions"]

    first_instruction = instructions[0][1]
    move_match = re.match(
        r"^move-object/(?:from16|16)\s+v(\d+)\s*,\s*p0$",
        first_instruction,
    )
    if not move_match:
        errors.append(
            f"{path}:{instructions[0][0]}: expected receiver preservation as first instruction; "
            f"got={first_instruction}"
        )
        return errors

    saved_register = f"v{move_match.group(1)}"
    saved_index = int(move_match.group(1))
    if saved_index >= local_count:
        errors.append(
            f"{path}:{instructions[0][0]}: saved receiver {saved_register} is not a local register "
            f"(locals={local_count})"
        )
    if saved_index >= 16:
        errors.append(
            f"{path}:{instructions[0][0]}: saved receiver {saved_register} exceeds "
            "the four-bit iget-object receiver operand range"
        )
    if first_instruction.count(saved_register) != 1:
        errors.append(
            f"{path}:{instructions[0][0]}: receiver copy must write {saved_register} exactly once"
        )

    return_indices = [
        index for index, (_, instruction) in enumerate(instructions)
        if instruction == "return-void"
    ]
    if not return_indices:
        errors.append(f"{path}:{start + 1}: p(IZI)V has no return-void instruction")

    # Map labels to the next executable instruction, ignoring debug directives.
    instruction_index_by_line = {
        line_number: index for index, (line_number, _) in enumerate(instructions)
    }
    labels: dict[str, int] = {}
    pending_labels: list[str] = []
    for line_number, raw in enumerate(body, 1):
        stripped = raw.strip()
        if stripped.startswith(":"):
            pending_labels.append(stripped.split()[0])
        elif line_number in instruction_index_by_line:
            target_index = instruction_index_by_line[line_number]
            for label in pending_labels:
                labels[label] = target_index
            pending_labels.clear()

    for return_index in return_indices:
        line_number = instructions[return_index][0]
        if return_index < 4:
            errors.append(
                f"{path}:{line_number}: return-void has no complete post-state overlay-hide sequence"
            )
            continue

        get_view = instructions[return_index - 4][1]
        branch = instructions[return_index - 3][1]
        set_gone = instructions[return_index - 2][1]
        invoke_hide = instructions[return_index - 1][1]

        expected_get = re.fullmatch(
            rf"iget-object\s+v0\s*,\s*{re.escape(saved_register)}\s*,\s*"
            r"Largw;->j:Landroid/support/v7/widget/RecyclerView;",
            get_view,
        )
        branch_match = re.fullmatch(r"if-eqz\s+v0\s*,\s*(:[A-Za-z0-9_]+)", branch)
        expected_const = re.fullmatch(r"const/16\s+v1\s*,\s*0x8", set_gone)
        expected_invoke = re.fullmatch(
            r"invoke-virtual\s+\{\s*v0\s*,\s*v1\s*\}\s*,\s*"
            r"Landroid/view/View;->setVisibility\(I\)V",
            invoke_hide,
        )
        if not (expected_get and branch_match and expected_const and expected_invoke):
            errors.append(
                f"{path}:{line_number}: return-void does not have the expected safe receiver "
                f"hide sequence; got={[get_view, branch, set_gone, invoke_hide]}"
            )
            continue

        branch_target = branch_match.group(1)
        if labels.get(branch_target) != return_index:
            errors.append(
                f"{path}:{instructions[return_index - 3][0]}: null-view branch target "
                f"{branch_target} does not resolve to its matching return-void"
            )

    # The saved register must have exactly one method-entry definition and one read per return.
    saved_register_uses = []
    for index, (line_number, instruction) in enumerate(instructions):
        if re.search(rf"\b{re.escape(saved_register)}\b", instruction):
            saved_register_uses.append((index, line_number, instruction))

    expected_uses = 1 + len(return_indices)
    if len(saved_register_uses) != expected_uses:
        errors.append(
            f"{path}:{start + 1}: saved receiver {saved_register} has "
            f"{len(saved_register_uses)} references; expected {expected_uses}"
        )

    for index, line_number, instruction in saved_register_uses:
        allowed_entry = (
            index == 0
            and re.fullmatch(
                rf"move-object/(?:from16|16)\s+{re.escape(saved_register)}\s*,\s*p0",
                instruction,
            )
        )
        allowed_read = (
            instruction.startswith("iget-object ")
            and re.fullmatch(
                rf"iget-object\s+v0\s*,\s*{re.escape(saved_register)}\s*,\s*"
                r"Largw;->j:Landroid/support/v7/widget/RecyclerView;",
                instruction,
            )
        )
        if not (allowed_entry or allowed_read):
            errors.append(
                f"{path}:{line_number}: original code unexpectedly touches saved receiver "
                f"{saved_register}: {instruction}"
            )

    if not errors:
        print(
            f"RELATED_OVERLAY_SAFE_RECEIVER=PASS register={saved_register} "
            f"locals={local_count} return_sites={len(return_indices)}"
        )
    return errors

def main() -> int:
    valid_options = {
        "--require-player-overlay-hook",
        "--require-ofg-autoplay-free-registers",
        "--require-related-overlay-safe-receiver",
    }
    options = sys.argv[2:]
    if len(sys.argv) < 2 or any(option not in valid_options for option in options) or len(options) != len(set(options)):
        print(
            "Usage: verify_dex_move_result_pairing.py <apktool-decoded-root> "
            "[--require-player-overlay-hook] [--require-ofg-autoplay-free-registers] "
            "[--require-related-overlay-safe-receiver]",
            file=sys.stderr,
        )
        return 2

    require_player_overlay_hook = "--require-player-overlay-hook" in options
    require_ofg_autoplay_free_registers = "--require-ofg-autoplay-free-registers" in options
    require_related_overlay_safe_receiver = "--require-related-overlay-safe-receiver" in options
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

    if require_related_overlay_safe_receiver:
        related_files = [path for path in files if path.name == "argw.smali"]
        if len(related_files) != 1:
            errors.append(
                f"expected exactly one argw.smali class for related-overlay receiver audit; found {len(related_files)}"
            )
        else:
            errors.extend(check_related_overlay_safe_receiver(related_files[0]))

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
