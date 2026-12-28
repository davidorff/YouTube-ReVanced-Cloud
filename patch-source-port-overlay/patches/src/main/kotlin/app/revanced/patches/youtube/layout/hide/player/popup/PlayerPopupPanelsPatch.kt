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
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.RegisterRangeInstruction

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/DisablePlayerPopupPanelsPatch;"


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
    description = "Adds an option to disable automatic popup panels and prevents playlist panels from auto-opening on first playback.",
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
        // Playlist auto-open suppression below is independent from that optional setting.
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

        // The UI-ready command automatically opens the playlist engagement panel on the
        // first playback of a playlist video. Do not suppress the presenter: it owns shared
        // engagement-panel state and must still process comments, information and playlist data.
        //
        // For this one endpoint only, call the same presenter with its UI-ready boolean cleared.
        // Restore the original true value immediately after the result is captured so all later
        // command-handler bookkeeping, analytics and player work see their original state.
        val playlistPanelResponseMethod = playlistPanelUiReadyResponseMethodMatch.method
        val presenterReference =
            "Lanzb;->bU(Lbcxo;Lajrz;Lajwf;Lajrj;Ljava/lang/String;ZLjava/util/Map;)Lj$/util/Optional;"
        val playlistPresenterIndex = playlistPanelResponseMethod
            .findInstructionIndicesReversedOrThrow(Opcode.INVOKE_STATIC_RANGE)
            .firstOrNull { index ->
                playlistPanelResponseMethod
                    .getInstruction<ReferenceInstruction>(index).reference.toString() == presenterReference
            } ?: error("Could not locate the seven-argument fullscreen engagement-panel presenter call.")

        val presenterRange = playlistPanelResponseMethod
            .getInstruction<RegisterRangeInstruction>(playlistPresenterIndex)
        check(presenterRange.registerCount == 7) {
            "Expected seven contiguous presenter arguments; found ${presenterRange.registerCount}."
        }
        val uiReadyRegister = presenterRange.startRegister + 5
        check(uiReadyRegister == 7) {
            "Unexpected playlist UI-ready presenter argument register: v$uiReadyRegister (expected v7)."
        }
        val panelIdRegister = presenterRange.startRegister + 4
        check(panelIdRegister == 6) {
            "Unexpected playlist panel ID presenter argument register: v$panelIdRegister (expected v6)."
        }

        // The selected command-handler call may discard the Optional return value.
        // Preserve that exact behavior. If the original call consumes it, mirror its
        // move-result-object register on the playlist-only path as well.
        val presenterNextInstruction = playlistPanelResponseMethod.getInstruction(playlistPresenterIndex + 1)
        val presenterResultRegister = if (presenterNextInstruction.opcode == Opcode.MOVE_RESULT_OBJECT) {
            playlistPanelResponseMethod
                .getInstruction<OneRegisterInstruction>(playlistPresenterIndex + 1).registerA
        } else {
            check(
                presenterNextInstruction.opcode != Opcode.MOVE_RESULT &&
                    presenterNextInstruction.opcode != Opcode.MOVE_RESULT_WIDE,
            ) {
                "Presenter return value uses an unexpected move-result opcode: ${presenterNextInstruction.opcode}."
            }
            null
        }
        val capturePresenterResult = presenterResultRegister?.let { "move-result-object v$it\n" } ?: ""
        val instructionAfterPresenterCall = playlistPanelResponseMethod.getInstruction(
            playlistPresenterIndex + if (presenterResultRegister != null) 2 else 1,
        )
        val rangeStart = presenterRange.startRegister
        val rangeEnd = rangeStart + presenterRange.registerCount - 1

        playlistPanelResponseMethod.addInstructionsWithLabels(
            playlistPresenterIndex,
            """
                if-eqz v$uiReadyRegister, :playlist_panel_original_presenter
                const-string v14, "engagement-panel-playlist"
                invoke-virtual { v14, v$panelIdRegister }, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
                move-result v14
                if-eqz v14, :playlist_panel_original_presenter
                const/4 v$uiReadyRegister, 0x0
                invoke-static/range { v$rangeStart .. v$rangeEnd }, $presenterReference
                $capturePresenterResult                const/4 v$uiReadyRegister, 0x1
                goto :playlist_panel_presenter_after
                :playlist_panel_original_presenter
                nop
            """,
            ExternalLabel("playlist_panel_presenter_after", instructionAfterPresenterCall),
        )

    }
}
