@file:Suppress("unused")

package app.revanced.patches.youtube.layout.miniplayer

import app.revanced.patcher.patch.BytecodePatchContext

/**
 * Minimal 1 delegates to YouTube's native Modern 4 miniplayer implementation.
 *
 * The legacy floaty_bar_controls reconstruction previously added a second,
 * custom black bar on top of the native translucent play/close controls and
 * intercepted the miniplayer touch stream. Keep this compatibility hook empty
 * so native layout, native controls, and native swipe-down dismissal remain
 * untouched.
 */
internal fun BytecodePatchContext.applyMinimalMiniplayerPatch() = Unit
