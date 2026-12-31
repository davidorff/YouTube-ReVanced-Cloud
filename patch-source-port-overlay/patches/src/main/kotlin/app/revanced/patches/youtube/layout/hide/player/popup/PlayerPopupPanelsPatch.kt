package app.revanced.patches.youtube.layout.hide.player.popup

import app.revanced.patcher.extensions.addInstructionsWithLabels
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

        // Keep ReVanced's original user-selectable guard for live chat and other
        // engagement panels. The playlist-specific guard is a separate condition.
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

                # Only a new-panel request marked UI-ready is eligible.
                # Manual opens and ordinary panel updates keep the stock path.
                if-eqz p3, :playlist_autopen_continue
                if-eqz p4, :playlist_autopen_continue
                move-object/from16 v1, p1

                # Read Lblpa from the Show Engagement Panel response and resolve
                # its panel ID. The guard is limited to engagement-panel-playlist.
                sget-object v14, Lblpa;->b:Lbapa;
                invoke-static { v14 }, Lbapc;->-${'$'}${'$'}Nest${'$'}smcheckIsLite(Lbaol;)Lbapa;
                move-result-object v14
                move-object v3, v14
                invoke-virtual { v1, v14 }, Lbaox;->d(Lbapa;)V
                iget-object v15, v1, Lbaox;->l:Lbaop;
                iget-object v2, v14, Lbapa;->b:Ljava/lang/Object;
                iget-object v14, v14, Lbapa;->d:Lbaoz;
                invoke-virtual { v15, v14 }, Lbaop;->k(Lbaoz;)Ljava/lang/Object;
                move-result-object v15
                if-nez v15, :playlist_autopen_payload_present
                move-object v15, v2
                goto :playlist_autopen_payload_resolved
                :playlist_autopen_payload_present
                invoke-virtual { v3, v15 }, Lbapa;->d(Ljava/lang/Object;)Ljava/lang/Object;
                move-result-object v15
                :playlist_autopen_payload_resolved
                check-cast v15, Lblpa;
                invoke-static { v15 }, Lanzb;->bS(Lblpa;)Ljava/lang/String;
                move-result-object v15
                const-string v14, "engagement-panel-playlist"
                invoke-virtual { v14, v15 }, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
                move-result v14
                if-eqz v14, :playlist_autopen_continue

                # Return no panel object only for this automatic playlist-open request.
                # The common presenter and all unrelated panel paths remain intact.
                const/4 v14, 0x0
                return-object v14

                :playlist_autopen_continue
                nop
            """,
        )
    }
}
