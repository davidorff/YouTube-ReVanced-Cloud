package app.revanced.extension.youtube.swipecontrols;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewConfiguration;

import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;


import app.revanced.extension.shared.Logger;
import app.revanced.extension.youtube.patches.MinimalMiniplayerPatch;
import app.revanced.extension.youtube.settings.Settings;

/**
 * Target-version vertical video navigation for YouTube 21.39.525.
 *
 * Navigation is routed through the same Larbi callback list used by the
 * stock player's next/previous controls. No guessed resource IDs or
 * MediaSession/global media-key shortcuts are used.
 */
public final class VerticalVideoSwipeController {
    private static final int IDLE = 0;
    private static final int TRACKING = 1;
    private static final int DRAGGING = 2;
    private static final int IGNORED = 3;

    private static final int NAVIGATE_PREVIOUS = -1;
    private static final int NAVIGATE_NEXT = 1;

    private static final Handler MAIN_HANDLER = new Handler(Looper.getMainLooper());
    private static final float VERTICAL_DIRECTION_RATIO = 1.05f;
    private static final float COMMIT_DISTANCE_FRACTION = 0.18f;
    private static final float MIN_COMMIT_DISTANCE_DP = 80f;
    private static final float MIN_FLING_DISTANCE_DP = 44f;
    private static final float MIN_FLING_VELOCITY_DP_PER_SECOND = 1450f;
    private static final long SETTLE_DURATION_MS = 170L;
    private static final long NAVIGATION_SETTLE_DELAY_MS = 420L;
    private static final long NAVIGATION_SETTLE_DURATION_MS = 200L;

    private static WeakReference<Activity> activeActivity = new WeakReference<>(null);
    private static WeakReference<View> activePage = new WeakReference<>(null);
    private static WeakReference<Object> navigationCallbacks = new WeakReference<>(null);

    private static int gestureState = IDLE;
    private static MotionEvent downEvent;
    private static float downRawX;
    private static float downRawY;
    private static long downEventTime;
    private static boolean downstreamCancelled;

    private static boolean videoChangePending;
    private static int pendingNavigationDirection;
    private static Runnable navigationSettle;

    private VerticalVideoSwipeController() {
    }

    /**
     * The target's Locf constructor receives the exact Loby object that owns
     * the stock player navigation callback list. The list is populated by
     * the player controls after construction, so it is read at gesture commit.
     */
    public static void registerNavigationCallbacks(Object callbacks) {
        if (callbacks != null) {
            navigationCallbacks = new WeakReference<>(callbacks);
        }
    }

    /**
     * Called by the target-specific MainActivity.dispatchTouchEvent hook.
     *
     * @return true only after a vertical page swipe has been recognized and
     *         the remaining touch stream must be withheld from YouTube.
     */
    public static boolean dispatchTouchEvent(Activity activity, MotionEvent event) {
        if (activity == null || event == null) {
            return false;
        }

        try {
            if (videoChangePending) {
                return true;
            }

            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    return onDown(activity, event);

                case MotionEvent.ACTION_MOVE:
                    return onMove(activity, event);

                case MotionEvent.ACTION_UP:
                    return onUp(activity, event);

                case MotionEvent.ACTION_CANCEL:
                    return onCancel();

                case MotionEvent.ACTION_POINTER_DOWN:
                case MotionEvent.ACTION_POINTER_UP:
                    return onAdditionalPointer();

                default:
                    return gestureState == DRAGGING;
            }
        } catch (Exception ex) {
            Logger.printException(() -> "Vertical video swipe dispatch failure", ex);
            if (gestureState == DRAGGING) {
                restorePage(activePage.get());
                resetGesture();
                return true;
            }
            resetGesture();
            return false;
        }
    }

    /**
     * Preserves the original MotionEvent register without borrowing a local
     * register in MainActivity.dispatchTouchEvent.
     *
     * @return the same event when YouTube should continue dispatching, or null
     *         when a vertical video swipe has consumed the event stream.
     */
    public static MotionEvent dispatchTouchEventOrContinue(Activity activity, MotionEvent event) {
        if (event == null) {
            return null;
        }
        return dispatchTouchEvent(activity, event) ? null : event;
    }

    private static boolean onDown(Activity activity, MotionEvent event) {
        resetGesture();

        if (!Settings.SWIPE_CHANGE_VIDEO_VERTICAL.get()) {
            return false;
        }

        if (MinimalMiniplayerPatch.isPointInsideMinimalMiniplayer(event.getRawX(), event.getRawY())) {
            Logger.printDebug(() -> "Vertical video swipe passed through: touch belongs to Minimal 1 miniplayer");
            return false;
        }

        Logger.printDebug(() -> "Vertical video swipe ACTION_DOWN reached MainActivity dispatch: activity="
                + activity.getClass().getName() + ", raw="
                + (int) event.getRawX() + "," + (int) event.getRawY());

        View page = findView(activity, "next_gen_watch_layout_no_player_fragment_container");
        View player = findView(activity, "watch_player");

        if (!isUsableView(page) || !isUsableView(player)) {
            Logger.printDebug(() -> "Vertical video swipe DOWN ignored: page/player view unavailable"
                    + ", page=" + describeView(page) + ", player=" + describeView(player));
            return false;
        }

        // The watch page can place comments / information in a side panel beside
        // the landscape fullscreen player. Those panels own their vertical scroll
        // stream and must never be claimed by page-navigation swipe handling.
        View scrollPanel = findScrollablePanelAtPoint(
                page, page, player, event.getRawX(), event.getRawY());
        if (scrollPanel != null) {
            Logger.printDebug(() -> "Vertical video swipe DOWN passed through to independent panel scrolling: "
                    + describeView(scrollPanel));
            return false;
        }

        float[] playerPoint = getPointInView(player, event);
        if (playerPoint == null) {
            Logger.printDebug(() -> "Vertical video swipe DOWN ignored: touch outside full-screen player bounds");
            return false;
        }

        // Match the full-screen ReVanced gesture area: every point inside the
        // fullscreen player is eligible, including both side edges and top/bottom.
        // Do not reserve the outer zones or create artificial dead zones here.
        // Keep the original stream intact for taps and only cancel/consume it
        // after onMove confirms an intentional vertical drag.

        activeActivity = new WeakReference<>(activity);
        activePage = new WeakReference<>(page);
        downEvent = MotionEvent.obtain(event);
        downRawX = event.getRawX();
        downRawY = event.getRawY();
        downEventTime = event.getEventTime();
        gestureState = TRACKING;
        downstreamCancelled = false;
        Logger.printDebug(() -> "Vertical video swipe tracking started across full player bounds: player="
                + describeView(player)
                + ", page=" + describeView(page)
                + ", local=" + (int) playerPoint[0] + "," + (int) playerPoint[1]);
        return false;
    }

    private static boolean onMove(Activity activity, MotionEvent event) {
        if (gestureState == IDLE || gestureState == IGNORED) {
            return false;
        }

        if (event.getPointerCount() != 1) {
            if (gestureState == DRAGGING) {
                restorePage(activePage.get());
                resetGesture();
                return true;
            }
            resetGesture();
            return false;
        }

        float deltaX = event.getRawX() - downRawX;
        float deltaY = event.getRawY() - downRawY;

        if (gestureState == TRACKING) {
            Activity currentActivity = activeActivity.get();
            View page = activePage.get();
            if (currentActivity != activity || !isUsableView(page)) {
                resetGesture();
                return false;
            }

            float density = density(activity);
            float touchSlop = ViewConfiguration.get(activity).getScaledTouchSlop();

            // Claim a clearly vertical gesture before YouTube's own fullscreen-dismiss
            // detector gets enough MOVE events to commit. The old 18dp / 1.5x-slop
            // threshold allowed the native player gesture to win first.
            float captureDistance = Math.max(touchSlop * 0.55f, 4f * density);
            if (Math.max(Math.abs(deltaX), Math.abs(deltaY)) < captureDistance) {
                return false;
            }

            if (Math.abs(deltaX) > Math.abs(deltaY) * 1.10f) {
                gestureState = IGNORED;
                recycleDownEvent();
                return false;
            }

            if (Math.abs(deltaY) < Math.abs(deltaX) * VERTICAL_DIRECTION_RATIO) {
                return false;
            }

            gestureState = DRAGGING;
            Logger.printDebug(() -> "Vertical video swipe captured before native touch dispatch: dx="
                    + (int) deltaX + ", dy=" + (int) deltaY
                    + ", captureDistance=" + (int) captureDistance);
            cancelDownstreamOnce(activity);
        }

        if (gestureState == DRAGGING) {
            View page = activePage.get();
            if (!isUsableView(page)) {
                resetGesture();
                return true;
            }

            float maxOffset = Math.max(page.getHeight() * 0.82f, 1f);
            float translation = Math.max(-maxOffset, Math.min(maxOffset, deltaY));
            page.setTranslationY(translation);
            return true;
        }

        return false;
    }

    private static boolean onUp(Activity activity, MotionEvent event) {
        if (gestureState != DRAGGING) {
            resetGesture();
            return false;
        }

        View page = activePage.get();
        if (!isUsableView(page)) {
            resetGesture();
            return true;
        }

        float deltaY = event.getRawY() - downRawY;
        long elapsed = Math.max(1L, event.getEventTime() - downEventTime);
        float velocityDpPerSecond = (deltaY * 1000f / elapsed) / density(activity);

        float commitDistance = Math.max(
                page.getHeight() * COMMIT_DISTANCE_FRACTION,
                MIN_COMMIT_DISTANCE_DP * density(activity)
        );
        boolean distanceCommit = Math.abs(deltaY) >= commitDistance;
        boolean flingCommit = Math.abs(velocityDpPerSecond) >= MIN_FLING_VELOCITY_DP_PER_SECOND
                && Math.abs(deltaY) >= MIN_FLING_DISTANCE_DP * density(activity);

        if (!distanceCommit && !flingCommit) {
            restorePage(page);
            resetGesture();
            return true;
        }

        int direction = deltaY < 0f ? NAVIGATE_NEXT : NAVIGATE_PREVIOUS;
        Logger.printDebug(() -> "Vertical video swipe committed: "
                + (direction == NAVIGATE_NEXT ? "NEXT" : "PREVIOUS"));
        if (navigationCallbacks.get() == null) {
            Logger.printDebug(() -> "Vertical swipe navigation callback owner is unavailable");
            restorePage(page);
            resetGesture();
            return true;
        }

        pendingNavigationDirection = direction;
        videoChangePending = true;

        final View pageToAnimate = page;
        final float target = direction == NAVIGATE_NEXT
                ? -Math.max(page.getHeight(), 1)
                : Math.max(page.getHeight(), 1);

        resetGesture();

        pageToAnimate.animate().cancel();
        pageToAnimate.animate()
                .translationY(target)
                .setDuration(SETTLE_DURATION_MS)
                .withEndAction(() -> invokeQueueNavigation(pageToAnimate))
                .start();

        return true;
    }

    private static void invokeQueueNavigation(View page) {
        if (!videoChangePending) {
            return;
        }

        int direction = pendingNavigationDirection;
        boolean invoked = invokeStockNavigationCallbacks(direction);

        if (!invoked) {
            Logger.printDebug(() -> "Vertical swipe stock navigation callbacks were unavailable");
            restorePendingPage(page);
            return;
        }

        scheduleNavigationSettle(page);
    }

    /**
     * Mirrors the stock next/previous click listeners:
     * obtain Loby.d and call aqzt.kj(), then iterate Loby.e and invoke
     * Larbi.iL() for NEXT or Larbi.iM() for PREVIOUS.
     */
    private static boolean invokeStockNavigationCallbacks(int direction) {
        Object owner = navigationCallbacks.get();
        if (owner == null) {
            return false;
        }

        try {
            Object optionalAction = readPublicField(owner, "d");
            if (optionalAction != null) {
                Class<?> optionalActionType = Class.forName("aqzt");
                Method beforeNavigation = optionalActionType.getMethod("kj");
                beforeNavigation.invoke(optionalAction);
            }

            Object callbackObject = readPublicField(owner, "e");
            if (!(callbackObject instanceof List)) {
                Logger.printDebug(() -> "Stock navigation callback list has an unexpected type");
                return false;
            }

            List<?> snapshot = new ArrayList<>((List<?>) callbackObject);
            if (snapshot.isEmpty()) {
                Logger.printDebug(() -> "Stock navigation callback list is empty");
                return false;
            }

            Class<?> callbackType = Class.forName("arbi");
            Method navigationMethod = callbackType.getMethod(
                    direction == NAVIGATE_NEXT ? "iL" : "iM"
            );

            int successfulCalls = 0;
            for (Object callback : snapshot) {
                if (callback == null) {
                    continue;
                }
                try {
                    navigationMethod.invoke(callback);
                    successfulCalls++;
                } catch (Exception ex) {
                    Logger.printException(() -> "Stock navigation callback invocation failed", ex);
                }
            }
            return successfulCalls > 0;
        } catch (Exception ex) {
            Logger.printException(() -> "Could not resolve stock next/previous callback path", ex);
            return false;
        }
    }

    private static Object readPublicField(Object owner, String fieldName) throws Exception {
        Field field = owner.getClass().getField(fieldName);
        return field.get(owner);
    }

    private static boolean onCancel() {
        if (gestureState == DRAGGING) {
            restorePage(activePage.get());
            resetGesture();
            return true;
        }

        resetGesture();
        return false;
    }

    private static boolean onAdditionalPointer() {
        if (gestureState == DRAGGING) {
            restorePage(activePage.get());
            resetGesture();
            return true;
        }

        resetGesture();
        return false;
    }

    private static void cancelDownstreamOnce(Activity activity) {
        if (downstreamCancelled || downEvent == null || activity.getWindow() == null) {
            return;
        }

        MotionEvent cancel = MotionEvent.obtain(downEvent);
        cancel.setAction(MotionEvent.ACTION_CANCEL);
        try {
            // MainActivity inherits SwipeControlsHostActivity. Cancel its gesture
            // detector as well as the YouTube view tree; decor-only dispatch leaves
            // the ReVanced host gesture state alive.
            try {
                Method cancelHostGestures = activity.getClass().getMethod(
                        "cancelTouchGestures", MotionEvent.class);
                cancelHostGestures.invoke(activity, cancel);
                Logger.printDebug(() -> "Vertical video swipe cancelled SwipeControlsHostActivity and player views");
            } catch (NoSuchMethodException ex) {
                Logger.printDebug(() -> "SwipeControlsHostActivity cancel API missing; using decor fallback");
                activity.getWindow().getDecorView().dispatchTouchEvent(cancel);
            } catch (Exception ex) {
                Logger.printException(() -> "SwipeControlsHostActivity cancel API failed; using decor fallback", ex);
                activity.getWindow().getDecorView().dispatchTouchEvent(cancel);
            }
            downstreamCancelled = true;
        } finally {
            cancel.recycle();
        }
    }

    private static void scheduleNavigationSettle(View page) {
        cancelNavigationSettle();
        navigationSettle = () -> {
            if (!videoChangePending) {
                return;
            }

            Activity activity = activeActivity.get();
            View currentPage = activity == null ? null : findView(
                    activity, "next_gen_watch_layout_no_player_fragment_container");
            View pageToSettle = isUsableView(currentPage) ? currentPage : page;
            if (pageToSettle == null) {
                clearPendingNavigation();
                return;
            }

            pageToSettle.animate().cancel();
            pageToSettle.animate()
                    .translationY(0f)
                    .setDuration(NAVIGATION_SETTLE_DURATION_MS)
                    .withEndAction(VerticalVideoSwipeController::clearPendingNavigation)
                    .start();
        };
        MAIN_HANDLER.postDelayed(navigationSettle, NAVIGATION_SETTLE_DELAY_MS);
    }

    private static void restorePendingPage(View page) {
        if (page != null) {
            restorePage(page);
        }
        clearPendingNavigation();
    }

    private static void clearPendingNavigation() {
        cancelNavigationSettle();
        videoChangePending = false;
        pendingNavigationDirection = 0;
    }

    private static void cancelNavigationSettle() {
        if (navigationSettle != null) {
            MAIN_HANDLER.removeCallbacks(navigationSettle);
            navigationSettle = null;
        }
    }

    private static void restorePage(View page) {
        if (page == null) {
            return;
        }

        page.animate().cancel();
        page.animate()
                .translationY(0f)
                .setDuration(160L)
                .start();
    }

    private static void resetGesture() {
        gestureState = IDLE;
        downstreamCancelled = false;
        recycleDownEvent();
    }

    private static void recycleDownEvent() {
        if (downEvent != null) {
            downEvent.recycle();
            downEvent = null;
        }
    }

    /**
     * Finds a scrollable child under the initial touch coordinate. The page and
     * player roots are traversal roots, not panel candidates: only a nested
     * scroll container that actually owns the touched region is protected.
     *
     * Traversal is deepest-first and follows Android's front-to-back child order
     * so a RecyclerView / ScrollView inside the landscape comments or details
     * panel is detected even when the pointer begins on one of its child rows.
     */
    private static View findScrollablePanelAtPoint(
            View current, View pageRoot, View playerRoot, float rawX, float rawY) {
        if (!isUsableView(current) || !isPointInsideView(current, rawX, rawY)) {
            return null;
        }

        if (current instanceof ViewGroup) {
            ViewGroup group = (ViewGroup) current;
            for (int index = group.getChildCount() - 1; index >= 0; index--) {
                View child = group.getChildAt(index);
                View match = findScrollablePanelAtPoint(child, pageRoot, playerRoot, rawX, rawY);
                if (match != null) {
                    return match;
                }
            }
        }

        if (current != pageRoot && current != playerRoot && isVerticalScrollableContainer(current)) {
            return current;
        }
        return null;
    }

    private static boolean isVerticalScrollableContainer(View view) {
        String className = view.getClass().getName();
        String simpleName = view.getClass().getSimpleName();
        boolean knownContainer = className.contains("RecyclerView")
                || className.contains("NestedScrollView")
                || className.contains("ScrollView")
                || className.contains("AbsListView")
                || className.contains("ListView")
                || className.contains("WebView")
                || className.contains("ViewPager2")
                || className.contains("ViewPager")
                || simpleName.equals("RecyclerView")
                || simpleName.equals("NestedScrollView")
                || simpleName.equals("ScrollView")
                || simpleName.equals("ListView");

        return knownContainer
                || view.isNestedScrollingEnabled()
                || view.canScrollVertically(-1)
                || view.canScrollVertically(1);
    }

    private static boolean isPointInsideView(View view, float rawX, float rawY) {
        int[] location = new int[2];
        view.getLocationOnScreen(location);
        float localX = rawX - location[0];
        float localY = rawY - location[1];
        return localX >= 0f && localY >= 0f
                && localX < view.getWidth() && localY < view.getHeight();
    }

    private static boolean isUsableView(View view) {
        return view != null
                && view.getVisibility() == View.VISIBLE
                && view.isShown()
                && view.getWidth() > 0
                && view.getHeight() > 0;
    }

    private static String describeView(View view) {
        if (view == null) {
            return "null";
        }
        int[] location = new int[2];
        view.getLocationOnScreen(location);
        return view.getClass().getSimpleName()
                + "@" + location[0] + "," + location[1]
                + " " + view.getWidth() + "x" + view.getHeight()
                + " shown=" + view.isShown()
                + " visibility=" + view.getVisibility();
    }

    private static View findView(Activity activity, String resourceName) {
        int id = resourceId(activity, resourceName);
        return id == 0 ? null : activity.findViewById(id);
    }

    private static int resourceId(Activity activity, String resourceName) {
        return activity.getResources().getIdentifier(resourceName, "id", activity.getPackageName());
    }

    private static float[] getPointInView(View view, MotionEvent event) {
        int[] location = new int[2];
        view.getLocationOnScreen(location);
        float x = event.getRawX() - location[0];
        float y = event.getRawY() - location[1];

        if (x < 0f || y < 0f || x >= view.getWidth() || y >= view.getHeight()) {
            return null;
        }

        return new float[] { x, y };
    }

    private static float density(Activity activity) {
        return activity.getResources().getDisplayMetrics().density;
    }
}
