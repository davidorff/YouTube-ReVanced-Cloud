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
 * Both Cronet Builder APIs are verified in the pinned stock 21.39.525 DEX.
 * The Experimental builder's concrete covariant override calls super.enableQuic,
 * while its compiler bridge delegates to that concrete override.
 */
internal val BytecodePatchContext.cronetBuilderEnableQuicMethod by gettingFirstMethodDeclaratively {
    definingClass("Lorg/chromium/net/CronetEngine\$Builder;")
    name("enableQuic")
    accessFlags(AccessFlags.PUBLIC)
    returnType("Lorg/chromium/net/CronetEngine\$Builder;")
    parameterTypes("Z")
}

internal val BytecodePatchContext.experimentalCronetBuilderEnableQuicMethod by gettingFirstMethodDeclaratively {
    definingClass("Lorg/chromium/net/ExperimentalCronetEngine\$Builder;")
    name("enableQuic")
    accessFlags(AccessFlags.PUBLIC)
    returnType("Lorg/chromium/net/ExperimentalCronetEngine\$Builder;")
    parameterTypes("Z")
}
