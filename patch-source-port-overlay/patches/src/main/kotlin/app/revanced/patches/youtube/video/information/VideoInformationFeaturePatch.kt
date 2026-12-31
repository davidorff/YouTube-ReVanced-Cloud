package app.revanced.patches.youtube.video.information

import app.revanced.patcher.patch.bytecodePatch

/**
 * Production entry point for the Video Information hooks.
 *
 * This deliberately selects the real VideoInformation dependency without shipping
 * the separate report-only matcher smoke patch in the daily-use APK.
 */
@Suppress("unused")
val videoInformationFeaturePatch = bytecodePatch(
    name = "Video information",
    description = "Hooks the current video's time, duration, and playback-speed state.",
) {
    dependsOn(videoInformationPatch)

    apply {
        // The production hooks are installed by videoInformationPatch.
    }
}
