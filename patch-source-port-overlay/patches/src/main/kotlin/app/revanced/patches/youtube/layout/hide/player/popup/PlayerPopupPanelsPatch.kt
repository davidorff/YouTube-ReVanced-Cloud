package app.revanced.patches.youtube.layout.hide.player.popup

import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.addInstruction
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.firstClassDef
import app.revanced.patcher.patch.PatchException
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch
import app.revanced.patches.youtube.shared.getEngagementPanelControllerMethodMatch
import app.revanced.util.findInstructionIndicesReversedOrThrow
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/DisablePlayerPopupPanelsPatch;"
private const val MINIMAL_EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;"

@Suppress("unused")
val disablePlayerPopupPanelsPatch = bytecodePatch(
    name = "Disable player popup panels",
    description = "Adds an option to disable panels (such as live chat) from opening automatically.",
) {
    dependsOn(
        sharedExtensionPatch,
        settingsPatch,
        addResourcesPatch,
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
        addResources("youtube", "layout.panels.popup.playerPopupPanelsPatch")

        PreferenceScreen.PLAYER.addPreferences(
            SwitchPreference("revanced_disable_player_popup_panels"),
        )

        // Keep ReVanced's original auto-popup guard for live chat and other
        // engagement panels. The compact playlist has its own view hierarchy
        // and is filtered separately when the panel view is materialized.
        getEngagementPanelControllerMethodMatch().method.addInstructionsWithLabels(
            0,
            """
                invoke-static {}, $EXTENSION_CLASS_DESCRIPTOR->disablePlayerPopupPanels()Z
                move-result v0
                if-eqz v0, :player_popup_panels
                if-eqz p4, :player_popup_panels
                const/4 v0, 0x0
                return-object v0
                :player_popup_panels
                nop
            """,
        )

        // Lajrl.mk() is the 21.39.525 EngagementPanel wrapper's View accessor.
        // Filter only the compact playlist view, identified by its actual header,
        // repeat and shuffle controls. Other engagement panels remain untouched.
        val panelWrapperClass = firstClassDef("Lajrl;")
        val panelViewMethod = panelWrapperClass.methods.singleOrNull { method ->
            method.name == "mk" &&
                method.parameterTypes.isEmpty() &&
                method.returnType == "Landroid/view/View;"
        } ?: throw PatchException(
            "Could not resolve the unique Lajrl.mk()Landroid/view/View; playlist panel view accessor.",
        )

        panelViewMethod.findInstructionIndicesReversedOrThrow(Opcode.RETURN_OBJECT).forEach { index ->
            val register = panelViewMethod.getInstruction<OneRegisterInstruction>(index).registerA
            panelViewMethod.addInstruction(
                index,
                "invoke-static { v$register }, $MINIMAL_EXTENSION_CLASS_DESCRIPTOR->hidePlaylistPanelIfNeeded(Landroid/view/View;)V",
            )
        }
    }
}
