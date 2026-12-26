package app.revanced.extension.youtube.patches;

import android.content.Context;
import android.content.res.Configuration;
import android.content.res.Resources;

import app.revanced.extension.shared.Utils;
import app.revanced.extension.youtube.settings.Settings;

@SuppressWarnings("unused")
public class DisablePlayerPopupPanelsPatch {
    /**
     * Injection point.
     */
    public static boolean disablePlayerPopupPanels() {
        return Settings.DISABLE_PLAYER_POPUP_PANELS.get();
    }

    /**
     * Injection point.
     * Hides only the automatically opened playlist side panel while the app is landscape.
     * The caller separately guards this hook with YouTube's UI-ready flag, so manual
     * opening of the playlist panel remains available.
     */
    public static boolean hideLandscapePlaylistPanel(String panelId) {
        if (!"engagement-panel-playlist".equals(panelId)) {
            return false;
        }

        Context context = Utils.getContext();
        int orientation = context != null
                ? context.getResources().getConfiguration().orientation
                : Resources.getSystem().getConfiguration().orientation;

        return orientation == Configuration.ORIENTATION_LANDSCAPE;
    }
}
