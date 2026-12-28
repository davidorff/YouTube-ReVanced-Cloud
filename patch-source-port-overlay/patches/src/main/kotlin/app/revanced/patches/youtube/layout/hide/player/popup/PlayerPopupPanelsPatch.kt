package app.revanced.patches.youtube.layout.hide.player.popup

import app.revanced.patcher.accessFlags
import app.revanced.patcher.composingFirstMethod
import app.revanced.patcher.extensions.ExternalLabel
import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.parameterTypes
import app.revanced.patcher.returnType
import app.revanced.patcher.patch.BytecodePatchContext
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch
import app.revanced.patches.youtube.shared.getEngagementPanelControllerMethodMatch
import app.revanced.util.findInstructionIndicesReversedOrThrow
import com.android.tools.smali.dexlib2.AccessFlags
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction
import com.android.tools.smali.dexlib2.iface.reference.TypeReference

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/DisablePlayerPopupPanelsPatch;"
private const val MINIMAL_EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;"


/**
 * YouTube 21.39.525's Show Engagement Panel response command. The response
 * payload contains Lblpa and the command metadata carries triggered_on_ui_ready.
 */
private val BytecodePatchContext.playlistPanelUiReadyResponseMethodMatch by composingFirstMethod(
    "triggered_on_ui_ready",
) {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Lbcxo;", "Ljava/util/Map;")
}

@Suppress("unused")
val disablePlayerPopupPanelsPatch = bytecodePatch(
    name = "Disable player popup panels",
    description = "Adds an option to disable panels (such as live chat) from opening automatically and hides the compact playlist panel.",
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

        // Keep ReVanced's original auto-popup guard for live chat and other engagement panels.
        // Compact playlist suppression is independent from that optional setting.
        val engagementPanelControllerMethod = getEngagementPanelControllerMethodMatch().method
        engagementPanelControllerMethod.addInstructionsWithLabels(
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

        // Stop the automatic playlist-panel opening at the command handler, before
        // Lanzb.bU(...) creates or updates the fullscreen engagement-panel host.
        // This is deliberately limited to the exact playlist endpoint and the UI-ready
        // command metadata. Manually opened playlist panels and all other panels are kept.
        val playlistPanelResponseMethod = playlistPanelUiReadyResponseMethodMatch.method
        // The command has two Lblpa casts: the first is the response payload in v3,
        // the later one is an optional continuation payload in v0. Select the earliest
        // type-matching cast and obtain its register from DEX instead of assuming v3.
        val playlistResponseCastIndex = playlistPanelResponseMethod
            .findInstructionIndicesReversedOrThrow(Opcode.CHECK_CAST)
            .filter { index ->
                val reference = playlistPanelResponseMethod
                    .getInstruction<ReferenceInstruction>(index).reference
                reference is TypeReference && reference.type == "Lblpa;"
            }
            .minOrNull()
            ?: error("Could not locate the initial Lblpa response payload cast in the UI-ready panel command.")
        val playlistResponseRegister = playlistPanelResponseMethod
            .getInstruction<OneRegisterInstruction>(playlistResponseCastIndex).registerA
        check(playlistResponseRegister < 16) {
            "Playlist response payload register must fit the 35c invoke encoding: v$playlistResponseRegister"
        }

        playlistPanelResponseMethod.addInstructionsWithLabels(
            playlistResponseCastIndex + 1,
            """
                iget-boolean v0, v1, Lajur;->f:Z
                if-eqz v0, :playlist_panel_ui_ready_guard_continue
                invoke-static { v$playlistResponseRegister }, Lacam;->Z(Lblpa;)Z
                move-result v0
                if-eqz v0, :playlist_panel_ui_ready_guard_continue
                move-object/from16 v4, p2
                const-string v0, "triggered_on_ui_ready"
                sget-object v5, Ljava/lang/Boolean;->FALSE:Ljava/lang/Boolean;
                invoke-static { v4, v0, v5 }, Lafhs;->j(Ljava/util/Map;Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;
                move-result-object v0
                check-cast v0, Ljava/lang/Boolean;
                invoke-virtual {v0}, Ljava/lang/Boolean;->booleanValue()Z
                move-result v0
                if-eqz v0, :playlist_panel_ui_ready_guard_continue
                return-void
                :playlist_panel_ui_ready_guard_continue
                nop
            """,
        )

        // Lajrl.mk() is an interface method. Invoke it directly on the returned concrete
        // wrapper, then pass its View to the small, layout-specific playlist filter. This
        // avoids reflective access to an obfuscated, potentially non-public implementation.
        engagementPanelControllerMethod.findInstructionIndicesReversedOrThrow(Opcode.RETURN_OBJECT)
            .forEach { index ->
                val register = engagementPanelControllerMethod
                    .getInstruction<com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction>(index).registerA
                check(register < 16) {
                    "Lajrz.U(...) playlist wrapper register must fit invoke-interface's 35c encoding: v$register"
                }
                val scratchRegister = if (register == 0) 1 else 0
                val returnInstruction = engagementPanelControllerMethod.getInstruction(index)
                val skipLabel = "skip_compact_playlist_filter_$index"
                engagementPanelControllerMethod.addInstructionsWithLabels(
                    index,
                    """
                        if-eqz v$register, :$skipLabel
                        invoke-interface { v$register }, Lajrl;->mk()Landroid/view/View;
                        move-result-object v$scratchRegister
                        invoke-static { v$scratchRegister }, $MINIMAL_EXTENSION_CLASS_DESCRIPTOR->hidePlaylistPanelIfNeeded(Landroid/view/View;)V
                    """,
                    ExternalLabel(skipLabel, returnInstruction),
                )
            }
    }
}
