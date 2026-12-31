package app.revanced.patches.shared.misc.opus

import app.revanced.patcher.accessFlags
import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.gettingFirstMethodDeclaratively
import app.revanced.patcher.opcodes
import app.revanced.patcher.parameterTypes
import app.revanced.patcher.patch.BytecodePatchContext
import app.revanced.patcher.patch.PatchException
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patcher.returnType
import app.revanced.patcher.util.smali.ExternalLabel
import com.android.tools.smali.dexlib2.AccessFlags
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction
import com.android.tools.smali.dexlib2.iface.reference.MethodReference

/**
 * Resolve the method that returns the OPUS codec Set reference.
 * This uses the current declarative matcher API in the pinned 5590017 source.
 */
internal val BytecodePatchContext.codecReferenceMethod by gettingFirstMethodDeclaratively(
    "itag",
) {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("J")
    parameterTypes("L")
    opcodes(Opcode.INVOKE_SUPER)
}

/**
 * Resolve the target audio codec selector using the original OPUS patch's
 * exact string and opcode sequence.
 */
internal val BytecodePatchContext.codecSelectorMethod by gettingFirstMethodDeclaratively(
    "Audio track id %s not in audio streams",
) {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.STATIC)
    returnType("L")
    opcodes(
        Opcode.NEW_INSTANCE,
        Opcode.NEW_INSTANCE,
        Opcode.INVOKE_STATIC,
        Opcode.MOVE_RESULT_OBJECT,
    )
}
