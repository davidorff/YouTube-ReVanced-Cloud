package app.revanced.patches.youtube.layout.hide.player.popup

import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.fieldReference
import app.revanced.patcher.extensions.getInstruction
import com.android.tools.smali.dexlib2.iface.instruction.TwoRegisterInstruction
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch
import app.revanced.patches.youtube.shared.getEngagementPanelControllerMethodMatch

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/DisablePlayerPopupPanelsPatch;"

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
            "21.39.525"
        ),
    )

    apply {
        addResources("youtube", "layout.panels.popup.playerPopupPanelsPatch")

        PreferenceScreen.PLAYER.addPreferences(
            SwitchPreference("revanced_disable_player_popup_panels"),
        )

        val controllerMatch = getEngagementPanelControllerMethodMatch()
        val controllerMethod = controllerMatch.method

        // Read the current panel ID from the controller's active panel object.
        val panelIdField = controllerMethod.getInstruction(controllerMatch[-1]).fieldReference
        val panelIdIndex = controllerMatch[5]
        val (panelIdRegister, panelRegister) =
            with(controllerMethod.getInstruction<TwoRegisterInstruction>(panelIdIndex)) {
                Pair(registerA, registerB)
            }

        // p4 is YouTube's UI-ready/automatic-open flag. Do not intercept a panel that the
        // user explicitly opens from the player UI.
        controllerMethod.addInstructionsWithLabels(
            panelIdIndex,
            """
                if-eqz p4, :landscape_playlist_panel_allow
                iget-object v$panelIdRegister, v$panelRegister, $panelIdField
                invoke-static { v$panelIdRegister }, $EXTENSION_CLASS_DESCRIPTOR->hideLandscapePlaylistPanel(Ljava/lang/String;)Z
                move-result v$panelIdRegister
                if-eqz v$panelIdRegister, :landscape_playlist_panel_allow
                const/4 v$panelIdRegister, 0x0
                return-object v$panelIdRegister
                :landscape_playlist_panel_allow
                nop
            """,
        )

        // Preserve the existing global setting for other automatically opened popup panels.
        controllerMethod.addInstructionsWithLabels(
            0,
            """
                invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->disablePlayerPopupPanels()Z
                move-result v0
                if-eqz v0, :player_popup_panels
                if-eqz p4, :player_popup_panels
                const/4 v0, 0x0
                return-object v0
                :player_popup_panels
                nop
            """,
        )
    }
}
