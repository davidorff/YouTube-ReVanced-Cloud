# YouTube ReVanced 21.39.525 — Reference Feature Matrix

Generated: 2026-12-13 (Asia/Seoul)

## Baselines

- Target stock APK: YouTube 21.39.525, versionCode `1561299928`, package `com.google.android.youtube`; SHA-256 `6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807`.
- Reference ReVanced APK: `YouTube_ReVanced_v21.10.496_(1561059358)`; SHA-256 `fe7746549c2f6c42823c3cf7586aaa15091ddc4dc65b9cd3f13059fed29df72a`.
- 9947 update APK: versionCode `1561299947`; Actions #64 / `49016253471`, branch `work/revanced-full-feature-ports-20261213`, commit `a258c005d5a7a7def711764327cb62341a999bdd`. [Draft Release](https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/tag/untagged-d2c9b7912874b661c533).
- 9948 candidate: versionCode `1561299948`; Actions #65 / `49022148948`; SHA-256 `b6adee3d65097a03990ccdc3785e383ab1df6bef6e020f2bb8ea0bcf571e02e5`. [Draft Release](https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/tag/youtube-21.39.525-cloud-49022148948). Same patch scope as 9947; not device-tested.
- Historical 9945 APK: versionCode `1561299945`; SHA-256 `29f863c2738171e8fd9e04cef5c4e158975c95f0478701d0acf124a205dcd125`.
- Official patch source pin: `jleider/revanced-patches@5590017e457db37e5eddd69c8f8efc465da87155`.
- This inventory uses the already committed APK decompilation / resource comparison in `davidorff/youtube-apk-compare` branch `work/revanced-21.39.525-reference-audit-20261208`, report file `.analysis/revanced-v21.10.496-vs-stock-v21.39.525/reference-relevant-source-excerpts.md` (blob `e5a325882f83bc8d14fd030e6ad65ebb7cf60664`). The reference APK binary itself was not re-downloaded during this turn; the static analysis report already in the repository was used.

## Summary

The decompiled reference `Settings.java` contains **187 public static setting declarations** grouped below. This is not the number of patches: several settings belong to one patch and some are dynamically created at runtime. The reference-versus-stock report also recorded 3,866 reference-only Java paths/classes, 13,343 stock-only Java paths/classes, 1,823 changed resource files, and 1,184 reference-only resource files. A setting is not considered ported simply because its preference key exists: patch source, resources, DEX injection, runtime call path, and device behavior must all be checked.

## Feature comparison

| Feature family | Reference settings | 9947 status | 21.39.525 assessment / next action |
|---|---:|---|---|
| Vertical next/previous video swipe | implementation-specific | **Device confirmed** | Protect existing early-touch capture and host gesture-cancel path; mandatory regression test. |
| Swipe controls (brightness / volume / overlay) | 16 | **Build + DEX checked** | Patch applied; verify all toggles and gestures on device. |
| Disable auto captions | 1 | **Build applied** | Preserve user's `AutoCaptionsPatch.kt`; verify behavior on-device. |
| Spoof video streams | settings + client/AV1 options | **Build applied; playback unstable** | Keep enabled. Add hook/cache/wait/protobuf replacement instrumentation; no client-only workaround. |
| GmsCore support | not represented by this Settings.java group | **Build + manifest checked** | Verify service binding, Google sign-in and app startup on device. |
| Alternative thumbnails / DeArrow / stills | 9 | **Build + DEX/resource markers checked** | Runtime provider requests and each location mode still need device validation. |
| Custom playback speed | 8 | **Not in 9947** | Correct selector is parent `Playback speed`, which includes custom/remember/default speed and the speed button. Parent cap is 20.40.45; target-specific method fingerprint port required. |
| Advanced video quality menu | subset of video quality | **Not in 9947** | Correct selector is parent `Video quality`; it bundles the advanced menu, remember/default quality and dialog-button dependencies. Parent cap is 20.40.45; target-specific DEX/resource port required. |
| Tap-to-seek / slide-to-seek / disable precise seek / hide seekbar | 7 seekbar settings | **Not in 9947** | Correct selector is parent `Seekbar`, which bundles all four child hooks. Parent cap is 20.40.45; port as a feature family. |
| Seekbar color | seekbar settings | **Not in 9947** | `SeekbarColorPatch` is a dependency of parent `Theme`; port shared Litho color hooks, resource mapping and target seekbar color fingerprints together. Parent cap is 20.40.45. |
| SponsorBlock | 5 settings + dynamic categories | **Not in 9947** | Official patch explicitly caps compatibility at 20.40.45; needs target fingerprints and integration port. |
| Return YouTube Dislike | 6 | **Not in 9947** | Official patch explicitly caps compatibility at 20.40.45; needs player-response / Litho hook port. |
| Miniplayer | 10 | **Not in 9947** | Official patch explicitly caps compatibility at 20.40.45; needs target resource and player layout port. |
| Hide ads / feed / player / settings items | 63 | **Not in 9947** | Large family; exact target Litho filters, resource IDs and engagement hooks must be ported; no menu-only placeholders. |
| Shorts controls, player modes, autoplay and hide options | 7 primary + shared `HIDE_*` options | **Not in 9947** | Port as grouped features; verify normal player and Shorts separately. |
| Default/remember video quality and codec controls | 10 | **Not in 9947** | Base Video quality patch has explicit compatibility cap 20.40.45; target-specific port needed. |
| Base playback-speed patch | 8 | **Not in 9947** | Base Playback speed patch has explicit compatibility cap 20.40.45; target-specific port needed. |
| URL copy, external browser/downloader, loop video | 10 | **Not in 9947** | Evaluate independent patches and dependencies; preserve user data/defaults. |
| Appearance, start page, form factor, haptics and miscellaneous settings | remaining families | **Not in 9947** | Port only after fingerprints/resources/runtime behavior are verified. |

## Complete Settings.java declaration inventory

### Video quality and codecs — 10

ADVANCED_VIDEO_QUALITY_MENU, DISABLE_HDR_VIDEO, FORCE_AVC_CODEC, FORCE_ORIGINAL_AUDIO, REMEMBER_SHORTS_QUALITY_LAST_SELECTED, REMEMBER_VIDEO_QUALITY_LAST_SELECTED, REMEMBER_VIDEO_QUALITY_LAST_SELECTED_TOAST, VIDEO_QUALITY_DEFAULT_MOBILE, VIDEO_QUALITY_DEFAULT_WIFI, VIDEO_QUALITY_DIALOG_BUTTON

### Playback speed — 8

CUSTOM_PLAYBACK_SPEEDS, CUSTOM_SPEED_MENU, PLAYBACK_SPEED_DEFAULT, PLAYBACK_SPEED_DIALOG_BUTTON, REMEMBER_PLAYBACK_SPEED_LAST_SELECTED, REMEMBER_PLAYBACK_SPEED_LAST_SELECTED_TOAST, RESTORE_OLD_SPEED_MENU, SPEED_TAP_AND_HOLD

### Seekbar — 7

RESTORE_OLD_SEEKBAR_THUMBNAILS, SEEKBAR_CUSTOM_COLOR, SEEKBAR_CUSTOM_COLOR_ACCENT, SEEKBAR_CUSTOM_COLOR_PRIMARY, SEEKBAR_TAPPING, SEEKBAR_THUMBNAILS_HIGH_QUALITY, SLIDE_TO_SEEK

### Miniplayer — 10

MINIPLAYER_DISABLE_DRAG_AND_DROP, MINIPLAYER_DISABLE_HORIZONTAL_DRAG, MINIPLAYER_DISABLE_ROUNDED_CORNERS, MINIPLAYER_DOUBLE_TAP_ACTION, MINIPLAYER_HIDE_OVERLAY_BUTTONS, MINIPLAYER_HIDE_REWIND_FORWARD, MINIPLAYER_HIDE_SUBTEXT, MINIPLAYER_OPACITY, MINIPLAYER_TYPE, MINIPLAYER_WIDTH_DIP

### SponsorBlock — 5

SB_TOAST_ON_SKIP_DURATION, SB_TRACK_SKIP_COUNT, SB_USER_IS_VIP, SB_VIDEO_LENGTH_WITHOUT_SEGMENTS, SB_VOTING_BUTTON

### Return YouTube Dislike — 6

RYD_COMPACT_LAYOUT, RYD_DISLIKE_PERCENTAGE, RYD_ENABLED, RYD_ESTIMATED_LIKE, RYD_SHORTS, RYD_TOAST_ON_CONNECTION_ERROR

### Alternative thumbnails — 9

ALT_THUMBNAIL_DEARROW_API_URL, ALT_THUMBNAIL_DEARROW_CONNECTION_TOAST, ALT_THUMBNAIL_HOME, ALT_THUMBNAIL_LIBRARY, ALT_THUMBNAIL_PLAYER, ALT_THUMBNAIL_SEARCH, ALT_THUMBNAIL_STILLS_FAST, ALT_THUMBNAIL_STILLS_TIME, ALT_THUMBNAIL_SUBSCRIPTIONS

### Layout, feed and ad filtering — 63

HIDE_AI_GENERATED_VIDEO_SUMMARY_SECTION, HIDE_ALBUM_CARDS, HIDE_ARTIST_CARDS, HIDE_ASK_BUTTON, HIDE_ASK_SECTION, HIDE_ATTRIBUTES_SECTION, HIDE_FILTER_BAR_FEED_IN_HISTORY, HIDE_FILTER_BAR_FEED_IN_RELATED_VIDEOS, HIDE_FILTER_BAR_FEED_IN_SEARCH, HIDE_FLOATING_MICROPHONE_BUTTON, HIDE_FOR_YOU_SHELF, HIDE_FULLSCREEN_ADS, HIDE_GENERAL_ADS, HIDE_GET_PREMIUM, HIDE_HOME_BUTTON, HIDE_HORIZONTAL_SHELVES, HIDE_HOW_THIS_WAS_MADE_SECTION, HIDE_HYPE_BUTTON, HIDE_HYPE_POINTS, HIDE_IMAGE_SHELF, HIDE_INFO_CARDS, HIDE_INFO_CARDS_SECTION, HIDE_LIKE_DISLIKE_BUTTON, HIDE_LINKS_PREVIEW, HIDE_MEDICAL_PANELS, HIDE_MEMBERS_SHELF, HIDE_MERCHANDISE_BANNERS, HIDE_MIX_PLAYLISTS, HIDE_MOVIES_SECTION, HIDE_NAVIGATION_BUTTON_LABELS, HIDE_NOTIFICATIONS_BUTTON, HIDE_NOTIFY_ME_BUTTON, HIDE_PAID_PROMOTION_LABEL, HIDE_PLAYABLES, HIDE_PLAYER_FLYOUT_HELP, HIDE_PLAYER_FLYOUT_LISTEN_WITH_YOUTUBE_MUSIC, HIDE_PLAYER_FLYOUT_LOCK_SCREEN, HIDE_PLAYER_FLYOUT_LOOP_VIDEO, HIDE_PLAYER_FLYOUT_SLEEP_TIMER, HIDE_PLAYER_FLYOUT_SPEED, HIDE_PLAYER_FLYOUT_STABLE_VOLUME, HIDE_PLAYER_FLYOUT_VIDEO_QUALITY, HIDE_PLAYER_FLYOUT_VIDEO_QUALITY_FOOTER, HIDE_PLAYER_FLYOUT_WATCH_IN_VR, HIDE_PLAYER_PREVIOUS_NEXT_BUTTONS, HIDE_PODCAST_SECTION, HIDE_PROMOTE_BUTTON, HIDE_QUICK_ACTIONS, HIDE_RELATED_VIDEOS, HIDE_RELATED_VIDEOS_OVERLAY, HIDE_REMIX_BUTTON, HIDE_REPORT_BUTTON, HIDE_SAVE_BUTTON, HIDE_SEEKBAR, HIDE_SEEKBAR_THUMBNAIL, HIDE_SELF_SPONSOR, HIDE_SHARE_BUTTON, HIDE_SHOPPING_LINKS, HIDE_SHOP_BUTTON, HIDE_SHORTS_AUTO_DUBBED_LABEL, HIDE_SHORTS_BUTTON, HIDE_VISUAL_SPACER, HIDE_WEB_SEARCH_RESULTS

### Shorts — 7

DISABLE_RESUMING_SHORTS_PLAYER, DISABLE_SHORTS_BACKGROUND_PLAYBACK, SHORTS_AUTOPLAY, SHORTS_AUTOPLAY_BACKGROUND, SHORTS_PLAYER_TYPE, SHORTS_QUALITY_DEFAULT_MOBILE, SHORTS_QUALITY_DEFAULT_WIFI

### Swipe controls — 16

SWIPE_BRIGHTNESS, SWIPE_BRIGHTNESS_VALUE, SWIPE_CHANGE_VIDEO, SWIPE_HAPTIC_FEEDBACK, SWIPE_LOWEST_VALUE_ENABLE_AUTO_BRIGHTNESS, SWIPE_MAGNITUDE_THRESHOLD, SWIPE_OVERLAY_BRIGHTNESS_COLOR, SWIPE_OVERLAY_OPACITY, SWIPE_OVERLAY_STYLE, SWIPE_OVERLAY_TEXT_SIZE, SWIPE_OVERLAY_TIMEOUT, SWIPE_OVERLAY_VOLUME_COLOR, SWIPE_PRESS_TO_ENGAGE, SWIPE_SAVE_AND_RESTORE_BRIGHTNESS, SWIPE_VOLUME, SWIPE_VOLUME_SENSITIVITY

### Spoofing — 5

SPOOF_APP_VERSION, SPOOF_APP_VERSION_TARGET, SPOOF_DEVICE_DIMENSIONS, SPOOF_VIDEO_STREAMS_AV1, SPOOF_VIDEO_STREAMS_CLIENT_TYPE

### Playback and UI behaviour — 14

DISABLE_AUTO_CAPTIONS, DISABLE_CHAPTER_SKIP_DOUBLE_TAP, DISABLE_FULLSCREEN_AMBIENT_MODE, DISABLE_HAPTIC_FEEDBACK_CHAPTERS, DISABLE_HAPTIC_FEEDBACK_PRECISE_SEEKING, DISABLE_HAPTIC_FEEDBACK_SEEK_UNDO, DISABLE_HAPTIC_FEEDBACK_ZOOM, DISABLE_LIKE_SUBSCRIBE_GLOW, DISABLE_PRECISE_SEEKING_GESTURE, DISABLE_ROLLING_NUMBER_ANIMATIONS, DISABLE_SIGNIN_TO_TV_POPUP, DISABLE_TRANSLUCENT_NAVIGATION_BAR_DARK, DISABLE_TRANSLUCENT_NAVIGATION_BAR_LIGHT, DISABLE_TRANSLUCENT_STATUS_BAR

### Navigation and external integrations — 10

BYPASS_IMAGE_REGION_RESTRICTIONS, BYPASS_URL_REDIRECTS, COPY_VIDEO_URL, COPY_VIDEO_URL_TIMESTAMP, EXTERNAL_BROWSER, EXTERNAL_DOWNLOADER, EXTERNAL_DOWNLOADER_ACTION_BUTTON, EXTERNAL_DOWNLOADER_PACKAGE_NAME, LOOP_VIDEO, LOOP_VIDEO_BUTTON

### Appearance and navigation — 7

CHANGE_FORM_FACTOR, CHANGE_START_PAGE, CHANGE_START_PAGE_ALWAYS, GRADIENT_LOADING_SCREEN, HEADER_LOGO, SPLASH_SCREEN_ANIMATION_STYLE, WIDE_SEARCHBAR

### Other — 10

ANNOUNCEMENTS, ANNOUNCEMENT_LAST_ID, EXIT_FULLSCREEN, OPEN_VIDEOS_FULLSCREEN_PORTRAIT, PAUSE_ON_AUDIO_INTERRUPT, PLAYER_OVERLAY_OPACITY, PLAYER_POPUP_PANELS, REMOVE_VIEWER_DISCRETION_DIALOG, RESTORE_OLD_SETTINGS_MENUS, SWITCH_CREATE_WITH_NOTIFICATIONS_BUTTON


## Official source compatibility and probe plan

### Explicit version caps — do not force-apply

The pinned official source explicitly lists supported YouTube versions only through 20.40.45 for the following major patches. These are **not** treated as 21.39.525-compatible until the target DEX/resource mappings are ported:

- SponsorBlock — `patches/src/main/kotlin/app/revanced/patches/youtube/layout/sponsorblock/SponsorBlockPatch.kt` (SHA `a59fda99088b1683c3a295cd1858caddc3e1d4bc`).
- Return YouTube Dislike — `.../layout/returnyoutubedislike/ReturnYouTubeDislikePatch.kt` (SHA `b216bcb201ee6f03dcc8796dc070b055aecccc18`).
- Miniplayer — `.../layout/miniplayer/MiniplayerPatch.kt` (SHA `1b6cc63117a4b4372a1d687baa3e1f2ba5813d10`).
- Base Playback speed — `.../video/speed/PlaybackSpeedPatch.kt` (SHA `16b54823e2beb10c4f14e59e52e1be030764df8e`).
- Base Video quality — `.../video/quality/VideoQualityPatch.kt` (SHA `eac5428f971955a4254722de4364d61977982f82`).
- Hide ads — `.../ad/general/HideAdsPatch.kt` (SHA `c9239da9baa92187b20b7b743b8fd97a2678b266`).

### Correct group-level probe selectors

The earlier seven candidate names were child features, not independent top-level selectors. Their `REJECTED` results are invalid compatibility findings. The pinned official source defines:

- `Playback speed` — parent SHA `16b54823e2beb10c4f14e59e52e1be030764df8e`; includes custom-speed SHA `606c78c458c7b2f99986ad0dfbf1ea75d9a05e2e`, remember-speed and speed-button dependencies.
- `Video quality` — parent SHA `eac5428f971955a4254722de4364d61977982f82`; includes advanced-menu SHA `77ac486946e4c85d90fcdb3c42326cc8fd904fe4`, remember-quality, premium-quality and dialog-button dependencies.
- `Seekbar` — parent SHA `934442eeaff33f7f94038e84cc01ebfdbe66d245`; includes tap-to-seek, slide-to-seek, disable-precise-seek and hide-seekbar dependencies.
- `Theme` — parent SHA `87a40c54dc0402c21d5977eb9c805a3156908dbc`; depends on `SeekbarColorPatch` SHA `6709ae898d6f47fd015e32a63de099fcaae06f0b` and shared Litho color hooks.

All four parent groups are capped at 20.40.45 in the pinned upstream source. A target port is required; do not simply add 21.39.525 to `compatibleWith`. The corrected builder loads these exact selectors from the reusable profile. A selector blocked before patch application is reported as requiring a compatibility/port review, not as a fingerprint mismatch or proof that its child feature is incompatible.

## 9947 confirmed patch/build scope

The 9947 Actions #64 run (`49016253471`) succeeded and build log confirms application of:

- Vertical video swipe
- Disable auto captions
- Swipe controls
- GmsCore support
- Suppress GmsCore uncertified-device screen
- Spoof video streams
- Alternative thumbnails
- Change package name
- Change version code

The APK was decoded and CI checked relevant extension classes/resources and Alternative thumbnails hooks (`overrideImageURL`, Cronet success and failure callback hooks). The user independently confirmed vertical video swipe works on the real device. **9948 passed static/package/signing checks but was not device-tested and adds no new feature family. General video playback remains unresolved.**

## Playback diagnosis — separate fetch success from application success

Official source path:

1. player request URI hook invokes `fetchStreams(url, requestHeaders)`.
2. `StreamingDataRequest.fetchRequest(videoId, headers)` stores an asynchronous Future in the video-ID cache.
3. Client request attempts /player or Reel endpoint, parses protobuf, checks playability status, `streamingData`, and adaptive formats; current 9945 diagnostics stop mainly at this point.
4. Target helper `patch_setStreamingData(videoDetails)` must be entered with a non-null videoId.
5. `getStreamingData(videoId)` must find the matching cached request, wait for the Future, receive bytes and parse a protobuf object.
6. The parsed `streamingData` field must be assigned into the original response.
7. Only after that does the player consume media URLs and request/decode audio/video.

The 9947 `Spoof stream accepted` event proves step 3 only. It does **not** prove steps 4–7. 9947 source instrumentation records hook entry, cache hit/miss, Future completion before wait, wait duration, returned bytes/null result, and the post-`iput-object` confirmation. A real device trace is still required to locate the actual runtime failure stage. No Authorization/Visitor ID values or media URLs should be logged.

## Protected constraints

- Keep vertical swipe, GmsCore and Spoof video streams enabled.
- Preserve the user-modified AutoCaptions source and all prior custom port overlays.
- Keep package `app.revanced.android.youtube`, GmsCore `app.revanced.android.gms`, existing signing identity, and in-place data-preserving updates.
- Next full-feature update versionCode must be **1561299949 or greater**; do not create another no-Spoof daily-use candidate.
- No Anddea/Morphe/RVX patch borrowing.
- A patch is complete only after source, resources, hooks, bytecode and real-device runtime checks.

## Target DEX evidence (Actions #9 / 49065182233)
The pinned 21.39.525 stock APK audit matched official Playback speed fingerprint candidates: speed array generator `Laqkg.a(Laknl;)[Lbnkj;`, limiter `Laoga.x(FLaknb;)V`, menu handler `Lnun.c([Lbnkj;I)V`, server-side flag `Laotl.aU()Z`, tap-and-hold `Lobe.run()V`. Seekbar candidates include `Ljol.onTouchEvent(MotionEvent)` and `Lobh.b(View,F)`. These are structural candidates, not patch-application or runtime proof. Only Playback speed is being ported first.


## Playback speed Litho dependency audit (Actions #11 / 49066849970)
The pinned target DEX scan processed 293,860 smali methods and found zero occurrences of the official Litho UPB flag literal `45419603` (`0x2b50c53`). The target-specific source overlay therefore guards only this flag override as optional; all other Litho hooks remain enabled and must pass the subsequent independent patch probe.
