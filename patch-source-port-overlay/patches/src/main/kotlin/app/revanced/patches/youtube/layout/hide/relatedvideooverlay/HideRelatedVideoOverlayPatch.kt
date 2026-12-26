package app.revanced.patches.youtube.layout.hide.relatedvideooverlay

import app.revanced.patcher.extensions.ExternalLabel
import app.revanced.patcher.extensions.addInstructions
import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.immutableClassDef
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.mapping.resourceMappingPatch
import app.revanced.util.findInstructionIndicesReversedOrThrow
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.builder.BuilderOffsetInstruction
import com.android.tools.smali.dexlib2.iface.debug.EndLocal
import com.android.tools.smali.dexlib2.iface.debug.RestartLocal
import com.android.tools.smali.dexlib2.iface.debug.StartLocal
import com.android.tools.smali.dexlib2.iface.instruction.FiveRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.RegisterRangeInstruction
import com.android.tools.smali.dexlib2.iface.instruction.ThreeRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.TwoRegisterInstruction

@Suppress("unused")
val hideRelatedVideoOverlayPatch = bytecodePatch(
    name = "Hide related video overlay",
    description = "Keeps the fullscreen related-video overlay hidden after YouTube updates its layout state.",
) {
    dependsOn(
        addResourcesPatch,
        resourceMappingPatch,
    )

    compatibleWith(
        "com.google.android.youtube"(
            "20.14.43",
            "20.21.37",
            "20.26.46",
            "20.31.42",
            "20.37.48",
            "20.40.45",
            "21.39.525",
        ),
    )

    apply {
        addResources("youtube", "layout.hide.relatedvideooverlay.hideRelatedVideoOverlayPatch")

        val relatedEndResultsMethod =
            relatedEndScreenResultsParentMethod.immutableClassDef.getRelatedEndScreenResultsMethod()
        val implementation = relatedEndResultsMethod.implementation
            ?: throw IllegalStateException("Largw.p(IZI)V has no mutable DEX implementation.")

        // p0 is the controller instance at method entry, but YouTube reuses that physical
        // register for an ObjectAnimator later in p(IZI)V. Preserve the receiver in a local
        // register that the original method never touches before inserting any return hooks.
        // MutableMethodImplementation keeps registerCount immutable, so do not try to grow it.
        val parameterRegisterCount = relatedEndResultsMethod.parameterTypes.sumOf { type ->
            if (type == "J" || type == "D") 2 else 1
        } + 1 // Non-static receiver p0.
        val localRegisterCount = implementation.registerCount - parameterRegisterCount
        if (relatedEndResultsMethod.accessFlags and 0x8 != 0 || localRegisterCount <= 2) {
            throw IllegalStateException(
                "Largw.p(IZI)V cannot safely preserve p0: registerCount=${implementation.registerCount}, " +
                    "parameterRegisters=$parameterRegisterCount, locals=$localRegisterCount."
            )
        }

        // Inserting before the original first instruction is safe only when no existing
        // branch or exception handler enters that old instruction directly.
        val branchToOriginalEntry = implementation.instructions.any { instruction ->
            val branch = instruction as? BuilderOffsetInstruction
            branch?.target?.location?.index == 0
        }
        val handlerAtOriginalEntry = implementation.tryBlocks.any { block ->
            block.exceptionHandlers.any { handler -> handler.handlerCodeAddress == 0 }
        }
        if (branchToOriginalEntry || handlerAtOriginalEntry) {
            throw IllegalStateException(
                "Largw.p(IZI)V has a control-flow entry at its first instruction; receiver capture cannot be safely prepended."
            )
        }

        val usedRegisters = BooleanArray(implementation.registerCount)
        fun markRegister(register: Int) {
            if (register !in usedRegisters.indices) {
                throw IllegalStateException("Largw.p(IZI)V references out-of-range register v$register.")
            }
            // Reserve the following word as well. This is conservative for ordinary operands
            // and prevents selecting the high half of any wide value as the saved receiver.
            usedRegisters[register] = true
            if (register + 1 in usedRegisters.indices) usedRegisters[register + 1] = true
        }

        for (instruction in implementation.instructions) {
            when (instruction) {
                is RegisterRangeInstruction -> {
                    repeat(instruction.registerCount) { offset ->
                        markRegister(instruction.startRegister + offset)
                    }
                }
                is FiveRegisterInstruction -> {
                    val registers = intArrayOf(
                        instruction.registerC,
                        instruction.registerD,
                        instruction.registerE,
                        instruction.registerF,
                        instruction.registerG,
                    )
                    repeat(instruction.registerCount) { offset -> markRegister(registers[offset]) }
                }
                is ThreeRegisterInstruction -> {
                    markRegister(instruction.registerA)
                    markRegister(instruction.registerB)
                    markRegister(instruction.registerC)
                }
                is TwoRegisterInstruction -> {
                    markRegister(instruction.registerA)
                    markRegister(instruction.registerB)
                }
                is OneRegisterInstruction -> markRegister(instruction.registerA)
            }
        }

        // Preserve debug-local register assignments too; the chosen register must be wholly
        // unused by the original method, not merely absent from its executable instructions.
        for (debugItem in implementation.debugItems) {
            when (debugItem) {
                is StartLocal -> markRegister(debugItem.register)
                is EndLocal -> markRegister(debugItem.register)
                is RestartLocal -> markRegister(debugItem.register)
            }
        }

        // v0/v1 remain the short-lived RecyclerView/visibility temporaries at each return.
        usedRegisters[0] = true
        usedRegisters[1] = true
        // iget-object is format 22c and both register operands are four bits.
        // The controller receiver must therefore be kept in an unused v2..v15.
        val savedReceiverRegister = (minOf(localRegisterCount - 1, 15) downTo 2)
            .firstOrNull { register -> !usedRegisters[register] }
            ?: throw IllegalStateException(
                "Largw.p(IZI)V has no wholly unused v2..v15 register for preserving the controller receiver."
            )

        val receiverMoveOpcode = if (savedReceiverRegister <= 0xff) "move-object/from16" else "move-object/16"
        relatedEndResultsMethod.addInstructions(
            0,
            "$receiverMoveOpcode v$savedReceiverRegister, p0"
        )

        // Do not return from Largw.p(IZI)V early. Let YouTube finish its related-panel state
        // changes and animation callbacks, then hide the existing RecyclerView immediately
        // before each normal return. Use only the saved, verifier-stable controller register.
        relatedEndResultsMethod.findInstructionIndicesReversedOrThrow(Opcode.RETURN_VOID)
            .forEach { index ->
                val returnInstruction = relatedEndResultsMethod.getInstruction(index)
                val skipLabel = "related_overlay_already_hidden_$index"
                relatedEndResultsMethod.addInstructionsWithLabels(
                    index,
                    """
                        iget-object v0, v$savedReceiverRegister, Largw;->j:Landroid/support/v7/widget/RecyclerView;
                        if-eqz v0, :$skipLabel
                        const/16 v1, 0x8
                        invoke-virtual {v0, v1}, Landroid/view/View;->setVisibility(I)V
                    """,
                    ExternalLabel(skipLabel, returnInstruction),
                )
            }
    }
}
