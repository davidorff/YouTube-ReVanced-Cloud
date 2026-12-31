package app.revanced.patches.youtube.video.codecs

import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.opus.baseOpusCodecsPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/DisableVideoCodecsPatch;"

@Suppress("unused")
val enableOpusCodecPatch = bytecodePatch(
    name = "Enable OPUS codec",
    description = "Allows YouTube to select OPUS audio streams when available.",
) {
    dependsOn(
        sharedExtensionPatch,
        settingsPatch,
        addResourcesPatch,
        baseOpusCodecsPatch("$EXTENSION_CLASS_DESCRIPTOR->enableOpusCodec()Z"),
    )

    compatibleWith(
        "com.google.android.youtube"(
            "21.39.525",
        ),
    )

    apply {
        addResources("youtube", "video.codecs.disableVideoCodecsPatch")
        PreferenceScreen.VIDEO.addPreferences(
            SwitchPreference("revanced_enable_opus_codec"),
        )
    }
}
