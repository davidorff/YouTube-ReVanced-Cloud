package app.revanced.patches.youtube.misc.settings

import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.shared.misc.settings.preference.NonInteractivePreference
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.settings.preference.NonInteractivePreference

/**
 * Adds Android Storage Access Framework JSON file backup and restore entries.
 * The existing clipboard/text ImportExportPreference remains registered by SettingsPatch.
 */
@Suppress("unused")
val settingsFileBackupPatch = bytecodePatch(
    name = "Settings file backup",
    description = "Adds JSON file backup and restore for ReVanced settings.",
) {
    dependsOn(
        settingsPatch,
        addResourcesPatch,
    )

    apply {
        addResources("youtube", "misc.settings.settingsFileBackupPatch")

        PreferenceScreen.MISC.addPreferences(
            NonInteractivePreference(
                key = "revanced_settings_export_file",
                titleKey = "revanced_settings_export_file_title",
                summaryKey = "revanced_settings_export_file_summary",
                selectable = true,
            ),
            NonInteractivePreference(
                key = "revanced_settings_import_file",
                titleKey = "revanced_settings_import_file_title",
                summaryKey = "revanced_settings_import_file_summary",
                selectable = true,
            ),
        )
    }
}
