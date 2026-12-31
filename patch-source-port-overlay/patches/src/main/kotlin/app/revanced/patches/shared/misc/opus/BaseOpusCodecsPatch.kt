package app.revanced.patches.shared.misc.opus

import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.patch.PatchException
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patcher.util.smali.ExternalLabel
import app.revanced.util.indexOfFirstInstructionOrThrow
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
        val opusCodecReference = with(codecReferenceMethod) {
            val candidates = implementation?.instructions?.mapIndexedNotNull { index, instruction ->
                val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                if (
                    instruction.opcode == Opcode.INVOKE_STATIC &&
                    reference?.returnType == "Ljava/util/Set;"
                ) {
                    index
                } else {
                    null
                }
            } ?: emptyList()

            if (candidates.size != 1) {
                throw PatchException(
                    "Expected exactly one static Set-returning codec reference in the itag method; found ${candidates.size}.",
                )
            }

            getInstruction<ReferenceInstruction>(candidates.single()).reference
        }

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
