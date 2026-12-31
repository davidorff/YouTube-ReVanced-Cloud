package app.revanced.patches.youtube.video.information

import app.revanced.patcher.patch.bytecodePatch

/**
 * Report-only test entry point used by the isolated 21.39.525 DEX compatibility smoke workflow.
 * The patch deliberately has no feature code: selecting it executes videoInformationPatch and
 * verifies every fingerprint and hook in that dependency without enabling a user-facing feature.
 */
@Suppress("unused")
val videoInformationMatcherSmokePatch = bytecodePatch(
    name = "Video information matcher smoke",
    description = "Verifies the Video Information bytecode hooks against the selected YouTube APK.",
) {
    dependsOn(videoInformationPatch)

    apply {
        // Intentionally empty. All checks are performed by the Video Information dependency.
    }
}
