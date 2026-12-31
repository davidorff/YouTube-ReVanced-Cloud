package app.revanced.patches.youtube.misc.quic

import app.revanced.patcher.extensions.addInstructions
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/shared/patches/QUICProtocolPatch;"

/**
 * Adds a QUIC disable switch and gates both Cronet Builder entry points.
 * Default OFF preserves QUIC and every original enableQuic(boolean) argument.
 */
internal val quicProtocolPatch = bytecodePatch(
    name = "Disable QUIC protocol",
    description = "Adds a setting to disable QUIC protocol negotiation.",
) {
    dependsOn(
        sharedExtensionPatch,
        settingsPatch,
        addResourcesPatch,
    )

    apply {
        addResources("youtube", "misc.quic.quicProtocolPatch")

        PreferenceScreen.MISC.addPreferences(
            SwitchPreference("revanced_disable_quic_protocol"),
        )

        // ExperimentalCronetEngine.Builder's concrete override invokes-super
        // CronetEngine.Builder.enableQuic with the original boolean. Its synthetic
        // bridge delegates to that override. Hooking this single base method therefore
        // covers direct and Experimental builder calls without patching the bridge twice.
        cronetBuilderEnableQuicMethod.addInstructions(
            0,
            """
                invoke-static { p1 }, $EXTENSION_CLASS_DESCRIPTOR->disableQUIC(Z)Z
                move-result p1
            """,
        )
    }
}
