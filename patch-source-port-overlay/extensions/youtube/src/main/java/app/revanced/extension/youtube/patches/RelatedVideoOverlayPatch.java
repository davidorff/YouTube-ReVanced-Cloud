/*
 * Copyright 2026 Morphe.
 * Related-video overlay post-state hide for YouTube 21.39.525.
 */

package app.revanced.extension.youtube.patches;

import android.os.Handler;
import android.os.Looper;
import android.view.View;

import java.lang.reflect.Field;

import app.revanced.extension.shared.Logger;

/**
 * Defers the related-video RecyclerView hide until the controller's synchronous update returns.
 *
 * The target controller reuses p0 as an ObjectAnimator, and all suitable local DEX registers
 * are occupied. Passing the receiver to this helper avoids changing the original register state.
 */
@SuppressWarnings("unused")
public final class RelatedVideoOverlayPatch {
    private static final Handler MAIN_HANDLER = new Handler(Looper.getMainLooper());

    private RelatedVideoOverlayPatch() {
    }

    public static void hideAfterControllerStateUpdate(Object controller) {
        if (controller == null) {
            return;
        }

        MAIN_HANDLER.post(new HideRunnable(controller));
    }

    private static final class HideRunnable implements Runnable {
        private final Object controller;

        private HideRunnable(Object controller) {
            this.controller = controller;
        }

        @Override
        public void run() {
            try {
                Field relatedResultsField = controller.getClass().getDeclaredField("j");
                relatedResultsField.setAccessible(true);
                Object relatedResults = relatedResultsField.get(controller);
                if (relatedResults instanceof View) {
                    ((View) relatedResults).setVisibility(View.GONE);
                }
            } catch (Exception exception) {
                Logger.printException(() -> "Deferred related-video overlay hide failed", exception);
            }
        }
    }
}
