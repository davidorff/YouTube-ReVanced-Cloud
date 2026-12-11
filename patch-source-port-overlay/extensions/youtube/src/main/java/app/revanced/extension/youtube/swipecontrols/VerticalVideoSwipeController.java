package app.revanced.extension.youtube.swipecontrols;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewGroup;

import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;


import app.revanced.extension.shared.Logger;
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
    private static final float VERTICAL_DIRECTION_RATIO = 1.25f;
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

        View page = findView(activity, "next_gen_watch_layout_no_player_fragment_container");
        View player = findView(activity, "watch_player");

        if (!isUsableView(page) || !isUsableView(player)) {
            return false;
        }

        float[] playerPoint = getPointInView(player, event);
        if (playerPoint == null
                || !isInNavigationSwipeStrip(activity, player, playerPoint[0], playerPoint[1])) {
            return false;
        }

        if (isInteractiveViewAt(player, playerPoint[0], playerPoint[1])) {
            return false;
        }

        activeActivity = new WeakReference<>(activity);
        activePage = new WeakReference<>(page);
        downEvent = MotionEvent.obtain(event);
        downRawX = event.getRawX();
        downRawY = event.getRawY();
        downEventTime = event.getEventTime();
        gestureState = TRACKING;
        downstreamCancelled = false;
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
            float activationDistance = Math.max(touchSlop * 1.5f, 18f * density);

            if (Math.max(Math.abs(deltaX), Math.abs(deltaY)) < activationDistance) {
                return false;
            }

            if (Math.abs(deltaX) > Math.abs(deltaY) * 1.15f) {
                gestureState = IGNORED;
                recycleDownEvent();
                return false;
            }

            if (Math.abs(deltaY) < Math.abs(deltaX) * VERTICAL_DIRECTION_RATIO) {
                return false;
            }

            gestureState = DRAGGING;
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
            activity.getWindow().getDecorView().dispatchTouchEvent(cancel);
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

    private static boolean isUsableView(View view) {
        return view != null
                && view.getVisibility() == View.VISIBLE
                && view.isShown()
                && view.getWidth() > 0
                && view.getHeight() > 0;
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

    /**
     * Keep the existing left/right brightness and volume strips free for their
     * original controllers. Those controls use the outer 3/8 of the player width.
     */
    private static boolean isInNavigationSwipeStrip(
            Activity activity,
            View player,
            float localX,
            float localY
    ) {
        float density = density(activity);
        float edgeInset = 20f * density;
        float effectiveWidth = player.getWidth() - edgeInset;
        float topDeadZone = 40f * density;
        float bottomDeadZone = 80f * density;

        if (effectiveWidth <= 0f
                || localY < topDeadZone
                || localY > player.getHeight() - bottomDeadZone) {
            return false;
        }

        float brightnessEnd = edgeInset + (effectiveWidth * 3f / 8f);
        float volumeStart = edgeInset + (effectiveWidth * 5f / 8f);
        float safetyMargin = 8f * density;

        return localX >= brightnessEnd + safetyMargin
                && localX <= volumeStart - safetyMargin;
    }

    private static boolean isInteractiveViewAt(View view, float x, float y) {
        if (!(view instanceof ViewGroup)) {
            return view.isClickable() || view.isLongClickable();
        }

        ViewGroup group = (ViewGroup) view;
        for (int i = group.getChildCount() - 1; i >= 0; i--) {
            View child = group.getChildAt(i);
            if (child.getVisibility() != View.VISIBLE) {
                continue;
            }

            float left = child.getLeft() + child.getTranslationX();
            float top = child.getTop() + child.getTranslationY();
            float right = left + child.getWidth();
            float bottom = top + child.getHeight();

            if (x < left || x >= right || y < top || y >= bottom) {
                continue;
            }

            float childX = x - left + child.getScrollX();
            float childY = y - top + child.getScrollY();

            if (child instanceof ViewGroup && isInteractiveViewAt(child, childX, childY)) {
                return true;
            }

            if (child.isClickable() || child.isLongClickable()) {
                return true;
            }
        }

        return false;
    }

    private static float density(Activity activity) {
        return activity.getResources().getDisplayMetrics().density;
    }
}
