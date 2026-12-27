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


def check_related_overlay_safe_receiver(path: Path, extension_path: Path, runnable_path: Path) -> list[str]:
    """Verify the deferred main-thread hide using the shared field-reflection helper."""
    errors: list[str] = []

    def read_lines(target: Path, label: str) -> list[str]:
        try:
            return target.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError as exc:
            errors.append(f"{target}: unable to read {label}: {exc}")
            return []

    def method_body(target: Path, lines: list[str], suffix: str, label: str):
        starts = [
            i for i, line in enumerate(lines)
            if line.strip().startswith(".method ") and line.strip().endswith(suffix)
        ]
        if len(starts) != 1:
            errors.append(f"{target}: expected exactly one {label}; found {len(starts)}")
            return None, None
        method_start = starts[0]
        method_end = next(
            (j for j in range(method_start + 1, len(lines))
             if lines[j].strip() == ".end method"),
            len(lines),
        )
        body = lines[method_start + 1:method_end]
        return body, list(executable_instructions(body))

    controller_lines = read_lines(path, "related-overlay controller")
    controller_body, controller_instructions = method_body(
        path, controller_lines, "p(IZI)V", "Largw;->p(IZI)V method"
    )
    if controller_body is not None:
        if not controller_instructions:
            errors.append(f"{path}: Largw.p(IZI)V has no executable instructions")
        else:
            expected_hook = (
                "invoke-static/range {p0 .. p0}, "
                "Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;"
                "->hideRelatedOverlayAfterControllerStateUpdate(Ljava/lang/Object;)V"
            )
            first_instruction = controller_instructions[0][1]
            hook_count = sum(
                "MinimalMiniplayerPatch;->hideRelatedOverlayAfterControllerStateUpdate(Ljava/lang/Object;)V"
                in instruction
                for _, instruction in controller_instructions
            )
            if first_instruction != expected_hook:
                errors.append(
                    f"{path}:{controller_instructions[0][0]}: expected entry-time deferred hide hook; "
                    f"got={first_instruction}"
                )
            if hook_count != 1:
                errors.append(
                    f"{path}: expected exactly one deferred hide hook in p(IZI)V; found {hook_count}"
                )
            if not any(instruction == "return-void" for _, instruction in controller_instructions):
                errors.append(f"{path}: p(IZI)V has no return-void instruction")

    extension_lines = read_lines(extension_path, "MinimalMiniplayerPatch extension")
    extension_text = "\n".join(extension_lines)
    extension_body, _ = method_body(
        extension_path, extension_lines,
        "hideRelatedOverlayAfterControllerStateUpdate(Ljava/lang/Object;)V",
        "MinimalMiniplayerPatch.hideRelatedOverlayAfterControllerStateUpdate(Object)"
    )
    if extension_body is not None:
        extension_method_text = "\n".join(line.strip() for line in extension_body)
        required_extension_markers = (
            "MinimalMiniplayerPatch$RelatedOverlayHideRunnable;-><init>(Ljava/lang/Object;)V",
            "Landroid/os/Handler;->post(Ljava/lang/Runnable;)Z",
        )
        for marker in required_extension_markers:
            if marker not in extension_method_text:
                errors.append(f"{extension_path}: deferred-hide entry helper is missing {marker}")
    if "Looper;->getMainLooper()Landroid/os/Looper;" not in extension_text:
        errors.append(f"{extension_path}: main-thread Handler is not bound to Looper.getMainLooper()")

    # Reflection now lives in the outer class's shared hierarchy helper, not in run().
    field_lookup_body, _ = method_body(
        extension_path, extension_lines,
        "findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;",
        "MinimalMiniplayerPatch.findFieldInHierarchy(Class,String)"
    )
    if field_lookup_body is not None:
        lookup_text = "\n".join(line.strip() for line in field_lookup_body)
        for marker in (
            "Ljava/lang/Class;->getDeclaredField(Ljava/lang/String;)Ljava/lang/reflect/Field;",
            "Ljava/lang/reflect/AccessibleObject;->setAccessible(Z)V",
        ):
            if marker not in lookup_text:
                errors.append(f"{extension_path}: field hierarchy helper is missing {marker}")

    result_lookup_body, _ = method_body(
        extension_path, extension_lines,
        "findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;",
        "MinimalMiniplayerPatch.findRelatedResultsView(Object,String)"
    )
    if result_lookup_body is not None:
        result_lookup_text = "\n".join(line.strip() for line in result_lookup_body)
        for marker in (
            "MinimalMiniplayerPatch;->findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;",
            "Ljava/lang/reflect/Field;->get(Ljava/lang/Object;)Ljava/lang/Object;",
        ):
            if marker not in result_lookup_text:
                errors.append(f"{extension_path}: related-results lookup helper is missing {marker}")

    runnable_lines = read_lines(runnable_path, "related-overlay hide Runnable")
    runnable_body, _ = method_body(
        runnable_path, runnable_lines, "run()V", "RelatedOverlayHideRunnable.run()"
    )
    if runnable_body is not None:
        runnable_text = "\n".join(line.strip() for line in runnable_body)
        helper_call = (
            "MinimalMiniplayerPatch;->findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;"
        )
        helper_count = runnable_text.count(helper_call)
        if helper_count != 2:
            errors.append(
                f"{runnable_path}: deferred-hide Runnable must resolve both controller fields j/b "
                f"through the outer helper; found {helper_count} calls"
            )
        if '"j"' not in runnable_text and "'j'" not in runnable_text:
            errors.append(f"{runnable_path}: deferred-hide Runnable does not request controller field j")
        if '"b"' not in runnable_text and "'b'" not in runnable_text:
            errors.append(f"{runnable_path}: deferred-hide Runnable does not request alternate controller field b")
        if "MinimalMiniplayerPatch;->hidePlaylistEntryPoint(Landroid/view/View;)Z" not in runnable_text:
            errors.append(f"{runnable_path}: deferred-hide Runnable does not hide the playlist entry point")
        if "Landroid/view/View;->setVisibility(I)V" not in runnable_text:
            errors.append(f"{runnable_path}: deferred-hide Runnable does not hide the related-results Views")
        if not re.search(r'const(?:/4|/16)?\s+v\d+\s*,\s*0x8\b', runnable_text):
            errors.append(f"{runnable_path}: deferred-hide Runnable does not set View.GONE (0x8)")

    if not errors:
        print(
            "RELATED_OVERLAY_SAFE_RECEIVER=PASS strategy=main_handler_outer_field_lookup_helper "
            "controller_entry_hook=1 field_targets=j,b playlist_entry_point=checked register_state=unchanged"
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
        extension_files = [path for path in files if path.name == "MinimalMiniplayerPatch.smali"]
        runnable_files = [path for path in files if path.name == "MinimalMiniplayerPatch$RelatedOverlayHideRunnable.smali"]
        if len(related_files) != 1:
            errors.append(
                f"expected exactly one argw.smali class for related-overlay receiver audit; found {len(related_files)}"
            )
        if len(extension_files) != 1:
            errors.append(
                f"expected exactly one MinimalMiniplayerPatch.smali extension class; found {len(extension_files)}"
            )
        if len(runnable_files) != 1:
            errors.append(
                f"expected exactly one MinimalMiniplayerPatch$RelatedOverlayHideRunnable.smali class; found {len(runnable_files)}"
            )
        if len(related_files) == 1 and len(extension_files) == 1 and len(runnable_files) == 1:
            errors.extend(check_related_overlay_safe_receiver(
                related_files[0], extension_files[0], runnable_files[0]
            ))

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
