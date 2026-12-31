package app.revanced.patches.shared.misc.opus

import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.patch.PatchException
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patcher.util.smali.ExternalLabel
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction
import com.android.tools.smali.dexlib2.iface.reference.MethodReference

fun baseOpusCodecsPatch(
    descriptor: String,
) = bytecodePatch(
    description = "baseOpusCodecsPatch",
) {
    execute {
        // Match Extended 540's 21.39.525-compatible behavior: choose the first
        // static Set-returning codec factory inside the uniquely matched itag method.
        // YouTube 21.39.525 contains three such calls; requiring exactly one rejects
        // this known target even though the reference ordering is the upstream contract.
        val codecReferenceInstructions = codecReferenceMethod.implementation?.instructions
            ?: throw PatchException("OPUS codec reference method has no implementation.")
        val opusCodecReference = codecReferenceInstructions.firstOrNull { instruction ->
            instruction.opcode == Opcode.INVOKE_STATIC &&
                instruction is ReferenceInstruction &&
                (instruction.reference as? MethodReference)?.returnType == "Ljava/util/Set;"
        }?.let { (it as ReferenceInstruction).reference as MethodReference }
            ?: throw PatchException("No static Set-returning codec reference found in the itag method.")

        codecSelectorMethod.apply {
            val instructions = implementation?.instructions?.toList()
                ?: throw PatchException("OPUS codec selector method has no implementation.")

            val targetIndices = instructions.indices.filter { index ->
                index >= 3 &&
                    instructions[index].opcode == Opcode.MOVE_RESULT_OBJECT &&
                    instructions[index - 1].opcode == Opcode.INVOKE_STATIC &&
                    instructions[index - 2].opcode == Opcode.NEW_INSTANCE &&
                    instructions[index - 3].opcode == Opcode.NEW_INSTANCE
            }

            if (targetIndices.size != 1) {
                throw PatchException(
                    "Expected exactly one OPUS codec selector instruction sequence; found ${targetIndices.size}.",
                )
            }

            val targetIndex = targetIndices.single()
            if (targetIndex + 1 >= instructions.size) {
                throw PatchException("OPUS codec selector insertion point is at the end of the method.")
            }

            val freeRegister = implementation!!.registerCount - parameters.size - 2
            val targetRegister = getInstruction<OneRegisterInstruction>(targetIndex).registerA

            addInstructionsWithLabels(
                targetIndex + 1,
                """
                    invoke-static {}, $descriptor
                    move-result v$freeRegister
                    if-eqz v$freeRegister, :mp4a
                    invoke-static {}, $opusCodecReference
                    move-result-object v$targetRegister
                """,
                ExternalLabel("mp4a", getInstruction(targetIndex + 1)),
            )
        }
    }
}
