package app.revanced.patches.youtube.layout.hide.relatedvideooverlay

import app.revanced.patcher.extensions.ExternalLabel
import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.immutableClassDef
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.mapping.resourceMappingPatch
import app.revanced.util.findInstructionIndicesReversedOrThrow
import com.android.tools.smali.dexlib2.Opcode

@Suppress("unused")
val hideRelatedVideoOverlayPatch = bytecodePatch(
    name = "Hide related video overlay",
    description = "Keeps the fullscreen related-video overlay hidden after YouTube updates its layout state.",
) {
    dependsOn(
        addResourcesPatch,
        resourceMappingPatch,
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

        val relatedEndScreenResultsMethod =
            relatedEndScreenResultsParentMethod.immutableClassDef.getRelatedEndScreenResultsMethod()

        // Do not return from Largw.p(IZI)V early. That method also updates the related-panel
        // state machine and animation callbacks. Let YouTube finish its work, then force its
        // existing RecyclerView to GONE immediately before each normal return.
        relatedEndScreenResultsMethod.findInstructionIndicesReversedOrThrow(Opcode.RETURN_VOID)
            .forEach { index ->
                val returnInstruction = relatedEndScreenResultsMethod.getInstruction(index)
                val skipLabel = "related_overlay_already_hidden_$index"
                relatedEndScreenResultsMethod.addInstructionsWithLabels(
                    index,
                    """
                        iget-object v0, p0, Largw;->j:Landroid/support/v7/widget/RecyclerView;
                        if-eqz v0, :$skipLabel
                        const/16 v1, 0x8
                        invoke-virtual {v0, v1}, Landroid/view/View;->setVisibility(I)V
                    """,
                    ExternalLabel(skipLabel, returnInstruction),
                )
            }
    }
}
