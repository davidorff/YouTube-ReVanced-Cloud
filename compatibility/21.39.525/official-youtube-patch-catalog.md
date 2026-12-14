# Official YouTube ReVanced patch catalog

- Target: YouTube 21.39.525 ARM64
- Patch source: `jleider/revanced-patches`
- Pinned source commit: `5590017e457db37e5eddd69c8f8efc465da87155`
- ReVanced CLI: `6.0.0` (`c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958`)
- Catalog build: RVP compatibility smoke Actions #70 (`49353736934`), 2026-12-14
- Entries: 92
- Generated catalog SHA-256 recorded by CI: `e738891b22313d1f31e83e5127edd127785f5d836825f2ab2f2cdfb6855abded`

**Interpretation:** `Enabled` is the RVP bundle's default selection flag, not proof of compatibility with 21.39.525. The listed versions are the upstream RVP compatibility metadata at the time of Actions #70. This catalog predates the new Enable debugging instance-method port; its compatibility row must be refreshed after the next RVP build. A successful catalog listing or version entry is not a runtime test.

| Index | Patch | Default enabled | Compatible package | Upstream compatible versions | Description |
|---:|---|:---:|---|---|---|
| 0 | Export all activities | No | universal | — | Makes all app activities exportable. |
| 1 | Hide ADB status | No | universal | — | Hides enabled development settings and/or ADB. |
| 2 | Hide app icon | No | universal | — | Hides the app icon from the Android launcher. |
| 3 | Spoof build info | No | universal | — | Spoofs the information about the current build. |
| 4 | Hide mock location | No | universal | — | Prevents the app from knowing the device location is being mocked by a third party app. |
| 5 | Spoof SIM provider | No | universal | — | Spoofs information about the SIM card provider. |
| 6 | Spoof Wi-Fi connection | No | universal | — | Spoofs an existing Wi-Fi connection. |
| 7 | Custom network security | No | universal | — | Allows trusting custom certificate authorities for a specific domain. |
| 8 | Enable Android debugging | No | universal | — | Enables Android debugging capabilities. This can slow down the app. |
| 9 | Export internal data documents provider | No | universal | — | Exports a documents provider that grants access to the internal data directory of this app to file managers and other apps that support the Storage Access Framework. |
| 10 | Hex | No | universal | — | Replaces a hexadecimal patterns of bytes of files in an APK. |
| 11 | Predictive back gesture | No | universal | — | Enables the predictive back gesture introduced on Android 13. |
| 12 | Override certificate pinning | No | universal | — | Overrides certificate pinning, allowing to inspect traffic via a proxy. |
| 13 | Change package name | No | universal | — | Appends ".revanced" to the package name by default. Changing the package name of the app can lead to unexpected issues. |
| 14 | Disable Play Integrity | No | universal | — | Prevents apps from using Play Integrity by pretending it is not available. |
| 15 | Spoof Play Age Signals | No | universal | — | Spoofs Google Play data about the user's age and verification status. |
| 16 | Remove screen capture restriction | No | universal | — | Removes the restriction of capturing audio from apps that normally wouldn't allow it. |
| 17 | Prevent screenshot detection | No | universal | — | Removes the registration of all screen capture callbacks. This prevents the app from detecting screenshots. |
| 18 | Remove screenshot restriction | No | universal | — | Removes the restriction of taking screenshots in apps that normally wouldn't allow it. |
| 19 | Remove share targets | No | universal | — | Removes share targets like directly sharing to a frequent contact. |
| 20 | Enable ROM signature spoofing | No | universal | — | Spoofs the signature via the manifest meta-data "fake-signature". This patch only works with ROMs that support signature spoofing. |
| 21 | Spoof keystore security level | No | universal | — | Forces apps to see Keymaster and Attestation security levels as 'StrongBox' (Level 2). |
| 22 | Spoof root of trust | No | universal | — | Spoofs device integrity states (Locked Bootloader, Verified OS) for apps that perform local certificate attestation. |
| 23 | Set target SDK version 34 | No | universal | — | Changes the target SDK to version 34 (Android 14). For devices running Android 15+, this will disable edge-to-edge display. |
| 24 | Change version code | No | universal | — | Changes the version code of the app. This will turn off app store updates and allows downgrading an existing app install to an older app version. |
| 197 | Disable PairIP license check | No | universal | — | Disable PairIP license and VM checks. |
| 198 | Disable Sentry telemetry | No | universal | — | Disables Sentry telemetry. See https://sentry.io/for/android/ for more information. |
| 263 | Hide ads | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to remove general ads. |
| 264 | Video ads | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to remove ads in the video player. |
| 265 | Copy video URL | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to display buttons in the video player to copy video URLs. |
| 266 | Remove viewer discretion dialog | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to remove the dialog that appears when opening a video that has been age-restricted by accepting it automatically. This does not bypass the age restriction. |
| 267 | Add more double tap to seek length options | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 |  |
| 268 | Disable double tap actions | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable player double tap gestures. |
| 269 | Downloads | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds support to download videos with an external downloader app using the in-app download button or a video player action button. |
| 270 | Disable haptic feedback | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable haptic feedback in the player for various actions. |
| 271 | Seekbar | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to disable precise seeking when swiping up on the seekbar, slide to seek instead of playing at 2x speed when pressing and holding, tapping the player seekbar to seek, and hiding the video player seekbar. |
| 272 | Swipe controls | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds options to enable and configure volume and brightness swipe controls. |
| 273 | Vertical video swipe | Yes | com.google.android.youtube | 21.39.525 | Adds vertical next/previous navigation to the YouTube watch page. |
| 274 | Disable auto captions | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds an option to disable captions from being automatically enabled. |
| 275 | Custom branding | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to change the app icon and app name. Branding cannot be changed for mounted (root) installations. |
| 276 | Change header | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to change the header logo in the top left corner of the app. |
| 277 | Hide video action buttons | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to hide action buttons (such as the Download button) under videos. Patching version 20.21.37 or lower can hide more player button types. |
| 278 | Navigation bar | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to hide and change the bottom navigation bar (such as the Shorts button)  and the upper navigation toolbar. Patching version 20.21.37 and lower also adds a setting to use a wide searchbar. |
| 279 | Hide player overlay buttons | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to hide the player Cast, Autoplay, Captions, Previous & Next buttons, and the player control buttons background. |
| 280 | Change form factor | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to change the UI appearance to a phone, tablet, or automotive device. |
| 281 | Hide autoplay preview | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to hide the autoplay preview at the end of videos. |
| 282 | Hide end screen cards | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to hide suggested video cards at the end of videos. |
| 283 | Hide end screen suggested video | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to hide the suggested video at the end of videos. |
| 284 | Disable fullscreen ambient mode | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable the ambient mode when in fullscreen. |
| 285 | Hide layout components | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to hide general layout components. |
| 286 | Hide info cards | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to hide info cards that creators add in the video player. |
| 287 | Hide player flyout menu items | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to hide menu items that appear when pressing the gear icon in the video player. |
| 288 | Disable player popup panels | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable panels (such as live chat) from opening automatically. |
| 289 | Hide related video overlay | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to hide the related video overlay shown when swiping up in fullscreen. |
| 290 | Disable rolling number animations | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable rolling number animations of video view count, user likes, and upload time. |
| 291 | Hide Shorts components | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to hide components related to Shorts. Patching version 20.21.37 or lower can hide more Shorts player button types. |
| 292 | Disable sign in to TV popup | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable the popup asking to sign into a TV on the same local network. |
| 293 | Hide timestamp | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to hide the timestamp in the bottom left of the video player. |
| 294 | Miniplayer | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to change the in-app minimized player. |
| 295 | Exit fullscreen | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to automatically exit fullscreen mode when a video reaches the end. |
| 296 | Open videos fullscreen | Yes | com.google.android.youtube | 19.47.53, 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to open videos in full screen portrait mode. |
| 297 | Custom player overlay opacity | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to change the opacity of the video player background when player controls are visible. |
| 298 | Return YouTube Dislike | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to show the dislike count of videos with Return YouTube Dislike. |
| 299 | Shorts autoplay | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to automatically play the next Short. |
| 300 | Dim Shorts overlay | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to reduce the brightness of the Shorts overlay to prevent OLED burn-in. |
| 301 | Open Shorts in regular player | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to open Shorts in the regular video player. |
| 302 | SponsorBlock | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to enable and configure SponsorBlock, which can skip undesired video segments such as sponsored content. |
| 303 | Spoof app version | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to trick YouTube into thinking you are running an older version of the app. This can be used to restore old UI elements and features. |
| 304 | Change start page | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to set which page the app opens in instead of the homepage. |
| 305 | Disable resuming Shorts on startup | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to disable the Shorts player from resuming on app startup when Shorts were last being watched. |
| 306 | Theme | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options for theming and applies a custom background theme (dark background theme defaults to pure black). |
| 307 | Alternative thumbnails | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds options to replace video thumbnails using the DeArrow API or image captures from the video. |
| 308 | Bypass image region restrictions | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to use a different host for user avatar and channel images and can fix missing images that are blocked in some countries. |
| 309 | Announcements | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds an option to show announcements from ReVanced on app startup. |
| 310 | Pause on audio interrupt | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds an option to pause playback instead of lowering volume when other audio plays. |
| 311 | Remove background playback restrictions | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Removes restrictions on background playback, including playing kids videos in the background. |
| 312 | Enable debugging | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options for debugging and exporting ReVanced logs to the clipboard. |
| 313 | Spoof device dimensions | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds an option to spoof the device dimensions which can unlock higher video qualities. |
| 314 | Check watch history domain name resolution | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Checks if the device DNS server is preventing user watch history from being saved. |
| 315 | GmsCore support | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Allows the app to work without root by using a different package name when patched using a GmsCore instead of Google Play Services. |
| 316 | Suppress GmsCore uncertified-device screen | Yes | universal | — | Keeps YouTube from opening its uncertified-device warning when the GmsCore compliance check is disabled. |
| 317 | Bypass URL redirects | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to bypass URL redirects and open the original URL directly. |
| 318 | Open links externally | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds an option to always open links in your browser instead of the in-app browser. |
| 319 | Loop video | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to loop videos and display loop video button in the video player. |
| 320 | Sanitize sharing links | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Removes the tracking query parameters from shared links. |
| 321 | Spoof video streams | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds options to spoof the client video streams to fix playback. |
| 322 | Force original audio | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds an option to always use the original audio track. |
| 323 | Disable video codecs | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to disable HDR and VP9 codecs. |
| 324 | Video information | Yes | universal | — | Hooks the current video's time, duration, and playback-speed state. |
| 325 | Video information matcher smoke | Yes | universal | — | Verifies the Video Information bytecode hooks against the selected YouTube APK. |
| 326 | Video quality | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45 | Adds options to set default video qualities and always use the advanced video quality menu. |
| 327 | Playback speed | Yes | com.google.android.youtube | 20.14.43, 20.21.37, 20.26.46, 20.31.42, 20.37.48, 20.40.45, 21.39.525 | Adds options to customize available playback speeds, set a default playback speed, and show a speed dialog button in the video player. |
