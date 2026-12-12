package app.revanced.patches.youtube.misc.gms

import app.revanced.patcher.*
import app.revanced.patcher.patch.BytecodePatchContext
import com.android.tools.smali.dexlib2.AccessFlags

/**
 * The method that controls whether YouTube invokes the GmsCore device-compliance
 * flow. This exact marker is present once in the pinned YouTube 21.39.525 DEX.
 */
internal val BytecodePatchContext.gmsDeviceComplianceCheckMethodMatch by composingFirstMethod(
    "failsafe_enable_gms_device_compliance_check",
) {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("L")
}
