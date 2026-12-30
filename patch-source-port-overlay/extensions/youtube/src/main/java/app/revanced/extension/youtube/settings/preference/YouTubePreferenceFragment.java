package app.revanced.extension.youtube.settings.preference;

import android.app.Activity;
import android.app.Dialog;
import android.content.Intent;
import android.net.Uri;
import android.preference.Preference;
import android.preference.PreferenceScreen;
import android.widget.Toolbar;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

import app.revanced.extension.shared.GmsCoreSupport;
import app.revanced.extension.shared.Logger;
import app.revanced.extension.shared.Utils;
import app.revanced.extension.shared.settings.BaseSettings;
import app.revanced.extension.shared.settings.Setting;
import app.revanced.extension.shared.settings.preference.AbstractPreferenceFragment;
import app.revanced.extension.shared.settings.preference.ToolbarPreferenceFragment;
import app.revanced.extension.youtube.settings.YouTubeActivityHook;

/**
 * Preference fragment for ReVanced settings.
 */
@SuppressWarnings("deprecation")
public class YouTubePreferenceFragment extends ToolbarPreferenceFragment {
    private static final int REQUEST_EXPORT_SETTINGS_FILE = 0x5251;
    private static final int REQUEST_IMPORT_SETTINGS_FILE = 0x5252;
    private static final int MAX_SETTINGS_FILE_BYTES = 2 * 1024 * 1024;

    /**
     * The main PreferenceScreen used to display the current set of preferences.
     */
    private PreferenceScreen preferenceScreen;

    /**
     * Initializes the preference fragment.
     */
    @Override
    protected void initialize() {
        super.initialize();

        try {
            preferenceScreen = getPreferenceScreen();
            Utils.sortPreferenceGroups(preferenceScreen);
            setPreferenceScreenToolbar(preferenceScreen);

            Preference exportFilePreference = findPreference("revanced_settings_export_file");
            if (exportFilePreference != null) {
                exportFilePreference.setOnPreferenceClickListener(preference -> {
                    launchSettingsFileExport();
                    return true;
                });
            }

            Preference importFilePreference = findPreference("revanced_settings_import_file");
            if (importFilePreference != null) {
                importFilePreference.setOnPreferenceClickListener(preference -> {
                    launchSettingsFileImport();
                    return true;
                });
            }

            // Clunky work around until preferences are custom classes that manage themselves.
            // Custom branding only works with non-root install. But the preferences must be
            // added during patched because of difficulties detecting during patching if it's
            // a root install. So instead the non-functional preferences are removed during
            // runtime if the app is mount (root) installation.
            if (GmsCoreSupport.isPackageNameOriginal()) {
                removePreferences(
                        BaseSettings.CUSTOM_BRANDING_ICON.key,
                        BaseSettings.CUSTOM_BRANDING_NAME.key);
            }
        } catch (Exception ex) {
            Logger.printException(() -> "initialize failure", ex);
        }
    }

    /**
     * Called when the fragment starts.
     */
    @Override
    public void onStart() {
        super.onStart();
        try {
            // Initialize search controller if needed.
            if (YouTubeActivityHook.searchViewController != null) {
                // Trigger search data collection after fragment is ready.
                YouTubeActivityHook.searchViewController.initializeSearchData();
            }
        } catch (Exception ex) {
            Logger.printException(() -> "onStart failure", ex);
        }
    }

    /**
     * Sets toolbar for all nested preference screens.
     */
    @Override
    protected void customizeToolbar(Toolbar toolbar) {
        YouTubeActivityHook.setToolbarLayoutParams(toolbar);
    }

    /**
     * Perform actions after toolbar setup.
     */
    @Override
    protected void onPostToolbarSetup(Toolbar toolbar, Dialog preferenceScreenDialog) {
        if (YouTubeActivityHook.searchViewController != null
                && YouTubeActivityHook.searchViewController.isSearchActive()) {
            toolbar.post(() -> YouTubeActivityHook.searchViewController.closeSearch());
        }
    }

    private void launchSettingsFileExport() {
        try {
            Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            intent.setType("application/json");
            intent.putExtra(Intent.EXTRA_TITLE, "ReVanced-settings-backup.json");
            startActivityForResult(intent, REQUEST_EXPORT_SETTINGS_FILE);
        } catch (Exception ex) {
            Logger.printException(() -> "Unable to launch settings file export", ex);
            Utils.showToastLong("Unable to open the file picker.");
        }
    }

    private void launchSettingsFileImport() {
        try {
            Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            intent.setType("application/json");
            startActivityForResult(intent, REQUEST_IMPORT_SETTINGS_FILE);
        } catch (Exception ex) {
            Logger.printException(() -> "Unable to launch settings file import", ex);
            Utils.showToastLong("Unable to open the file picker.");
        }
    }

    @Override
    public void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (resultCode != Activity.RESULT_OK || data == null || data.getData() == null) {
            return;
        }

        Uri uri = data.getData();
        if (requestCode == REQUEST_EXPORT_SETTINGS_FILE) {
            exportSettingsToUri(uri);
        } else if (requestCode == REQUEST_IMPORT_SETTINGS_FILE) {
            importSettingsFromUri(uri);
        }
    }

    private void exportSettingsToUri(Uri uri) {
        try {
            String settingsBody = Setting.exportToJson(getContext());
            String json = settingsBody.isEmpty() ? "{}" : "{" + settingsBody + "}";
            try (OutputStream output = getContext().getContentResolver().openOutputStream(uri, "wt")) {
                if (output == null) {
                    throw new IOException("ContentResolver returned no output stream.");
                }
                output.write(json.getBytes(StandardCharsets.UTF_8));
                output.flush();
            }
            Utils.showToastLong("ReVanced settings backup saved.");
        } catch (Exception ex) {
            Logger.printException(() -> "Settings file export failed", ex);
            Utils.showToastLong("Could not save the ReVanced settings file.");
        }
    }

    private void importSettingsFromUri(Uri uri) {
        try {
            String json = readSettingsFile(uri).trim();
            if (json.isEmpty()) {
                json = "{}";
            } else if (!json.startsWith("{")) {
                json = "{" + json + "}";
            }
            if (!json.endsWith("}")) {
                throw new IOException("Settings backup is not a complete JSON object.");
            }
            Setting.validateImportFromJSON(json);
            // importFromJSON intentionally accepts the compact body without outer braces.
            String settingsBody = json.substring(1, json.length() - 1);

            boolean restartRequired;
            AbstractPreferenceFragment.settingImportInProgress = true;
            try {
                restartRequired = Setting.importFromJSON(getContext(), settingsBody);
            } finally {
                AbstractPreferenceFragment.settingImportInProgress = false;
            }

            if (restartRequired) {
                AbstractPreferenceFragment.showRestartDialog(getContext());
            }
        } catch (Exception ex) {
            Logger.printException(() -> "Settings file import failed", ex);
            Utils.showToastLong("The settings file is invalid or could not be read. Existing settings were not changed.");
        }
    }

    private String readSettingsFile(Uri uri) throws IOException {
        try (InputStream input = getContext().getContentResolver().openInputStream(uri);
             ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            if (input == null) {
                throw new IOException("ContentResolver returned no input stream.");
            }

            byte[] buffer = new byte[8192];
            int total = 0;
            int read;
            while ((read = input.read(buffer)) != -1) {
                total += read;
                if (total > MAX_SETTINGS_FILE_BYTES) {
                    throw new IOException("Settings backup exceeds the 2 MiB limit.");
                }
                output.write(buffer, 0, read);
            }
            return new String(output.toByteArray(), StandardCharsets.UTF_8);
        }
    }

    /**
     * Returns the preference screen for external access by SearchViewController.
     */
    public PreferenceScreen getPreferenceScreenForSearch() {
        return preferenceScreen;
    }
}
