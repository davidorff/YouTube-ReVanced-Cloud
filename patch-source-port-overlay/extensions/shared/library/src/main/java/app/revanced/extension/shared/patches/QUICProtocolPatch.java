package app.revanced.extension.shared.patches;

import app.revanced.extension.shared.settings.BaseSettings;

/**
 * Injection point for Cronet Builder.enableQuic(boolean).
 */
@SuppressWarnings("unused")
public final class QUICProtocolPatch {
    private QUICProtocolPatch() {
    }

    /**
     * Preserves the original flag unless the user explicitly disables QUIC.
     */
    public static boolean disableQUIC(boolean originallyEnabled) {
        return originallyEnabled && !BaseSettings.DISABLE_QUIC_PROTOCOL.get();
    }
}
