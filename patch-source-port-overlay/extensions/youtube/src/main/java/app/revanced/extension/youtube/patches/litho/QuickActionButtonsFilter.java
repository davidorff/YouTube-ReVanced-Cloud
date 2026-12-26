package app.revanced.extension.youtube.patches.litho;

import app.revanced.extension.shared.patches.litho.Filter;
import app.revanced.extension.shared.patches.litho.FilterGroup.StringFilterGroup;
import app.revanced.extension.youtube.settings.Settings;

/**
 * Filters the dedicated fullscreen quick-actions component.
 * The "More videos" chip is not part of VideoActionButtonsFilter's video_action_bar.e.
 */
@SuppressWarnings("unused")
public final class QuickActionButtonsFilter extends Filter {
    private static final String QUICK_ACTIONS_PATH = "quick_actions.e";

    private final StringFilterGroup relatedVideosButton;

    public QuickActionButtonsFilter() {
        relatedVideosButton = new StringFilterGroup(
                Settings.HIDE_RELATED_VIDEOS_OVERLAY,
                "|fullscreen_related_videos"
        );
        addPathCallbacks(relatedVideosButton);
    }

    @Override
    public boolean isFiltered(String identifier, String accessibility, String path, byte[] buffer,
                              StringFilterGroup matchedGroup, FilterContentType contentType, int contentIndex) {
        return matchedGroup == relatedVideosButton
                && path != null
                && path.startsWith(QUICK_ACTIONS_PATH);
    }
}
