package app.revanced.extension.youtube.patches;

import android.os.SystemClock;

import app.revanced.extension.shared.StringRef;
import app.revanced.extension.shared.Utils;
import app.revanced.extension.youtube.settings.Settings;

/**
 * Independent ReVanced break reminders based on confirmed video timeline progress.
 *
 * Time is counted only when successive video-position samples advance at a rate
 * reasonably consistent with the active playback speed. Pauses, buffering,
 * seeks, and new-video discontinuities do not add elapsed time.
 *
 * The counter is session-local and resets when the app process is restarted.
 */
public final class BreakReminderPatch {
    private static final long MAX_SAMPLE_GAP_MS = 2500L;
    private static final double MIN_PROGRESS_RATIO = 0.70d;
    private static final double MAX_PROGRESS_RATIO = 1.35d;
    private static final int MIN_INTERVAL_MINUTES = 1;
    private static final int MAX_INTERVAL_MINUTES = 720;

    // All methods are called by the main-thread video-time hook.
    private static long previousVideoPositionMs = -1L;
    private static long previousSampleElapsedMs = -1L;
    private static long accumulatedPlaybackMs;

    private BreakReminderPatch() {
    }

    /**
     * Drops only the per-video sampling baseline. Accumulated viewing time is
     * retained when playback changes to another video.
     */
    public static void resetVideoSample() {
        previousVideoPositionMs = -1L;
        previousSampleElapsedMs = -1L;
    }

    /**
     * Receives the current video position approximately once per second.
     *
     * @param currentPlaybackTimeMs Current video position in milliseconds.
     * @param currentPlaybackSpeed Current playback speed.
     */
    public static void onVideoTimeChanged(long currentPlaybackTimeMs, float currentPlaybackSpeed) {
        if (!Settings.BREAK_REMINDER_ENABLED.get()) {
            resetVideoSample();
            accumulatedPlaybackMs = 0L;
            return;
        }

        final long now = SystemClock.elapsedRealtime();
        if (previousVideoPositionMs < 0L || previousSampleElapsedMs < 0L) {
            previousVideoPositionMs = currentPlaybackTimeMs;
            previousSampleElapsedMs = now;
            return;
        }

        final long elapsedMs = now - previousSampleElapsedMs;
        final long videoAdvanceMs = currentPlaybackTimeMs - previousVideoPositionMs;

        // Always move the baseline forward. Invalid intervals are discarded,
        // so a later normal sample cannot include a seek or stall.
        previousVideoPositionMs = currentPlaybackTimeMs;
        previousSampleElapsedMs = now;

        if (elapsedMs <= 0L || elapsedMs > MAX_SAMPLE_GAP_MS ||
                videoAdvanceMs <= 0L ||
                currentPlaybackSpeed <= 0.0f ||
                Float.isNaN(currentPlaybackSpeed) ||
                Float.isInfinite(currentPlaybackSpeed)) {
            return;
        }

        final double expectedAdvanceMs = elapsedMs * (double) currentPlaybackSpeed;
        if (expectedAdvanceMs <= 0.0d) {
            return;
        }

        final double progressRatio = videoAdvanceMs / expectedAdvanceMs;
        if (progressRatio < MIN_PROGRESS_RATIO || progressRatio > MAX_PROGRESS_RATIO) {
            return;
        }

        accumulatedPlaybackMs += elapsedMs;

        final int configuredMinutes = Settings.BREAK_REMINDER_INTERVAL_MINUTES.get();
        final int intervalMinutes = Math.max(
                MIN_INTERVAL_MINUTES,
                Math.min(MAX_INTERVAL_MINUTES, configuredMinutes)
        );
        final long intervalMs = intervalMinutes * 60_000L;

        if (accumulatedPlaybackMs >= intervalMs) {
            accumulatedPlaybackMs -= intervalMs;
            Utils.showToastLong(StringRef.str(
                    "revanced_break_reminder_toast",
                    intervalMinutes
            ));
            // Use the player's explicit pause API; never synthesize a button click or toggle.
            VideoInformation.pausePlayback();
        }
    }
}
