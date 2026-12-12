package app.revanced.patches.youtube.misc.gms

import app.revanced.patcher.extensions.addInstructions
import app.revanced.patcher.extensions.instructions
import app.revanced.patcher.extensions.methodReference
import app.revanced.patcher.patch.bytecodePatch

/**
 * Use the same disabled-check result already present in YouTube's own failsafe-off
 * branch. This prevents the separate UncertifiedDeviceActivity from being opened;
 * it does not claim that the device passed Play Protect or Play Integrity.
 */
@Suppress("unused")
val gmsDeviceComplianceCheckPatch = bytecodePatch(
    name = "Suppress GmsCore uncertified-device screen",
    description = "Keeps YouTube from opening its uncertified-device warning when the GmsCore compliance check is disabled.",
) {
    apply {
        gmsDeviceComplianceCheckMethodMatch.let { match ->
            val emitterReferences = match.method.instructions.asSequence()
                .mapNotNull { it.methodReference }
                .filter {
                    it.returnType == "V" &&
                        it.parameterTypes == listOf("Ljava/lang/Object;")
                }
                .distinctBy { it.toString() }
                .toList()

            if (emitterReferences.size != 1) {
                throw IllegalStateException(
                    "Expected one distinct Boolean-result emitter in the GmsCore device-compliance method; " +
                        "found ${emitterReferences.size}. Refusing an ambiguous patch."
                )
            }

            match.method.addInstructions(
                0,
                """
                    sget-object v0, Ljava/lang/Boolean;->FALSE:Ljava/lang/Boolean;
                    invoke-virtual { p1, v0 }, ${emitterReferences.single()}
                    return-void
                """,
            )
        }
    }
}
