/*
 * Copyright 2026 Morphe.
 * https://github.com/MorpheApp/morphe-patches/pull/2911
 * Minimal 1 layout behavior adapted for YouTube 21.39.525 from the Extended 540 dev source:
 * https://github.com/lavinhoque33/revanced-patches/tree/119794584e9de30daa47a0f3e38cdc995bcddc0d
 *
 * See the included NOTICE file for GPLv3 Section 7 terms that apply to this code.
 */

package app.revanced.extension.youtube.patches;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.animation.ValueAnimator;
import android.annotation.SuppressLint;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.graphics.Color;
import android.graphics.Rect;
import android.os.Build;
import android.graphics.drawable.AnimatedVectorDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.InsetDrawable;
import android.graphics.drawable.LayerDrawable;
import android.graphics.drawable.RippleDrawable;
import android.graphics.drawable.ShapeDrawable;
import android.graphics.drawable.shapes.OvalShape;
import android.os.Handler;
import android.os.Looper;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.ViewParent;
import android.view.animation.DecelerateInterpolator;
import android.widget.ImageView;
import android.widget.TextView;

import androidx.annotation.Nullable;

import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.util.Map;
import java.util.WeakHashMap;

import app.revanced.extension.shared.Logger;
import app.revanced.extension.shared.ResourceType;
import app.revanced.extension.shared.Utils;
import app.revanced.extension.shared.ui.Dim;
import app.revanced.extension.youtube.patches.MiniplayerPatch.MiniplayerType;
import app.revanced.extension.youtube.settings.Settings;
import app.revanced.extension.youtube.shared.PlayerType;
import kotlin.Unit;

/**
 * Rebuilds the legacy 'Minimal' miniplayer, which YouTube dropped the code for in 21.29.
 * <p>
 * Its layout {@code floaty_bar_controls} is still inflated as the miniplayer container, so the
 * player is reshaped into a bar and those original views are unhidden and driven from here.
 */
@SuppressWarnings("unused")
public final class MinimalMiniplayerPatch {

    private static final Handler RELATED_OVERLAY_HANDLER = new Handler(Looper.getMainLooper());

    /**
     * Keep Largw.p(IZI)V's original DEX registers untouched and inspect its receiver only after
     * the controller update has returned. The feature is user-configurable in Player settings.
     */
    public static void hideRelatedOverlayAfterControllerStateUpdate(Object controller) {
        if (controller != null && Settings.HIDE_RELATED_VIDEO_OVERLAY.get()) {
            RELATED_OVERLAY_HANDLER.post(new RelatedOverlayHideRunnable(controller));
        }
    }

    /**
     * Obfuscated fields can be declared by a superclass rather than the concrete runtime type.
     * Walk the full hierarchy instead of assuming that field j is declared directly on Largw.
     */
    private static Field findFieldInHierarchy(Class<?> type, String name) {
        for (Class<?> current = type; current != null && current != Object.class;
             current = current.getSuperclass()) {
            try {
                Field field = current.getDeclaredField(name);
                field.setAccessible(true);
                return field;
            } catch (NoSuchFieldException ignored) {
                // Continue with the superclass.
            } catch (RuntimeException inaccessible) {
                Logger.printDebug(() -> "Related overlay field access unavailable: "
                        + inaccessible.getClass().getSimpleName());
            }
        }
        return null;
    }

    /**
     * YouTube 21.39.525 defines app_related_endscreen_results as a LAYOUT, not an ID.
     * The inflated RecyclerView is held by Largw.j; Largw.b is the optional alternate renderer.
     * Resolve those concrete View fields directly instead of querying a nonexistent resource ID.
     */
    static View findRelatedResultsView(Object controller, String fieldName)
            throws IllegalAccessException {
        Field field = findFieldInHierarchy(controller.getClass(), fieldName);
        if (field == null || !View.class.isAssignableFrom(field.getType())) return null;
        Object value = field.get(controller);
        return value instanceof View view ? view : null;
    }

    /**
     * The lower-right "Show playlist videos" control is a separate player overlay. In stock
     * 21.39.525 it lives under playlist_entry_point_container / playlist_entry_point_bar.
     */
    static boolean hidePlaylistEntryPoint(View root) {
        if (root == null) return false;
        boolean hidden = false;
        for (String resourceName : new String[]{
                "playlist_entry_point_container",
                "playlist_entry_point_bar",
                "playlist_entry_point_stub"
        }) {
            int id = Utils.getResourceIdentifier(ResourceType.ID, resourceName);
            if (id == 0) continue;
            View view = root.findViewById(id);
            if (view != null && view.getVisibility() != View.GONE) {
                view.setVisibility(View.GONE);
                hidden = true;
            }
        }
        return hidden;
    }

    static final class RelatedOverlayHideRunnable implements Runnable {
        private final Object controller;
        private final int attempt;

        RelatedOverlayHideRunnable(Object controller) {
            this(controller, 0);
        }

        RelatedOverlayHideRunnable(Object controller, int attempt) {
            this.controller = controller;
            this.attempt = attempt;
        }

        @Override
        public void run() {
            if (!Settings.HIDE_RELATED_VIDEO_OVERLAY.get()) return;
            boolean foundRelated = false;
            boolean foundEntryPoint = false;
            try {
                View primaryResults = findRelatedResultsView(controller, "j");
                View alternateResults = findRelatedResultsView(controller, "b");
                if (primaryResults != null) {
                    primaryResults.setVisibility(View.GONE);
                    foundRelated = true;
                }
                if (alternateResults != null) {
                    alternateResults.setVisibility(View.GONE);
                    foundRelated = true;
                }

                View root = primaryResults != null ? primaryResults.getRootView()
                        : alternateResults != null ? alternateResults.getRootView()
                        : controller instanceof View view ? view.getRootView() : null;
                foundEntryPoint = hidePlaylistEntryPoint(root);

                if (foundRelated || foundEntryPoint) {
                    final boolean relatedHidden = foundRelated;
                    final boolean entryPointHidden = foundEntryPoint;
                    Logger.printDebug(() -> "Fullscreen related-video and playlist entry overlays suppressed"
                            + " related=" + relatedHidden + " entryPoint=" + entryPointHidden);
                }
            } catch (Exception exception) {
                // This is an optional UI filter. Never turn reflection/layout drift into a user toast.
                Logger.printDebug(() -> "Related-video overlay inspection skipped: "
                        + exception.getClass().getSimpleName());
            }

            // The playlist entry point can be inflated after the related-results RecyclerView.
            // Recheck briefly so both modern and legacy player layouts are covered.
            if (attempt < 20 && (!foundRelated || !foundEntryPoint)) {
                RELATED_OVERLAY_HANDLER.postDelayed(
                        new RelatedOverlayHideRunnable(controller, attempt + 1), 75L);
            }
        }
    }


    /**
     * Interface to use obfuscated methods.
     */
    public interface MiniplayerBoundsController {
        // Method is added during patching.
        void patch_setBounds(Rect bounds);
    }

    private static final int MODERN_MINIPLAYER_OVERLAY_ACTION_BUTTON = Utils.getResourceIdentifier(
            ResourceType.ID, "modern_miniplayer_overlay_action_button");
    private static final int MODERN_MINIPLAYER_CLOSE = Utils.getResourceIdentifier(
            ResourceType.ID, "modern_miniplayer_close");
    private static final int MODERN_MINIPLAYER_EXPAND = Utils.getResourceIdentifier(
            ResourceType.ID, "modern_miniplayer_expand");
    private static final String ACCESSIBILITY_MINIPLAYER_VIEW_STRING = Utils.getResourceString(Utils.getResourceIdentifier(ResourceType.STRING,
            "accessibility_miniplayer_view"));

    private static final boolean ENABLED =
            Settings.MINIPLAYER_TYPE.get() == MiniplayerType.MINIMAL_BAR;

    /**
     * YouTube's own {@code floaty_bar_height}.
     */
    private static final int BAR_HEIGHT = Dim.dp(56);

    /**
     * Detached from the edges, so the rounded corners the miniplayer already has are visible.
     */
    private static final int BAR_MARGIN = Dim.dp8;

    /**
     * Derived from the height, so the thumbnail keeps 16:9 through every frame of the morph.
     */
    private static int videoWidthFor(int height) {
        return Math.round(height * 16f / 9f);
    }

    private static final long TICK_MILLIS = 500;

    /**
     * Content description YouTube puts on the action button while the video is playing.
     */
    private static final int PAUSE_DESCRIPTION = Utils.getResourceIdentifier(ResourceType.STRING, "accessibility_pause");

    private static final long MORPH_MILLIS = 220;

    /**
     * Reused, because the bounds hooks run for every frame of a drag.
     */
    private static final Rect originalBounds = new Rect();
    private static final Rect barBounds = new Rect();

    /**
     * The last bounds YouTube itself asked for, used to keep the bar at the resting position.
     */
    private static final Rect lastBounds = new Rect();

    /**
     * The bounds the player is actually using, ours or YouTube's.
     */
    private static final Rect currentBounds = new Rect();

    private static final Rect clipBounds = new Rect();
    private static final Rect dockedBounds = new Rect();
    private static final Rect safeWindowBounds = new Rect();
    private static final Rect visibleDisplayFrame = new Rect();
    private static final int[] windowLocation = new int[2];
    private static final int[] rootWindowLocation = new int[2];
    private static final int[] rootScreenLocation = new int[2];

    private static final Rect morphFrom = new Rect();
    private static final Rect morphTo = new Rect();
    private static final Rect morphCurrent = new Rect();

    private static WeakReference<ViewGroup> controlsRef = new WeakReference<>(null);
    private static WeakReference<View> barContainerRef = new WeakReference<>(null);
    private static WeakReference<TextView> titleRef = new WeakReference<>(null);
    private static WeakReference<TextView> subtitleRef = new WeakReference<>(null);
    private static WeakReference<ImageView> playPauseRef = new WeakReference<>(null);
    private static WeakReference<View> closeButtonRef = new WeakReference<>(null);
    private static WeakReference<View> closeButtonInsetTargetRef = new WeakReference<>(null);
    private static int originalCloseButtonMarginEnd;
    private static WeakReference<View> positionedPlayerRef = new WeakReference<>(null);
    private static float originalPlayerTranslationX;
    private static float originalPlayerTranslationY;
    private static int lastPlayerOffsetX = Integer.MIN_VALUE;
    private static int lastPlayerOffsetY = Integer.MIN_VALUE;
    private static WeakReference<View> modernActionButtonRef = new WeakReference<>(null);
    private static WeakReference<View> modernCloseButtonRef = new WeakReference<>(null);
    private static WeakReference<View> modernExpandButtonRef = new WeakReference<>(null);
    private static int modernActionOriginalVisibility = View.VISIBLE;
    private static int modernCloseOriginalVisibility = View.VISIBLE;
    private static int modernExpandOriginalVisibility = View.VISIBLE;
    private static boolean modernOverlayButtonsHidden;
    private static WeakReference<View> watchPlayerRef = new WeakReference<>(null);
    private static WeakReference<View> skipAdRef = new WeakReference<>(null);
    private static WeakReference<View> navigationBarRef = new WeakReference<>(null);
    private static WeakReference<MiniplayerBoundsController> boundsControllerRef = new WeakReference<>(null);
    private static WeakReference<View> rootLayoutRef = new WeakReference<>(null);
    private static View.OnLayoutChangeListener rootLayoutListener;
    private static int rootLayoutWidth = -1;
    private static int rootLayoutHeight = -1;
    /** Original clipping state for every ViewGroup ancestor touched by Minimal 1. */
    private static final class AncestorClippingState {
        final boolean clipChildren;
        final boolean clipToPadding;
        @Nullable final Rect clipBounds;

        AncestorClippingState(ViewGroup group) {
            clipChildren = group.getClipChildren();
            clipToPadding = group.getClipToPadding();
            Rect current = group.getClipBounds();
            clipBounds = current == null ? null : new Rect(current);
        }
    }

    private static final Map<ViewGroup, AncestorClippingState> originalAncestorClipping =
            new WeakHashMap<>();

    private static boolean listenersInstalled;
    private static boolean ticking;
    private static boolean playing;
    private static boolean morphing;
    private static float contentAlpha = 1f;

    /**
     * Set while pushing bounds of our own, which come back through the hook that reads them.
     */
    private static boolean applyingBounds;
    private static boolean refreshingWindowBounds;
    private static ValueAnimator morphAnimator;

    /**
     * Whether the player currently holds the bar shape. The player type cannot answer this,
     * it already reports the new state by the time the change is delivered.
     */
    private static boolean barShapeApplied;

    private static final int Y_OFFSET_FIX = 0;

    /**
     * Injection point.
     * <p>
     * The legacy bar layout, looked up by YouTube itself and then left unused.
     */
    public static void setLegacyControls(ViewGroup controlsLayout) {
        if (!ENABLED) return;

        try {
            controlsRef = new WeakReference<>(controlsLayout);
            barContainerRef = new WeakReference<>(controlsLayout.getParent() instanceof View barContainer ? barContainer : null);
            prepareMinimalBarContainer(controlsLayout);
            installRootLayoutListener();
            watchPlayerRef = new WeakReference<>(null);
            skipAdRef = new WeakReference<>(null);
            navigationBarRef = new WeakReference<>(null);
            captureModernOverlayButtons(controlsLayout);

            TextView title = Utils.getChildViewByResourceName(controlsLayout, "floaty_title");
            titleRef = new WeakReference<>(title);
            if (title != null) title.setVisibility(View.VISIBLE);

            TextView subtitle = Utils.getChildViewByResourceName(controlsLayout, "floaty_subtitle_text");
            subtitleRef = new WeakReference<>(subtitle);
            if (subtitle != null) subtitle.setVisibility(View.VISIBLE);

            ImageView playPause = Utils.getChildViewByResourceName(controlsLayout, "floaty_play_pause_button");
            playPauseRef = new WeakReference<>(playPause);
            if (playPause != null) {
                playPause.setOnClickListener(v ->
                        clickModernButton(modernActionButtonRef, "play/pause"));
                holdTouch(playPause);
                styleButton(playPause);
                // The morph YouTube animates its own play button with is a 48dp drawable and
                // the plain icons are 24dp, so both are scaled into the same box.
                playPause.setScaleType(ImageView.ScaleType.FIT_CENTER);
                playPause.setPadding(Dim.dp12, Dim.dp12, Dim.dp12, Dim.dp12);
            }

            ImageView close = Utils.getChildViewByResourceName(controlsLayout, "floaty_close_button");
            if (close != null) {
                closeButtonRef = new WeakReference<>(close);
                close.setOnClickListener(v -> closeBar());
                holdTouch(close);
                setIcon(close, "yt_outline_experimental_x_vd_theme_24", "yt_outline_x_black_24");
                styleButton(close);
                updateLandscapeActionButtonInset();
            }

            View subtitleBar = Utils.getChildViewByResourceName(controlsLayout, "floaty_subtitle_bar");
            if (subtitleBar != null) {
                subtitleBar.setVisibility(View.VISIBLE);
            }

            startAfterVideo(title);
            startAfterVideo(subtitleBar);

            // Nothing drives this anymore and it would only draw an empty track.
            View progressBar = Utils.getChildViewByResourceName(controlsLayout, "progress_bar");
            if (progressBar != null) {
                progressBar.setVisibility(View.GONE);
            }

            setBarGestures(controlsLayout);

            View playerSurface = findInWindow("watch_player");
            watchPlayerRef = new WeakReference<>(playerSurface);
            if (playerSurface != null) {
                installPlayerSurfaceGestures(playerSurface);
                prepareMinimalBarContainer(controlsLayout);
                Logger.printDebug(() -> "Minimal 1 player surface gesture target attached: "
                        + playerSurface.getClass().getName());
            } else {
                Logger.printDebug(() -> "Minimal 1 player surface gesture target was not found during controls attach");
            }

            View barContainer = controlsLayout.getParent() instanceof View ? (View) controlsLayout.getParent() : null;
            if (barContainer != null) {
                setBarGestures(barContainer);
            }

            installListeners();
            updateBar();

            Logger.printDebug(() -> "Legacy miniplayer controls attached");
        } catch (Exception ex) {
            Logger.printException(() -> "setLegacyControls failure", ex);
        }
    }

    /**
     * Injection point.
     * <p>
     * YouTube unconditionally hides the legacy bar contents.
     */
    public static int getLegacyControlsVisibility(int original) {
        // Any other shape and these would sit across the whole screen.
        if (shouldUseMinimalBar() && (inBarMode()
                || PlayerType.getCurrent() == PlayerType.WATCH_WHILE_MINIMIZED)) {
            // Keep the Minimal 1 controls visible during same-state orientation relayouts,
            // where PlayerType does not emit another transition notification.
            setContentAlpha(morphing ? contentAlpha : 1f);

            return View.VISIBLE;
        }

        return original;
    }

    /**
     * Injection point.
     * <p>
     * Called for every miniplayer bounds change, including each frame of a drag.
     */
    public static Rect getMiniplayerBounds(int left, int top, int right, int bottom) {
        originalBounds.set(left, top, right, bottom);

        return getMinimalBarBounds(originalBounds);
    }

    /**
     * Injection point.
     * <p>
     * The argument belongs to YouTube and is never modified in place.
     */
    public static Rect getMinimalBarBounds(Rect original) {
        try {
            if (!ENABLED) {
                return original;
            }

            // Minimal 1 is orientation-independent. In landscape, use the measured app
            // window width and the native resting bottom edge just as in portrait.
            if (applyingBounds) {
                // Our own bounds pass is echoed back through YouTube's hook.
                currentBounds.set(original);
                return original;
            }

            if (morphing) {
                // Do not allow YouTube's competing corner-bounds pass to draw over the morph.
                return currentBounds;
            }

            Rect docked = dockToStart(original);
            lastBounds.set(docked);

            if (PlayerType.getCurrent() == PlayerType.WATCH_WHILE_MINIMIZED) {
                barBoundsFor(docked);
                currentBounds.set(barBounds);
                barShapeApplied = true;
                return barBounds;
            }

            currentBounds.set(docked);

            return docked;
        } catch (Exception ex) {
            Logger.printException(() -> "getMinimalBarBounds failure", ex);
        }

        return original;
    }

    /**
     * Docked where the thumbnail sits, otherwise YouTube's collapse animation ends in the
     * opposite corner and the thumbnail has to travel the whole width afterward.
     */
    private static Rect dockToStart(Rect original) {
        final int windowWidth = getWidthPixels();
        if (original.left == 0 && original.width() == windowWidth) return original;

        // Modern 4 reports a floating card rectangle. Minimal 1 must span the app window,
        // regardless of whether YouTube has already positioned that card at the left edge.
        dockedBounds.set(0, original.top, windowWidth, original.bottom);
        return dockedBounds;
    }

    /**
     * Convert the Android system-bar insets into the coordinate space used by YouTube's
     * miniplayer bounds controller. The root can draw edge-to-edge, so its measured size alone
     * is not a safe content rectangle.
     */
    private static void getSafeWindowBounds(@Nullable View root, Rect out) {
        if (root == null || root.getWidth() <= 0 || root.getHeight() <= 0) {
            out.setEmpty();
            return;
        }

        final int width = root.getWidth();
        final int height = root.getHeight();
        out.set(0, 0, width, height);

        WindowInsets insets = root.getRootWindowInsets();
        if (insets != null) {
            // Use the cross-version system-window inset accessors. The visible display frame
            // below supplies an additional real-screen boundary for transparent edge-to-edge bars.
            out.set(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(),
                    width - insets.getSystemWindowInsetRight(),
                    height - insets.getSystemWindowInsetBottom());
        }

        // WindowInsets may legitimately report zero for a transparent edge-to-edge bar on some
        // builds. Intersect with the actual visible display frame on every API level so the
        // player never occupies system-owned pixels merely because the bar is transparent.
        root.getWindowVisibleDisplayFrame(visibleDisplayFrame);
        root.getLocationOnScreen(rootScreenLocation);
        if (!visibleDisplayFrame.isEmpty()) {
            int visibleLeft = visibleDisplayFrame.left - rootScreenLocation[0];
            int visibleTop = visibleDisplayFrame.top - rootScreenLocation[1];
            int visibleRight = visibleDisplayFrame.right - rootScreenLocation[0];
            int visibleBottom = visibleDisplayFrame.bottom - rootScreenLocation[1];
            int clippedLeft = Math.max(out.left, visibleLeft);
            int clippedTop = Math.max(out.top, visibleTop);
            int clippedRight = Math.min(out.right, visibleRight);
            int clippedBottom = Math.min(out.bottom, visibleBottom);
            if (clippedRight > clippedLeft && clippedBottom > clippedTop) {
                out.set(clippedLeft, clippedTop, clippedRight, clippedBottom);
            }
        }

        out.left = Math.max(0, Math.min(width, out.left));
        out.top = Math.max(0, Math.min(height, out.top));
        out.right = Math.max(out.left, Math.min(width, out.right));
        out.bottom = Math.max(out.top, Math.min(height, out.bottom));
        if (out.isEmpty()) out.set(0, 0, width, height);
    }

    private static void barBoundsFor(Rect resting) {
        ViewGroup controls = controlsRef.get();
        View root = controls == null ? null : controls.getRootView();
        getSafeWindowBounds(root, safeWindowBounds);

        int left = safeWindowBounds.left + BAR_MARGIN;
        int right = safeWindowBounds.right - BAR_MARGIN;
        int bottom = Math.min(barBottomFor(resting), safeWindowBounds.bottom) - BAR_MARGIN;

        // YouTube's pre-minimized Rect can retain portrait-era coordinates after rotation.
        // Clamp all four edges to the actual system-bar-safe window, not the full display root.
        bottom = Math.max(safeWindowBounds.top + BAR_HEIGHT + BAR_MARGIN, bottom);
        int minimumRight = left + videoWidthFor(BAR_HEIGHT);
        right = Math.max(minimumRight, right);
        if (safeWindowBounds.width() > 0) right = Math.min(right, safeWindowBounds.right);

        barBounds.set(left, bottom - BAR_HEIGHT, right, bottom);
    }

    /**
     * Not {@link Dim#getScreenWidth()}, which measures the display. A bar spans the window,
     * and the two differ in split screen and on foldables.
     */
    private static int getWidthPixels() {
        ViewGroup controls = controlsRef.get();
        if (controls != null) {
            int windowWidth = controls.getRootView().getWidth();
            if (windowWidth > 0) return windowWidth;
        }
        return Dim.SCREEN_WIDTH;
    }

    /**
     * A floating miniplayer keeps a margin to the navigation bar, a docked bar sits against it.
     * While the navigation bar is away, YouTube's own resting edge is already the right one.
     */
    private static int barBottomFor(Rect resting) {
        ViewGroup controls = controlsRef.get();
        View navigationBar = navigationBar(controls);
        if (navigationBar == null || !navigationBar.isShown()) return resting.bottom - Y_OFFSET_FIX;

        navigationBar.getLocationInWindow(windowLocation);
        View root = controls == null ? null : controls.getRootView();
        if (root != null) root.getLocationInWindow(rootWindowLocation);

        // Convert the app navigation view into the same root-local coordinate space as the
        // controller Rect. getLocationInWindow alone can be offset by an edge-to-edge decor root.
        final int top = windowLocation[1] - rootWindowLocation[1]
                - Math.round(navigationBar.getTranslationY()) - Y_OFFSET_FIX;

        // A vertical YouTube navigation rail is a side boundary, handled by system insets.
        if (navigationBar.getWidth() < navigationBar.getHeight()) {
            return resting.bottom - Y_OFFSET_FIX;
        }
        return top;
    }

    /**
     * Injection point.
     * <p>
     * The rect the video is scaled into, which for a bar is a cropped slice.
     */
    public static void applyVideoRect(Rect videoRect) {
        try {
            if (!ENABLED) return;

            if (!shouldUseMinimalBar() || !inBarMode()) {
                // Restore the full video rect between expanded and minimized states.
                videoRect.left = 0;
                videoRect.right = getWidthPixels();
                return;
            }

            final int videoWidth = videoWidthFor(currentBounds.height());
            videoRect.set(currentBounds);
            if (Utils.isRightToLeftLocale()) {
                videoRect.left = videoRect.right - videoWidth;
            } else {
                videoRect.right = videoRect.left + videoWidth;
            }
        } catch (Exception ex) {
            Logger.printException(() -> "applyVideoRect failure", ex);
        }
    }

    private static boolean isLandscapeUi() {
        ViewGroup controls = controlsRef.get();
        if (controls != null) {
            // The measured app window is authoritative, including split-screen and foldables.
            View root = controls.getRootView();
            if (root.getWidth() > 0 && root.getHeight() > 0
                    && root.getWidth() != root.getHeight()) {
                return root.getWidth() > root.getHeight();
            }

            int appOrientation = controls.getResources().getConfiguration().orientation;
            if (appOrientation == Configuration.ORIENTATION_LANDSCAPE) return true;
            if (appOrientation == Configuration.ORIENTATION_PORTRAIT) return false;
        }

        // Button/view creation can run before setLegacyControls supplies controlsRef.
        int systemOrientation = Resources.getSystem().getConfiguration().orientation;
        if (systemOrientation == Configuration.ORIENTATION_LANDSCAPE) return true;
        if (systemOrientation == Configuration.ORIENTATION_PORTRAIT) return false;

        return Dim.SCREEN_WIDTH > Dim.SCREEN_HEIGHT;
    }

    private static boolean shouldUseMinimalBar() {
        // The selected Minimal 1 layout must not revert to YouTube's stock card in landscape.
        return ENABLED;
    }

    private static void leaveMinimalBarMode() {
        cancelMorph();
        barShapeApplied = false;
        setContentAlpha(1f);

        View player = watchPlayerRef.get();
        if (player == null) player = findInWindow("watch_player");
        if (player != null) {
            restorePlayerSurfacePosition(player);
            player.setClipBounds(null);
        }
        showControls(false);
        restoreMinimalBarContainerClipping();
        updateModernOverlayButtonVisibility();
    }

    private static boolean inBarMode() {
        return morphing || barShapeApplied;
    }

    /**
     * Injection point.
     */
    public static void setBoundsController(MiniplayerBoundsController controller) {
        if (!ENABLED) return;

        MiniplayerBoundsController previousController = boundsControllerRef.get();
        boolean controllerChanged = previousController != controller;
        boundsControllerRef = new WeakReference<>(controller);

        // This hook is injected into the same method used by patch_setBounds(). During our
        // own bounds update it is re-entered synchronously; never start another refresh from
        // that recursive call. Also avoid refreshing on every ordinary YouTube layout pass.
        if (!controllerChanged || applyingBounds || refreshingWindowBounds
                || PlayerType.getCurrent() != PlayerType.WATCH_WHILE_MINIMIZED) return;

        ViewGroup controls = controlsRef.get();
        if (controls != null) refreshMinimalBarForWindow(controls.getRootView());
    }

    /**
     * Animates whatever shape the player was left in into the bar. A slow collapse settles the
     * bounds while the player still reports itself as sliding, so nothing else sets them again.
     */
    private static void applyBarShape() {
        try {
            cancelMorph();

            if (lastBounds.isEmpty()) return;

            MiniplayerBoundsController controller = boundsControllerRef.get();
            if (controller == null) {
                Logger.printDebug(() -> "No miniplayer bounds controller");
                return;
            }

            morphFrom.set(currentBounds.isEmpty() ? lastBounds : currentBounds);
            barBoundsFor(lastBounds);
            morphTo.set(barBounds);
            barShapeApplied = true;
            showControls(true);

            if (morphFrom.equals(morphTo)) {
                setBounds(controller, morphTo);
                updateVideoClip();
                return;
            }

            setContentAlpha(0f);
            runMorph(true, () -> setContentAlpha(1f));
        } catch (Exception ex) {
            morphing = false;
            Logger.printException(() -> "applyBarShape failure", ex);
        }
    }

    private static void setBounds(MiniplayerBoundsController controller, Rect bounds) {
        applyingBounds = true;
        try {
            controller.patch_setBounds(bounds);
        } finally {
            applyingBounds = false;
        }

        currentBounds.set(bounds);
    }

    private static void runMorph(boolean fadeInContent, Runnable onEnd) {
        morphing = true;

        ValueAnimator animator = ValueAnimator.ofFloat(0f, 1f);
        animator.setDuration(MORPH_MILLIS);
        animator.setInterpolator(new DecelerateInterpolator());
        animator.addUpdateListener(value ->
                onMorphFrame((float) value.getAnimatedValue(), fadeInContent));
        animator.addListener(new AnimatorListenerAdapter() {
            @Override
            public void onAnimationEnd(Animator animation) {
                morphing = false;
                morphAnimator = null;
                currentBounds.set(morphTo);
                updateVideoClip();
                onEnd.run();
            }
        });

        morphAnimator = animator;
        animator.start();
    }

    private static void onMorphFrame(float fraction, boolean fadeInContent) {
        MiniplayerBoundsController controller = boundsControllerRef.get();
        if (controller == null) {
            cancelMorph();
            return;
        }

        morphCurrent.set(
                interpolate(morphFrom.left, morphTo.left, fraction),
                interpolate(morphFrom.top, morphTo.top, fraction),
                interpolate(morphFrom.right, morphTo.right, fraction),
                interpolate(morphFrom.bottom, morphTo.bottom, fraction)
        );

        setBounds(controller, morphCurrent);
        updateVideoClip();

        if (fadeInContent) {
            // The text would otherwise sit on top of the video, still wide at this point.
            setContentAlpha(Math.max(0f, (fraction - 0.4f) / 0.6f));
        }
    }

    private static void cancelMorph() {
        ValueAnimator animator = morphAnimator;
        morphAnimator = null;
        morphing = false;

        if (animator != null) {
            // Cancelling would otherwise report the morph as finished.
            animator.removeAllListeners();
            animator.cancel();
        }
    }

    private static int interpolate(int from, int to, float fraction) {
        return Math.round(from + (to - from) * fraction);
    }

    private static void setContentAlpha(float alpha) {
        contentAlpha = alpha;
        ViewGroup controls = controlsRef.get();
        if (controls != null) {
            controls.setAlpha(alpha);
        }
    }

    /**
     * Called from {@link MiniplayerPatch} for each modern overlay button that is created.
     */
    static void setModernOverlayButton(View button) {
        if (button == null) return;

        try {
            final int id = button.getId();
            if (id == MODERN_MINIPLAYER_OVERLAY_ACTION_BUTTON) {
                if (modernActionButtonRef.get() != button) {
                    modernActionOriginalVisibility = button.getVisibility();
                    modernActionButtonRef = new WeakReference<>(button);
                }
            } else if (id == MODERN_MINIPLAYER_CLOSE) {
                if (modernCloseButtonRef.get() != button) {
                    modernCloseOriginalVisibility = button.getVisibility();
                    modernCloseButtonRef = new WeakReference<>(button);
                }
            } else if (id == MODERN_MINIPLAYER_EXPAND) {
                if (modernExpandButtonRef.get() != button) {
                    modernExpandOriginalVisibility = button.getVisibility();
                    modernExpandButtonRef = new WeakReference<>(button);
                }
            } else {
                return;
            }

            updateModernOverlayButtonVisibility();
            // A replacement view can be created while the previous set is already hidden.
            if (modernOverlayButtonsHidden) button.setVisibility(View.GONE);
        } catch (Exception ex) {
            Logger.printException(() -> "setModernOverlayButton failure", ex);
        }
    }

    private static boolean shouldHideModernOverlayButtons() {
        return shouldUseMinimalBar()
                && (inBarMode() || PlayerType.getCurrent() == PlayerType.WATCH_WHILE_MINIMIZED);
    }

    private static void updateModernOverlayButtonVisibility() {
        final boolean hide = shouldHideModernOverlayButtons();
        if (hide == modernOverlayButtonsHidden) return;

        modernOverlayButtonsHidden = hide;
        final int actionVisibility = hide ? View.GONE : modernActionOriginalVisibility;
        final int closeVisibility = hide ? View.GONE : modernCloseOriginalVisibility;
        final int expandVisibility = hide ? View.GONE : modernExpandOriginalVisibility;

        View action = modernActionButtonRef.get();
        View close = modernCloseButtonRef.get();
        View expand = modernExpandButtonRef.get();

        if (action != null) action.setVisibility(actionVisibility);
        if (close != null) close.setVisibility(closeVisibility);
        if (expand != null) expand.setVisibility(expandVisibility);
    }

    private static void captureModernOverlayButtons(ViewGroup controls) {
        if (controls == null) return;
        View root = controls.getRootView();
        if (!(root instanceof ViewGroup rootGroup)) return;

        View action = Utils.getChildViewByResourceName(rootGroup, "modern_miniplayer_overlay_action_button");
        View close = Utils.getChildViewByResourceName(rootGroup, "modern_miniplayer_close");
        View expand = Utils.getChildViewByResourceName(rootGroup, "modern_miniplayer_expand");
        if (action != null) setModernOverlayButton(action);
        if (close != null) setModernOverlayButton(close);
        if (expand != null) setModernOverlayButton(expand);
    }

    @Nullable
    private static View findInWindow(String resourceName) {
        ViewGroup controls = controlsRef.get();
        if (controls == null || !(controls.getRootView() instanceof ViewGroup rootGroup)) return null;
        return Utils.getChildViewByResourceName(rootGroup, resourceName);
    }

    /**
     * YouTube reads a gesture against the shape of its own miniplayer, which the bar is not, so
     * the bar answers for itself: a tap or a drag up expands, a drag down closes.
     */
    @SuppressLint("ClickableViewAccessibility")
    private static void setBarGestures(View target) {
        final int slop = Dim.dp20;

        target.setContentDescription(ACCESSIBILITY_MINIPLAYER_VIEW_STRING);

        target.setOnTouchListener(new View.OnTouchListener() {
            float downX;
            float downY;
            boolean tracking;
            boolean closeTriggered;

            @Override
            public boolean onTouch(View view, MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        if (!shouldUseMinimalBar() || (!inBarMode()
                                && PlayerType.getCurrent() != PlayerType.WATCH_WHILE_MINIMIZED)) {
                            tracking = false;
                            return false;
                        }
                        downX = event.getRawX();
                        downY = event.getRawY();
                        tracking = true;
                        closeTriggered = false;
                        keepTouchFromParent(view);
                        Logger.printDebug(() -> "Minimal 1 touch down target=" + view.getClass().getSimpleName());
                        return true;

                    case MotionEvent.ACTION_MOVE:
                        if (!tracking) return false;
                        final float movedDown = event.getRawY() - downY;
                        final float movedAcross = Math.abs(event.getRawX() - downX);
                        if (!closeTriggered && movedDown > slop && movedDown > movedAcross * 1.10f) {
                            closeTriggered = true;
                            Logger.printDebug(() -> "Minimal 1 downward swipe recognized on "
                                    + view.getClass().getSimpleName());
                            closeBar();
                        }
                        return true;

                    case MotionEvent.ACTION_UP:
                        if (!tracking) return false;
                        tracking = false;
                        if (closeTriggered) return true;

                        final float draggedUp = downY - event.getRawY();
                        final float draggedDown = event.getRawY() - downY;
                        final float draggedAcross = Math.abs(event.getRawX() - downX);
                        if (draggedUp > slop && draggedUp > draggedAcross * 1.10f) {
                            expandPlayer();
                        } else if (draggedDown > slop && draggedDown > draggedAcross * 1.10f) {
                            closeBar();
                        } else if (Math.abs(event.getRawX() - downX) < slop
                                && Math.abs(event.getRawY() - downY) < slop) {
                            // If the parent receives a touch that visually landed on a button,
                            // dispatch to that control instead of expanding the player.
                            View control = controlButtonAt(event.getRawX(), event.getRawY());
                            if (control != null) {
                                control.performClick();
                                return true;
                            }
                            // Do not replace the view's native click listener. Dispatch the
                            // expansion action directly only while this is the active bar surface.
                            expandPlayer();
                        }
                        return true;

                    case MotionEvent.ACTION_CANCEL:
                        boolean wasTracking = tracking;
                        tracking = false;
                        closeTriggered = false;
                        return wasTracking;

                    default:
                        return tracking;
                }
            }
        });
    }

    /**
     * The video is a separate touch target from the legacy control row. Install the
     * same Minimal 1 gesture handler on the player container and its non-clickable
     * descendants so a swipe beginning on the video surface is not lost.
     */
    private static void installPlayerSurfaceGestures(View view) {
        if (view == null) return;
        setPlayerSurfaceGestures(view);
    }

    /**
     * Watches only the player root while the custom portrait bar is actually minimized.
     * It deliberately does not setClickable(), replace the native click listener, or recurse
     * into descendants; native playback controls and their own touch targets keep precedence.
     */
    @SuppressLint("ClickableViewAccessibility")
    private static void setPlayerSurfaceGestures(View target) {
        final int slop = Dim.dp20;

        target.setOnTouchListener(new View.OnTouchListener() {
            float downX;
            float downY;
            boolean tracking;
            boolean closeTriggered;

            @Override
            public boolean onTouch(View view, MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        if (!shouldUseMinimalBar() || (!inBarMode()
                                && PlayerType.getCurrent() != PlayerType.WATCH_WHILE_MINIMIZED)) {
                            tracking = false;
                            return false;
                        }
                        downX = event.getRawX();
                        downY = event.getRawY();
                        tracking = true;
                        closeTriggered = false;
                        keepTouchFromParent(view);
                        return true;

                    case MotionEvent.ACTION_MOVE:
                        if (!tracking) return false;
                        final float movedDown = event.getRawY() - downY;
                        final float movedAcross = Math.abs(event.getRawX() - downX);
                        if (!closeTriggered && movedDown > slop && movedDown > movedAcross * 1.10f) {
                            closeTriggered = true;
                            closeBar();
                        }
                        return true;

                    case MotionEvent.ACTION_UP:
                        if (!tracking) return false;
                        tracking = false;
                        if (closeTriggered) return true;

                        final float draggedUp = downY - event.getRawY();
                        final float draggedDown = event.getRawY() - downY;
                        final float draggedAcross = Math.abs(event.getRawX() - downX);
                        if (draggedUp > slop && draggedUp > draggedAcross * 1.10f) {
                            expandPlayer();
                        } else if (draggedDown > slop && draggedDown > draggedAcross * 1.10f) {
                            closeBar();
                        } else if (Math.abs(event.getRawX() - downX) < slop
                                && Math.abs(event.getRawY() - downY) < slop) {
                            expandPlayer();
                        }
                        return true;

                    case MotionEvent.ACTION_CANCEL:
                        boolean wasTracking = tracking;
                        tracking = false;
                        closeTriggered = false;
                        return wasTracking;

                    default:
                        return tracking;
                }
            }
        });
    }

    /**
     * Called before MainActivity dispatches a touch into its child hierarchy.
     * Exclude the collapsed Minimal 1 video and controls surfaces from global
     * full-screen vertical next/previous recognition.
     */
    public static boolean isPointInsideMinimalMiniplayer(float rawX, float rawY) {
        if (!shouldUseMinimalBar() || (!inBarMode()
                && PlayerType.getCurrent() != PlayerType.WATCH_WHILE_MINIMIZED)) {
            return false;
        }

        ViewGroup controls = controlsRef.get();
        View player = watchPlayerRef.get();
        if (player == null) player = findInWindow("watch_player");

        return containsScreenPoint(player, rawX, rawY)
                || containsScreenPoint(controls, rawX, rawY)
                || containsScreenPoint(barContainerRef.get(), rawX, rawY);
    }

    private static boolean containsScreenPoint(View view, float rawX, float rawY) {
        if (view == null || !view.isShown() || view.getWidth() <= 0 || view.getHeight() <= 0) {
            return false;
        }

        view.getLocationOnScreen(windowLocation);
        return rawX >= windowLocation[0] && rawX < windowLocation[0] + view.getWidth()
                && rawY >= windowLocation[1] && rawY < windowLocation[1] + view.getHeight();
    }

    /**
     * The close button hides the miniplayer outright, so the bar sees itself out first.
     */
    private static void closeBar() {
        Logger.printDebug(() -> "Minimal 1 closeBar invoked; barShapeApplied="
                + barShapeApplied + ", boundsControllerAvailable=" + (boundsControllerRef.get() != null));
        if (!barShapeApplied || boundsControllerRef.get() == null) {
            dismissMiniplayerAndStopAudio();
            return;
        }

        cancelMorph();
        morphFrom.set(currentBounds);
        morphTo.set(currentBounds);
        // Move fully below the display before asking YouTube to close the miniplayer.
        // Moving by only one bar height can leave the bar trapped behind the navigation bar.
        morphTo.offset(0, Dim.SCREEN_HEIGHT - currentBounds.top);

        runMorph(false, MinimalMiniplayerPatch::dismissMiniplayerAndStopAudio);
    }

    /**
     * A visually dismissed bar must not leave its native player running off-screen.
     * The native close action is attempted first; if YouTube leaves the playback icon in the
     * playing state, its native pause action is invoked as a bounded fallback.
     */
    private static void dismissMiniplayerAndStopAudio() {
        captureModernOverlayButtons(controlsRef.get());
        boolean closeDispatched = clickModernButton(modernCloseButtonRef, "close");
        Logger.printDebug(() -> "Minimal 1 close action dispatched=" + closeDispatched);

        Utils.runOnMainThreadDelayed(() -> {
            if (isNativePlayerPlaying()) {
                captureModernOverlayButtons(controlsRef.get());
                boolean pauseDispatched = clickModernButton(modernActionButtonRef, "pause after close");
                Logger.printDebug(() -> "Minimal 1 close fallback pause dispatched=" + pauseDispatched);
            }
        }, closeDispatched ? 350 : 100);
    }

    private static boolean isNativePlayerPlaying() {
        View action = modernActionButtonRef.get();
        if (action != null && action.getContentDescription() != null && PAUSE_DESCRIPTION != 0) {
            String pauseDescription = Utils.getResourceString(PAUSE_DESCRIPTION);
            if (pauseDescription != null) {
                return pauseDescription.contentEquals(action.getContentDescription());
            }
        }
        return playing;
    }

    private static void expandPlayer() {
        if (clickModernButton(modernExpandButtonRef, "expand")) return;

        ViewGroup controls = controlsRef.get();
        if (controls != null && controls.getParent() instanceof View floatyBar) {
            floatyBar.performClick();
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    private static void holdTouch(View button) {
        final int slop = Dim.dp20;
        button.setOnTouchListener(new View.OnTouchListener() {
            float downX;
            float downY;
            boolean tracking;

            @Override
            public boolean onTouch(View view, MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        keepTouchFromParent(view);
                        downX = event.getX();
                        downY = event.getY();
                        tracking = true;
                        // Consume the complete button stream so the bar's expand gesture
                        // cannot also receive the same tap.
                        return true;
                    case MotionEvent.ACTION_MOVE:
                        return tracking;
                    case MotionEvent.ACTION_UP:
                        if (!tracking) return false;
                        tracking = false;
                        if (Math.abs(event.getX() - downX) < slop
                                && Math.abs(event.getY() - downY) < slop) {
                            view.performClick();
                        }
                        return true;
                    case MotionEvent.ACTION_CANCEL:
                        boolean wasTracking = tracking;
                        tracking = false;
                        return wasTracking;
                    default:
                        return tracking;
                }
            }
        });
    }

    /**
     * Otherwise the watch layout intercepts the gesture and acts on it as well.
     */
    private static void keepTouchFromParent(View view) {
        ViewParent parent = view.getParent();
        if (parent != null) {
            parent.requestDisallowInterceptTouchEvent(true);
        }
    }

    private static View controlButtonAt(float rawX, float rawY) {
        View playPause = playPauseRef.get();
        if (containsScreenPoint(playPause, rawX, rawY)) return playPause;

        View close = closeButtonRef.get();
        if (containsScreenPoint(close, rawX, rawY)) return close;

        return null;
    }

    private static boolean clickModernButton(WeakReference<View> buttonRef, String description) {
        if (buttonRef.get() == null) {
            captureModernOverlayButtons(controlsRef.get());
        }
        View button = buttonRef.get();
        if (button == null) {
            Logger.printDebug(() -> "No modern miniplayer button for: " + description);
            return false;
        }

        return button.performClick();
    }

    private static void installListeners() {
        if (listenersInstalled) return;
        listenersInstalled = true;

        PlayerType.getOnChange().addObserver((PlayerType type) -> {
            final boolean minimized = type == PlayerType.WATCH_WHILE_MINIMIZED;

            Utils.runOnMainThreadNowOrLater(() -> {
                final boolean minimalBar = minimized && shouldUseMinimalBar();
                Logger.printDebug(() -> "Minimal 1 PlayerType transition: type=" + type
                        + ", enabled=" + ENABLED + ", active=" + minimalBar);
                startTicking(minimalBar);

                if (minimalBar) {
                    captureModernOverlayButtons(controlsRef.get());
                    refreshContents();
                    applyBarShape();
                } else {
                    // Let YouTube's dismissal morph finish. Only unwind Minimal 1's view
                    // mutations when this extension actually owned the bar/clipping state;
                    // ordinary fullscreen/back transitions must not reset unrelated players.
                    final boolean keepDismissMorph =
                            type == PlayerType.WATCH_WHILE_SLIDING_MINIMIZED_DISMISSED
                                    && shouldUseMinimalBar();
                    final boolean minimalBarOwnsLayout = barShapeApplied || morphing
                            || !originalAncestorClipping.isEmpty();
                    if (keepDismissMorph) {
                        barShapeApplied = false;
                        View player = watchPlayerRef.get();
                        if (player != null) restorePlayerSurfacePosition(player);
                    } else if (minimalBarOwnsLayout) {
                        leaveMinimalBarMode();
                    } else {
                        cancelMorph();
                        View player = watchPlayerRef.get();
                        if (player != null) restorePlayerSurfacePosition(player);
                        showControls(false);
                    }
                }

                updateModernOverlayButtonVisibility();
                updateVideoClip();
            });
            return Unit.INSTANCE;
        });
    }

    private static void updateBar() {
        final boolean minimized = PlayerType.getCurrent() == PlayerType.WATCH_WHILE_MINIMIZED;
        final boolean minimalBar = minimized && shouldUseMinimalBar();

        // YouTube does not emit a PlayerType transition for a pure orientation change.
        // Rebuild the bar bounds from the newly measured app window instead of leaving the
        // previous portrait bounds and stock landscape controls in place.
        ViewGroup controls = controlsRef.get();
        if (minimalBar && controls != null) {
            prepareMinimalBarContainer(controls);
            installRootLayoutListener();
            refreshMinimalBarForWindow(controls.getRootView());
        } else {
            updateVideoClip();
        }
        startTicking(minimalBar);
        refreshContents();
        showControls(minimalBar);
        updateModernOverlayButtonVisibility();
        if (minimalBar && !morphing) {
            setContentAlpha(1f);
        }
    }

    /**
     * The playlist panel has several 21.39.525 layouts. The compact header uses
     * set_content_header/repeat/shuffle; the engagement-panel header uses privacy/save_playlist;
     * playlist rows use playlist_panel_video_item. Hide the outer YouTube
     * engagement_panel_wrapper, not just the inner engagement_panel content. The wrapper owns
     * the visible panel surface/background; hiding only the content leaves a black rectangle.
     * Only do this after a playlist-specific marker is found; unrelated engagement panels remain.
     */
    public static void hidePlaylistPanelIfNeeded(@Nullable View panelRoot) {
        hidePlaylistPanelIfNeeded(panelRoot, 0);
    }

    @Nullable
    private static View findPlaylistPanelContainer(@Nullable View panelRoot) {
        if (panelRoot == null) return null;

        // These are the actual 21.39.525 resource IDs exposed by the EngagementPanel layout.
        int appWrapperId = Utils.getResourceIdentifier(ResourceType.ID, "app_engagement_panel_wrapper");
        int appPanelId = Utils.getResourceIdentifier(ResourceType.ID, "app_engagement_panel");
        int engagementWrapperId = Utils.getResourceIdentifier(ResourceType.ID, "engagement_panel_wrapper");
        int engagementPanelId = Utils.getResourceIdentifier(ResourceType.ID, "engagement_panel");
        // The 21.39.525 fullscreen overlay owns a separate right-side host. Hiding only
        // engagement_panel_wrapper can leave this coordinator visible as a solid black pane.
        int fullscreenHolderId = Utils.getResourceIdentifier(
                ResourceType.ID, "fullscreen_engagement_panel_holder");

        View fullscreenHolder = null;
        View outerWrapper = null;
        View innerPanel = null;
        View current = panelRoot;
        int depth = 0;
        while (current != null && depth++ < 48) {
            int currentId = current.getId();
            if (fullscreenHolderId != 0 && currentId == fullscreenHolderId) {
                // Prefer the actual fullscreen coordinator over its inner content wrappers.
                fullscreenHolder = current;
            } else if ((appWrapperId != 0 && currentId == appWrapperId)
                    || (engagementWrapperId != 0 && currentId == engagementWrapperId)) {
                // Keep walking and replace this reference when a farther ancestor wrapper is
                // found. Both legacy app_engagement_panel_wrapper and NextGen
                // engagement_panel_wrapper are real 21.39.525 resources.
                outerWrapper = current;
            } else if ((appPanelId != 0 && currentId == appPanelId)
                    || (engagementPanelId != 0 && currentId == engagementPanelId)) {
                innerPanel = current;
            }

            ViewParent parent = current.getParent();
            current = parent instanceof View ? (View) parent : null;
        }
        return fullscreenHolder != null ? fullscreenHolder
                : outerWrapper != null ? outerWrapper : innerPanel;
    }

    private static boolean hidePlaylistPanelContainer(View panelRoot) {
        View container = findPlaylistPanelContainer(panelRoot);
        boolean hidden = false;
        if (container != null) {
            if (container.getVisibility() != View.GONE) {
                container.setVisibility(View.GONE);
            }
            hidden = true;
        }

        // The lower-panel container is a sibling of the returned content wrapper in
        // NextGenWatchLayout. Hiding only its scrim leaves the solid background surface visible.
        // These views are touched only after playlist-specific markers identify this panel.
        View root = panelRoot.getRootView();
        int lowerPanelId = Utils.getResourceIdentifier(ResourceType.ID, "engagement_panel_lower_view");
        View lowerPanel = lowerPanelId == 0 ? null : root.findViewById(lowerPanelId);
        if (lowerPanel != null && lowerPanel.getVisibility() != View.GONE) {
            lowerPanel.setVisibility(View.GONE);
            hidden = true;
        }

        int lowerScrimId = Utils.getResourceIdentifier(
                ResourceType.ID, "engagement_panel_lower_view_scrim");
        View lowerScrim = lowerScrimId == 0 ? null : root.findViewById(lowerScrimId);
        if (lowerScrim != null && lowerScrim.getVisibility() != View.GONE) {
            lowerScrim.setVisibility(View.GONE);
            hidden = true;
        }
        return hidden;
    }

    private static void hidePlaylistPanelIfNeeded(@Nullable View panelRoot, int attempt) {
        if (panelRoot == null) return;
        try {
            int repeatId = Utils.getResourceIdentifier(ResourceType.ID, "repeat");
            int shuffleId = Utils.getResourceIdentifier(ResourceType.ID, "shuffle");
            int headerId = Utils.getResourceIdentifier(ResourceType.ID, "set_content_header");
            int rowId = Utils.getResourceIdentifier(ResourceType.ID, "playlist_panel_video_item");
            int saveId = Utils.getResourceIdentifier(ResourceType.ID, "save_playlist");
            int privacyId = Utils.getResourceIdentifier(ResourceType.ID, "privacy");
            int dotsId = Utils.getResourceIdentifier(ResourceType.ID, "three_dots_menu");

            boolean hasRepeat = repeatId != 0 && panelRoot.findViewById(repeatId) != null;
            boolean hasShuffle = shuffleId != 0 && panelRoot.findViewById(shuffleId) != null;
            boolean hasHeader = headerId != 0 && panelRoot.findViewById(headerId) != null;
            boolean hasPlaylistRow = rowId != 0 && panelRoot.findViewById(rowId) != null;
            boolean hasSave = saveId != 0 && panelRoot.findViewById(saveId) != null;
            boolean hasPrivacy = privacyId != 0 && panelRoot.findViewById(privacyId) != null;
            boolean hasPlaylistMenu = dotsId != 0 && panelRoot.findViewById(dotsId) != null;

            boolean compactPlaylist = (hasHeader && (hasRepeat || hasShuffle))
                    || (hasRepeat && hasShuffle);
            boolean playlistEngagementPanel = hasSave && hasPrivacy && hasPlaylistMenu;
            boolean playlistVideoList = hasPlaylistRow;
            boolean isPlaylistPanel = compactPlaylist || playlistEngagementPanel || playlistVideoList;

            if (isPlaylistPanel) {
                panelRoot.setVisibility(View.GONE);
                boolean outerPanelHidden = hidePlaylistPanelContainer(panelRoot);
                Logger.printDebug(() -> "Playlist panel fully suppressed: compact="
                        + compactPlaylist + " header=" + playlistEngagementPanel
                        + " rows=" + playlistVideoList + " outerHost=" + outerPanelHidden);

                // YouTube can finish attaching or re-showing the outer engagement-panel host
                // after the content-return hook. Reapply briefly while this playlist view exists.
                if (attempt < 24) {
                    panelRoot.postDelayed(() -> hidePlaylistPanelIfNeeded(panelRoot, attempt + 1), 75L);
                }
                return;
            }

            // The first playlist row/header can be inflated asynchronously after this callback.
            if (attempt < 32 && panelRoot.getVisibility() == View.VISIBLE) {
                panelRoot.postDelayed(() -> hidePlaylistPanelIfNeeded(panelRoot, attempt + 1), 75L);
            }
        } catch (RuntimeException ex) {
            Logger.printDebug(() -> "Playlist panel inspection skipped: "
                    + ex.getClass().getSimpleName());
        }
    }

    /**
     * Every clipping ancestor can constrain the landscape bar or the video surface. Record the
     * original flags once per ViewGroup, disable clipping for the entire active Minimal 1 tree,
     * then restore each ancestor exactly when YouTube leaves the bar state.
     */
    private static void disableClippingForAncestors(View view) {
        View current = view;
        while (current != null) {
            if (current instanceof ViewGroup group) {
                if (!originalAncestorClipping.containsKey(group)) {
                    originalAncestorClipping.put(group, new AncestorClippingState(group));
                }
                group.setClipChildren(false);
                group.setClipToPadding(false);
                // A custom clip rectangle on an intermediate player container can still crop a
                // correctly positioned landscape bar after clipChildren has been disabled.
                group.setClipBounds(null);
            }
            ViewParent parent = current.getParent();
            current = parent instanceof View ? (View) parent : null;
        }
    }

    /**
     * In landscape the legacy RelativeLayout places the close/play controls directly against
     * the app-window end edge. Keep the complete 48dp button hit targets inside a safe inset.
     * Save the original end margin once per native view so rotation never accumulates offsets.
     */
    private static void updateLandscapeActionButtonInset() {
        View close = closeButtonRef.get();
        if (close == null) return;

        ViewGroup.LayoutParams rawParams = close.getLayoutParams();
        if (!(rawParams instanceof ViewGroup.MarginLayoutParams marginParams)) return;

        if (closeButtonInsetTargetRef.get() != close) {
            originalCloseButtonMarginEnd = marginParams.getMarginEnd();
            closeButtonInsetTargetRef = new WeakReference<>(close);
        }

        ViewGroup controls = controlsRef.get();
        View root = controls == null ? close.getRootView() : controls.getRootView();
        getSafeWindowBounds(root, safeWindowBounds);
        int rightSystemInset = root == null ? 0 : Math.max(0, root.getWidth() - safeWindowBounds.right);
        int targetMarginEnd = originalCloseButtonMarginEnd
                + (isLandscapeUi() ? rightSystemInset + Dim.dp8 : 0);
        if (marginParams.getMarginEnd() != targetMarginEnd) {
            marginParams.setMarginEnd(targetMarginEnd);
            close.setLayoutParams(marginParams);
            Logger.printDebug(() -> "Minimal 1 action-button trailing inset updated: marginEnd="
                    + targetMarginEnd + " landscape=" + isLandscapeUi());
        }
    }

    private static void prepareMinimalBarContainer(ViewGroup controls) {
        if (controls == null) return;

        updateLandscapeActionButtonInset();
        disableClippingForAncestors(controls);

        View player = watchPlayerRef.get();
        if (player == null) {
            player = Utils.getChildViewByResourceName(controls.getRootView(), "watch_player");
            if (player != null) watchPlayerRef = new WeakReference<>(player);
        }
        if (player != null) disableClippingForAncestors(player);
    }

    private static void restoreMinimalBarContainerClipping() {
        for (Map.Entry<ViewGroup, AncestorClippingState> entry : originalAncestorClipping.entrySet()) {
            ViewGroup group = entry.getKey();
            AncestorClippingState state = entry.getValue();
            if (group != null && state != null) {
                group.setClipChildren(state.clipChildren);
                group.setClipToPadding(state.clipToPadding);
                group.setClipBounds(state.clipBounds);
            }
        }
        originalAncestorClipping.clear();
    }

    /**
     * Observe the activity root, not the video child: a landscape rotation changes the root
     * dimensions while YouTube can leave the miniplayer state enum unchanged.
     */
    private static void installRootLayoutListener() {
        ViewGroup controls = controlsRef.get();
        View root = controls != null ? controls.getRootView() : null;
        if (root == null || rootLayoutRef.get() == root) return;

        View previousRoot = rootLayoutRef.get();
        if (previousRoot != null && rootLayoutListener != null) {
            previousRoot.removeOnLayoutChangeListener(rootLayoutListener);
        }
        rootLayoutRef = new WeakReference<>(root);
        rootLayoutWidth = root.getWidth();
        rootLayoutHeight = root.getHeight();
        rootLayoutListener = (view, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom) -> {
            int width = right - left;
            int height = bottom - top;
            if (width == rootLayoutWidth && height == rootLayoutHeight) return;
            rootLayoutWidth = width;
            rootLayoutHeight = height;
            if (!ENABLED || PlayerType.getCurrent() != PlayerType.WATCH_WHILE_MINIMIZED) return;
            Utils.runOnMainThreadNowOrLater(() -> refreshMinimalBarForWindow(view));
        };
        root.addOnLayoutChangeListener(rootLayoutListener);
    }

    private static void refreshMinimalBarForWindow(@Nullable View root) {
        if (refreshingWindowBounds) return;
        refreshingWindowBounds = true;
        try {
            if (!ENABLED || root == null || root.getWidth() <= 0 || root.getHeight() <= 0
                    || PlayerType.getCurrent() != PlayerType.WATCH_WHILE_MINIMIZED) return;
    
            ViewGroup controls = controlsRef.get();
            if (controls == null) return;
            prepareMinimalBarContainer(controls);
    
            // Bounds are root-local, but must exclude the system status/navigation bars.
            Rect appBounds = new Rect();
            getSafeWindowBounds(root, appBounds);
            if (appBounds.isEmpty()) return;
            lastBounds.set(appBounds);
            barBoundsFor(appBounds);
            barShapeApplied = true;
    
            MiniplayerBoundsController controller = boundsControllerRef.get();
            if (controller != null) {
                setBounds(controller, barBounds);
            } else {
                currentBounds.set(barBounds);
            }
            showControls(true);
            setContentAlpha(1f);
            updateModernOverlayButtonVisibility();
            updateVideoClip();
    
            View container = barContainerRef.get();
            Logger.printDebug(() -> "Minimal 1 window relayout: root=" + root.getWidth() + "x" + root.getHeight()
                    + " container=" + (container == null ? "null" : container.getWidth() + "x" + container.getHeight())
                    + " controls=" + controls.getWidth() + "x" + controls.getHeight()
                    + " bounds=" + currentBounds.width() + "x" + currentBounds.height());
        } catch (Exception ex) {
            Logger.printException(() -> "refreshMinimalBarForWindow failure", ex);
        } finally {
            refreshingWindowBounds = false;
        }
    }

    private static boolean isSkipAdShown() {
        View skipAd = skipAdRef.get();
        if (skipAd == null) {
            ViewGroup controls = controlsRef.get();
            if (controls == null) return false;

            skipAd = Utils.getChildViewByResourceName(
                    controls.getRootView(), "modern_miniplayer_skip_ad_button");
            if (skipAd == null) return false;

            skipAdRef = new WeakReference<>(skipAd);
        }

        return skipAd.isShown();
    }

    private static View navigationBar(ViewGroup controls) {
        View navigationBar = navigationBarRef.get();
        if (navigationBar != null) return navigationBar;

        if (controls == null) return null;

        navigationBar = Utils.getChildViewByResourceName(
                controls.getRootView(), "bottom_bar_container");
        if (navigationBar != null) {
            navigationBarRef = new WeakReference<>(navigationBar);
        }

        return navigationBar;
    }

    private static void startTicking(boolean start) {
        if (ticking == start) return;
        ticking = start;

        if (start) {
            tick();
        }
    }

    /**
     * Nothing announces a new video to the bar, so its contents are kept in step by polling.
     */
    private static void tick() {
        if (!ticking) return;

        captureModernOverlayButtons(controlsRef.get());
        updateModernOverlayButtonVisibility();
        updateText();
        updateVideoClip();

        Utils.runOnMainThreadDelayed(MinimalMiniplayerPatch::tick, TICK_MILLIS);
    }

    /**
     * Injection point.
     * <p>
     * Called by YouTube whenever it changes the miniplayer action button icon.
     */
    public static void setPlaybackIcon(int contentDescriptionId) {
        if (ENABLED) {
            setPlaying(contentDescriptionId == PAUSE_DESCRIPTION);
        }
    }

    private static void setPlaying(boolean isPlaying) {
        if (playing == isPlaying) return;

        playing = isPlaying;
        updatePlayPauseIcon(true);
    }

    /**
     * The video is drawn over the start of the bar, so the text begins after it.
     */
    private static void startAfterVideo(View view) {
        if (view == null) return;

        ViewGroup.LayoutParams params = view.getLayoutParams();
        if (params instanceof ViewGroup.MarginLayoutParams marginParams) {
            marginParams.setMarginStart(videoWidthFor(BAR_HEIGHT));
            view.setLayoutParams(marginParams);
        }
    }

    /**
     * The player view covers the whole bar, so it is clipped down to the video box. The box is
     * taken from the shape the player currently has.
     */
    private static void updateVideoClip() {
        View watchPlayer = watchPlayerRef.get();
        if (watchPlayer == null) {
            ViewGroup controls = controlsRef.get();
            if (controls == null) return;

            watchPlayer = Utils.getChildViewByResourceName(controls.getRootView(), "watch_player");
            if (watchPlayer == null) {
                Logger.printDebug(() -> "Could not find the player view");
                return;
            }
            watchPlayerRef = new WeakReference<>(watchPlayer);
        }

        final int height = currentBounds.height();
        final int videoWidth = videoWidthFor(height);

        // The Minimal bar is a full-width control row, but YouTube leaves watch_player at its
        // original 16:9 card position. Move the actual player surface into the thumbnail slot
        // before clipping; clipping alone leaves a second floating video rectangle above the bar.
        if (!shouldUseMinimalBar() || !inBarMode() || height <= 0
                || currentBounds.width() <= videoWidth || isSkipAdShown()) {
            restorePlayerSurfacePosition(watchPlayer);
            watchPlayer.setClipBounds(null);
            return;
        }

        alignPlayerSurfaceToBar(watchPlayer);
        final int width = currentBounds.width();
        clipBounds.set(0, 0, videoWidth, height);
        if (Utils.isRightToLeftLocale()) {
            clipBounds.offset(width - videoWidth, 0);
        }

        watchPlayer.setClipBounds(clipBounds);
        ViewGroup controls = controlsRef.get();
        if (controls != null) controls.bringToFront();
    }

    private static void alignPlayerSurfaceToBar(View player) {
        if (positionedPlayerRef.get() != player) {
            positionedPlayerRef = new WeakReference<>(player);
            originalPlayerTranslationX = player.getTranslationX();
            originalPlayerTranslationY = player.getTranslationY();
        }

        // Start from the layout-owned transform on every pass so a rotation or a bounds update
        // cannot accumulate offsets.
        player.setTranslationX(originalPlayerTranslationX);
        player.setTranslationY(originalPlayerTranslationY);
        player.getLocationInWindow(windowLocation);
        ViewGroup controls = controlsRef.get();
        View root = controls == null ? player.getRootView() : controls.getRootView();
        if (root != null) root.getLocationInWindow(rootWindowLocation);

        // currentBounds is root-local; player.getLocationInWindow is window-local.
        final float dx = rootWindowLocation[0] + currentBounds.left - windowLocation[0];
        final float dy = rootWindowLocation[1] + currentBounds.top - windowLocation[1];
        player.setTranslationX(originalPlayerTranslationX + dx);
        player.setTranslationY(originalPlayerTranslationY + dy);

        final int offsetX = Math.round(dx);
        final int offsetY = Math.round(dy);
        if (offsetX != lastPlayerOffsetX || offsetY != lastPlayerOffsetY) {
            lastPlayerOffsetX = offsetX;
            lastPlayerOffsetY = offsetY;
            Logger.printDebug(() -> "Minimal 1 player surface aligned to bar: offset="
                    + offsetX + "," + offsetY
                    + " bounds=" + currentBounds.width() + "x" + currentBounds.height());
        }
    }

    private static void restorePlayerSurfacePosition(View player) {
        if (positionedPlayerRef.get() == player) {
            player.setTranslationX(originalPlayerTranslationX);
            player.setTranslationY(originalPlayerTranslationY);
        }
    }

    private static void showControls(boolean show) {
        ViewGroup controls = controlsRef.get();
        if (controls == null) return;
        if (show) prepareMinimalBarContainer(controls);

        // Restore the legacy layout as the actual Minimal 1 bar container.
        // Its play/close buttons are wired to YouTube's native modern actions above.
        controls.setVisibility(show ? View.VISIBLE : View.GONE);
    }

    private static void refreshContents() {
        updateText();
        updatePlayPauseIcon(false);
    }

    private static void updateText() {
        setText(titleRef.get(), VideoInformation.getVideoTitle());

        TextView subtitle = subtitleRef.get();
        if (setText(subtitle, VideoInformation.getChannelName())) {
            subtitle.setVisibility(View.VISIBLE);
        }
    }

    private static boolean setText(TextView view, String text) {
        if (view == null) return false;

        if (!text.contentEquals(view.getText())) {
            view.setText(text);
        }

        return true;
    }

    /**
     * @param morph Whether the state changed while the bar was up, which is the only time
     *              animating the icon makes sense.
     */
    private static void updatePlayPauseIcon(boolean morph) {
        ImageView playPause = playPauseRef.get();
        if (playPause == null) return;

        if (morph && startIconMorph(playPause)) return;

        if (playing) {
            setIcon(playPause, "yt_fill_experimental_pause_vd_theme_24",
                    "yt_fill_pause_vd_theme_24");
        } else {
            setIcon(playPause, "yt_fill_experimental_play_vd_theme_24",
                    "yt_fill_play_arrow_vd_theme_24");
        }
    }

    /**
     * The touch feedback YouTube puts on these buttons is rectangular, which a round button
     * cannot use, so the background is replaced rather than kept.
     */
    private static void styleButton(View button) {
        GradientDrawable circle = new GradientDrawable();
        circle.setShape(GradientDrawable.OVAL);
        // Follows the theme, so a custom app color carries into the bar.
        circle.setColor(Color.argb(235, 40, 40, 40));

        // 48dp is the touch target, 40dp the button, which also keeps the circles apart.
        Drawable inset = new InsetDrawable(circle, Dim.dp4);
        Drawable ripple = new InsetDrawable(new ShapeDrawable(new OvalShape()), Dim.dp4);

        final int foreground = Color.WHITE;
        RippleDrawable background = new RippleDrawable(
                ColorStateList.valueOf(Color.argb(60, Color.red(foreground),
                        Color.green(foreground), Color.blue(foreground))),
                inset,
                ripple);
        // Layers nest their padding, which would inset the mask a second time and draw the
        // ripple smaller than the circle it belongs to.
        background.setPaddingMode(LayerDrawable.PADDING_MODE_STACK);

        button.setBackground(background);

    }

    /**
     * The app ships the drawable its own player uses to morph between the two icons.
     */
    private static boolean startIconMorph(ImageView view) {
        final String name = playing
                ? "player_play_pause_vector_transition"
                : "player_pause_play_vector_transition";

        Drawable drawable = getDrawable(view, name + "_delhi");
        if (drawable == null) {
            drawable = getDrawable(view, name);
        }

        if (!(drawable instanceof AnimatedVectorDrawable morph)) return false;

        view.setImageDrawable(morph);
        morph.start();

        return true;
    }

    /**
     * The bar layout still points at the thin icon set, so the bold one is used when the app has it.
     */
    private static void setIcon(ImageView view, String boldName, String legacyName) {
        Drawable drawable = getDrawable(view, boldName);
        if (drawable == null) {
            drawable = getDrawable(view, legacyName);
        }

        if (drawable != null) {
            view.setImageDrawable(drawable);
        }
    }

    @Nullable
    private static Drawable getDrawable(View view, String name) {
        int identifier = Utils.getResourceIdentifier(ResourceType.DRAWABLE, name);
        if (identifier == 0) return null;
        return view.getContext().getDrawable(identifier);
    }
}
