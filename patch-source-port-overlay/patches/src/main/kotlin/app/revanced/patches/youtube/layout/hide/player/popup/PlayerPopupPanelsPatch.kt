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
import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction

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

        // Skip only the final fullscreen panel presenter for the playlist's UI-ready
        // event. The command handler must continue its own bookkeeping, analytics,
        // controller state and deferred player work after this call.
        //
        // In the original 21.39.525 method, v7 is already the combined
        // (Lajur.f && triggered_on_ui_ready) flag, and v6 is the resolved panel ID.
        // Use v14 as a temporary register: v0 must remain untouched because the
        // original method has a later "throw v0" path inside its RuntimeException
        // handling region. Returning from the whole command handler is unsafe.
        val playlistPanelResponseMethod = playlistPanelUiReadyResponseMethodMatch.method
        val presenterReference =
            "Lanzb;->bU(Lbcxo;Lajrz;Lajwf;Lajrj;Ljava/lang/String;ZLjava/util/Map;)Lj$/util/Optional;"
        // The target method encodes this seven-register call as invoke-static/range.
        // Support both DEX encodings so a register-allocation change cannot make the
        // presenter lookup silently miss the intended call.
        val playlistPresenterIndex = (
            playlistPanelResponseMethod.findInstructionIndicesReversedOrThrow(Opcode.INVOKE_STATIC_RANGE) +
                playlistPanelResponseMethod.findInstructionIndicesReversedOrThrow(Opcode.INVOKE_STATIC)
            ).firstOrNull { index ->
                playlistPanelResponseMethod
                    .getInstruction<ReferenceInstruction>(index).reference.toString() == presenterReference
            }
            ?: error("Could not locate the common fullscreen engagement-panel presenter call.")
        val instructionAfterPresenter = playlistPanelResponseMethod.getInstruction(playlistPresenterIndex + 1)
        playlistPanelResponseMethod.addInstructionsWithLabels(
            playlistPresenterIndex,
            """
                if-eqz v7, :playlist_panel_presenter_call
                const-string v14, "engagement-panel-playlist"
                invoke-virtual { v14, v6 }, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
                move-result v14
                if-eqz v14, :playlist_panel_presenter_call
                goto :skip_playlist_panel_presenter
                :playlist_panel_presenter_call
                nop
            """,
            ExternalLabel("skip_playlist_panel_presenter", instructionAfterPresenter),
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
