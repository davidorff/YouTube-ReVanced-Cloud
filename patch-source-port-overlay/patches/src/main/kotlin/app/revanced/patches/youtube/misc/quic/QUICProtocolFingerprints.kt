package app.revanced.patches.youtube.misc.quic

import app.revanced.patcher.definingClass
import app.revanced.patcher.gettingFirstMethodDeclaratively
import app.revanced.patcher.name
import app.revanced.patcher.parameterTypes
import app.revanced.patcher.returnType
import app.revanced.patcher.accessFlags
import app.revanced.patcher.patch.BytecodePatchContext
import com.android.tools.smali.dexlib2.AccessFlags

/**
 * Both public Cronet builder APIs share this base method. The 21.39.525
 * ExperimentalCronetEngine.Builder concrete override calls this method via
 * invoke-super, and its synthetic bridge delegates to that override.
 * Hooking the base method once covers both APIs and avoids ambiguous bridge matching.
 */
internal val BytecodePatchContext.cronetBuilderEnableQuicMethod by gettingFirstMethodDeclaratively {
    definingClass("Lorg/chromium/net/CronetEngine\$Builder;")
    name("enableQuic")
    accessFlags(AccessFlags.PUBLIC)
    returnType("Lorg/chromium/net/CronetEngine\$Builder;")
    parameterTypes("Z")
}
