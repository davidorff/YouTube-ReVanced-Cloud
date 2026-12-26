package app.revanced.patches.youtube.layout.hide.relatedvideooverlay

import app.revanced.patcher.extensions.addInstructions
import app.revanced.patcher.immutableClassDef
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.mapping.resourceMappingPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch
import com.android.tools.smali.dexlib2.builder.BuilderOffsetInstruction

@Suppress("unused")
val hideRelatedVideoOverlayPatch = bytecodePatch(
    name = "Hide related video overlay",
    description = "Hides the fullscreen related-video overlay after YouTube completes its controller update.",
) {
    dependsOn(
        addResourcesPatch,
        resourceMappingPatch,
        settingsPatch,
    )

    compatibleWith(
        "com.google.android.youtube"(
            "20.14.43",
            "20.21.37",
            "20.26.46",
            "20.31.42",
            "20.37.48",
            "20.40.45",
            "21.39.525",
        ),
    )

    apply {
        addResources("youtube", "layout.hide.relatedvideooverlay.hideRelatedVideoOverlayPatch")

        // Restore the missing user-facing control; the runtime default is ON.
        PreferenceScreen.PLAYER.addPreferences(
            SwitchPreference("revanced_hide_related_video_overlay"),
        )

        val relatedEndResultsMethod =
            relatedEndScreenResultsParentMethod.immutableClassDef.getRelatedEndScreenResultsMethod()
        val implementation = relatedEndResultsMethod.implementation
            ?: throw IllegalStateException("Largw.p(IZI)V has no mutable DEX implementation.")

        if (relatedEndResultsMethod.accessFlags and 0x8 != 0) {
            throw IllegalStateException("Largw.p(IZI)V unexpectedly became static; p0 is not a controller receiver.")
        }

        // This method overwrites p0 with an ObjectAnimator. Do not reserve or reuse a DEX
        // register: this method already uses every candidate local register. Instead, pass
        // the entry receiver to an extension helper that posts a main-thread Runnable. The
        // Runnable reads field j and hides its View after this synchronous controller update
        // returns, without modifying the original method's register state.
        val branchToOriginalEntry = implementation.instructions.any { instruction ->
            val branch = instruction as? BuilderOffsetInstruction
            branch?.target?.location?.index == 0
        }
        val handlerAtOriginalEntry = implementation.tryBlocks.any { block ->
            block.exceptionHandlers.any { handler -> handler.handlerCodeAddress == 0 }
        }
        if (branchToOriginalEntry || handlerAtOriginalEntry) {
            throw IllegalStateException(
                "Largw.p(IZI)V has a control-flow entry at its first instruction; main-thread deferred hide hook cannot be safely prepended."
            )
        }

        // Use /range because the physical register behind p0 can exceed invoke-static's 4-bit field.
        relatedEndResultsMethod.addInstructions(
            0,
            "invoke-static/range {p0 .. p0}, Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hideRelatedOverlayAfterControllerStateUpdate(Ljava/lang/Object;)V"
        )
    }
}
