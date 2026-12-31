# YouTube ReVanced 21.39.525 — Work Handover

Last updated: 2026-12-12 (KST)

## 1. Project target

Build a daily-usable ReVanced YouTube 21.39.525 ARM64 app from the official stock APK, preserving installed-package update continuity and all user-owned source modifications.

- Repository: `davidorff/YouTube-ReVanced-Cloud`
- Immutable starting branch: `cloud/revanced-ubuntu24-port-20261211`
- Starting commit: `1fc93893648e230035fdae92cf66c5421485ddc5`
- Active implementation branch: `work/revanced-settings-21.39.525-20261212`
- Latest implementation commit: `3d95631cfb17a7a6626ff3446c8ea75e868afb87`
- Current branch HEAD: `aaa3d7907c84b4e5039c60a9b44b85870872ca28` (handover documentation only; no build-input files changed)
- Target YouTube: 21.39.525; stock versionCode 1561299928
- App package: `app.revanced.android.youtube`
- GmsCore package: `app.revanced.android.gms`
- Target device for user validation: Samsung SM-S931N, Android 17 / API 37 / arm64-v8a

Branch link:
https://github.com/davidorff/YouTube-ReVanced-Cloud/tree/work/revanced-settings-21.39.525-20261212

## 2. User requirements that must not change

- Do not modify the starting/base branch or discard successful DIAG5 behavior.
- Preserve vertical next/previous video swipe, GmsCore support, suppression of the GmsCore uncertified-device warning screen, Spoof video streams, package identity and signing continuity.
- Preserve the user's existing `AutoCaptionsPatch.kt` exactly (SHA-256 `7997df5f4750283f1726b329d337b71ad38001444b0b313c3336c13cd4600722`), and preserve user-modified `Fingerprints.kt`, `SettingsPatch.kt`, and `Settings.java`.
- Use official ReVanced patches/extensions only. Do not port Anddea, Morphe, or RVX.
- A menu-only placeholder is not a completed feature. Each item needs preference storage/default, string/resource, and actual behavior/bytecode wiring.
- Keep existing signing key. Never uninstall or clear app data for an in-place update test.
- New full-feature update must exceed candidate 1561299936. Current script computes 1561299937.
- No actual-device test is complete until the user installs and tests the resulting update.

## 3. Known-good installed baseline and reference APK

DIAG5:
- versionCode 1561299935
- Actual user-reported device launch: passed
- SHA-256: `1607fdd7f4c7bc6d3db852e446d53d4ad911dfeebec759ee2040df2e6c51f2b7`

Previously created update candidate 1561299936:
- Signed and package-continuity checks passed.
- Actual device installation/launch not verified.
- Reserve this version; do not reuse it.

Reference ReVanced 21.10.496:
- Stored in `davidorff/youtube-apk-compare`, release `comparison-1`.
- URL: https://github.com/davidorff/youtube-apk-compare/releases/download/comparison-1/YouTube_ReVanced_v21.10.496_.1561059358.apk
- SHA-256: `fe7746549c2f6c42823c3cf7586aaa15091ddc4dc65b9cd3f13059fed29df72a`
- No re-upload from the user is needed.

Pinned official patches source used by the Cloud RVP job:
- Repository: `jleider/revanced-patches`
- Branch: `port/youtube-21.39.525`
- Commit: `5590017e457db37e5eddd69c8f8efc465da87155`

## 4. Current settings and patch compatibility findings

The official `SettingsPatch.kt` defines 13 possible settings groups:
About, Ads, Alternative thumbnails, Feed, General, Player, Shorts, Seekbar, Swipe controls, Return YouTube Dislike, SponsorBlock, Misc, Video.

An empty group is not displayed. Do not manufacture empty-looking pages or unconnected toggles.

The RVP catalog captured in successful baseline Cloud job #16 (job ID `150513555916`) has 327 entries. Exactly four ordinary YouTube-package patches explicitly list 21.39.525 compatibility:
1. Vertical video swipe (user source overlay)
2. Disable auto captions (user-modified source, preserve exact SHA above)
3. GmsCore support
4. Spoof video streams

The custom GmsCore compliance-warning patch is separate from the official patch catalog.

The official `Swipe controls` patch was listed only through 20.40.45. Its source adds 14 real brightness/volume gesture preferences and the SwipeControlsHostActivity/controller chain. A narrowly scoped port now adds only 21.39.525 to that patch's compatible-version list so the Cloud build can test its actual fingerprints/bytecode application; this is **not** treated as proven compatible until the current build and decoded-APK gates pass.

Expected active settings pages after the present work:
- General: official framework options (restore old settings menus where available, settings search history, menu icons, bold icons)
- Misc: import/export settings and language selection
- Player: Disable auto captions
- Swipe controls: official brightness/volume gesture options plus custom vertical-video-navigation toggle
- ReVanced About entry is also injected by the common settings framework

The other feature-specific categories (Ads, Alternative thumbnails, Feed, Shorts, Seekbar, Return YouTube Dislike, SponsorBlock, Video) still need their own compatible feature patches and real behavior. Do not call the entire 21.10.496 settings suite complete.

## 4A. Vertical swipe design history — do not revert to the obsolete approach

The older 2026-12-08 audit initially proposed integrating directly with `BaseGestureController`. Subsequent target-APK inspection refined that design:

- YouTube 21.39.525 no longer contains the old 21.10.496 `SWIPE_CHANGE_VIDEO` feature flag (ID `45631116`), `WatchSwipeNavigationRecyclerView`, or its old vertical LinearLayoutManager. Do not attempt to resurrect the old flag or copy the old RecyclerView classes.
- Target `MainActivity` overrides `dispatchTouchEvent()`; therefore the selected implementation inserts the target-specific observer at that existing method's entry and only consumes a gesture after vertical navigation is confirmed.
- The gesture is limited to the middle player strip (between the outer 3/8 brightness/volume gesture zones). It leaves horizontal gestures, player controls, and initial undecided touches on YouTube's original dispatch path.
- The moving view is target resource `next_gen_watch_layout_no_player_fragment_container`, which is the `NextGenWatchLayout` content containing both player and metadata. The controller uses touch tracking and translates this content view during drag.
- On release, it reuses the stock next/previous callback list registered from the target `Locf` constructor (`Loby` owner, `arbi.iL()` for NEXT and `arbi.iM()` for PREVIOUS), rather than global media keys or a guessed MediaSession route.
- Existing target audit records established that callback route as the actual YouTube next/previous button path. Keep the current custom target-specific controller unless a reproducible build/device test proves a concrete issue; do not revert solely to the initial BaseGestureController proposal.

This is a target-specific implementation strategy, not an assertion of runtime success. Actual APK patch application, decoded-bytecode verification, and user-device gesture testing remain required.

## 5. Changes on the active branch

- `tools/build_independent_package_test.ps1`
  - Full-feature base and update candidate now select and require `Disable auto captions` and `Swipe controls`.
  - Candidate version floor is max(DIAG5 1561299935, reserved candidate 1561299936) + 1 = 1561299937.
  - Decodes the signed update APK with Apktool and verifies:
    - MainActivity's direct superclass is SwipeControlsHostActivity
    - SwipeControlsHostActivity bytecode exists
    - SwipeControlsConfigurationProvider bytecode exists
    - all 14 Swipe controls preference resources, custom vertical-swipe preference, and Disable auto captions preference resources exist
- `tools/recover_official_source_and_build_gmscore_rvp.ps1`
  - Adds only target version 21.39.525 to official SwipeControlsPatch.kt's compatible-version list.
- `tools/apply_and_build_vertical_video_swipe_source.ps1`
  - Allows only the exact official SwipeControlsPatch.kt in the source-change allowlist in addition to already approved user overlays.
- `patch-source-port-overlay/patches/src/main/kotlin/app/revanced/patches/youtube/interaction/verticalswipe/VerticalVideoSwipePatch.kt`
  - Dispatch fingerprint now requires PUBLIC but not FINAL, because Swipe controls patch removes FINAL from MainActivity hierarchy before vertical-swipe patch application.
- `.github/workflows/revanced-21.39.525-cloud-build.yml`
  - Triggers on the active work branch as well as the original base branch.
  - Pinned vertical-swipe overlay Git blob SHA updated to `00d63925f13ba9e37a886f91ccc70dbe5151a7bc`, matching the current overlay file.
- The original base branch remains unchanged.

## 6. Recent Cloud run history / diagnosed failures

- Base workflow #16: successful baseline; RVP catalog captured.
- Work run #18 (`48954115495`): failed resolving Gradle plugin `app.revanced.patches:1.0.0-dev.10`; likely package/repository resolution transient. Retry was scheduled.
- Run #19 (`48954316191`): failed source allowlist because SwipeControlsPatch.kt was not in the allowed source-edit paths. Fixed.
- Run #20 (`48954437702`): superseded/cancelled while newer fixes were pushed.
- Run #21 (`48954489925`): official patch module/RVP compile succeeded; later failed at PowerShell parse of the initial decoded-APK validation block. Rewritten with line-safe class/superclass parsing.
- Run #23 (`48954833520`): failed the preflight pinned Git blob SHA because the vertical-swipe fingerprint had changed but workflow still contained the old hash. Fixed with exact new blob SHA.
- Run #24 (`48954977340`) and #25 (`48955003112`): both failed the same stale pinned hash preflight; they were triggered before the workflow hash update.
- **Current run #26**: `48955063136`, head `0f285e2cb8f2b8ba2d24639351eebcce146b8b56`, last observed in progress. Check this run first; do not trigger duplicate builds unless needed.
  https://github.com/davidorff/YouTube-ReVanced-Cloud/actions/runs/48955063136

## 7. Verification status (do not overstate)

Completed:
- Starting branch/base SHA verified.
- DIAG5 actual launch success as reported by user.
- Baseline #16 successful source/RVP build and patch catalog extraction.
- Current source overlays and required settings wiring inspected.
- Current overlay Git blob SHA rechecked against repository.
- Source whitelist and version-code collision handling updated.

Not yet completed:
- Current run #26 result and final APK/RVP asset inspection.
- Decoded APK settings/bytecode/resource validation for all 16 preference markers.
- Final update candidate signing/zipalign/hash verification for versionCode 1561299937.
- Actual user-device update installation and feature testing.
- Full 21.10.496 settings/category coverage and remaining bytecode fingerprint ports.

## 8. Immediate next actions

1. Query current branch head and run #26 status; retrieve its completed job logs.
2. If run #26 fails, inspect the exact first actionable error and repair only that root cause; do not relax integrity checks.
3. If it passes, inspect Draft Release assets and the report for:
   - source RVP build success
   - Swipe controls, Vertical video swipe, Disable auto captions, GmsCore, compliance warning, Spoof video streams, package-name and version-code patch success
   - update versionCode 1561299937
   - APK decode checks, 16 settings markers, signer continuity, zipalign, APK SHA-256
4. Only after those checks, ask the user to install the exact 1561299937 update over DIAG5 (no uninstall/data clearing), and test app launch, captions toggle, brightness/volume gestures, and vertical next/previous swipe.
5. After first valid build checkpoint, port further high-value settings one feature at a time: audit each official patch's target fingerprints/resources/defaults, add a narrowly scoped version compatibility only with matching evidence, and add APK decode assertions. Never add unimplemented menu placeholders.
6. Keep this file updated at each build milestone. Use this file as the source of truth in a new conversation instead of pasting long logs.

## 9. Expanded reference inventory and previous full-profile attempt

A deeper reference audit of the saved 21.10.496-vs-stock-21.39.525 analysis branch found 272 unique `revanced_*` setting keys in the reference extension excerpt. This is a key inventory, not a claim that all 272 need independent patches; many keys are sub-options of hide-component, Shorts, player, swipe, and seekbar groups.

RVP catalog audit from successful base job #16:
- 327 total catalog entries.
- 62 ordinary YouTube-package patch entries.
- 58 of those YouTube patches reported incompatible with 21.39.525 (their listed versions end at 20.40.45, with one older range beginning 19.47.53).
- The target-compatible set explicitly included Vertical video swipe, Disable auto captions, GmsCore support and Spoof video streams.
- The separate current work branch now adds 21.39.525 to official Swipe controls patch compatibility; actual patch success still needs the #27 APK build and bytecode gate.

Prior isolated full-settings branch:
- Branch: `work/revanced-21.39.525-full-settings-port-20261212`
- Commit: `9f3b3af7ae64c78073fb608066f831f78da377a8` (profile change), followed by `06b67041cff96c6fd019627dfa0de76299349a46`.
- Its default-enabled full-profile update produced an APK file in the runner, but the validation stopped because `Swipe controls` was incompatible with 21.39.525 at that time.
- That run's log showed 7 succeeded patches: Change version code, Disable auto captions, GmsCore support, Spoof video streams, Suppress GmsCore uncertified-device screen, Vertical video swipe and Change package name. It showed 58 YouTube patches incompatible; it did not show a ReVanced patch failure. It stopped because the script incorrectly required Swipe controls success even though the patch was not yet version-enabled.
- Current branch has since ported the Swipe controls compatibility list and fixed the custom vertical-swipe dispatch fingerprint interaction. Consider returning the *update candidate* to the full default-enabled compatible official patch profile after #27 proves the narrower explicit selection, keeping the two previously excluded patches disabled: Hide player overlay buttons and Account credentials invalid text.

Important candidate next steps after #27:
1. Check that Swipe controls is explicitly reported successful and that the APK decode verifies the host class and all 16 settings resource markers.
2. For the next increment after 1561299937, use versionCode 1561299938; update the script's reserved previous update version accordingly.
3. Prioritize a real Ads page feature. Official Video ads patch is a relatively focused candidate: it adds `revanced_hide_video_ads`, hooks the player video-ad loader and applies an OS-name hook to the Reel endpoint. Its last declared compatible version is 20.40.45; do not enable it without a narrowly scoped 21.39.525 compatibility test and a successful patch-application gate.
4. Then evaluate Hide ads, SponsorBlock, Return YouTube Dislike, Shorts, Seekbar, Video quality and Playback speed in separate target-fingerprint tests. Version-list edits alone do not prove compatibility.
5. Maintain a feature/key inventory mapping every reference preference to its owning patch, resource, default, runtime hook and verification result. Never count a visible XML preference as a completed feature without its runtime path.

## 10. Latest checkpoint — Cloud #27 SUCCESS

- Clean build script implementation commit: `3d95631cfb17a7a6626ff3446c8ea75e868afb87`.
- Cloud run #27: `48955713487`, job `150573099035`.
- URL: https://github.com/davidorff/YouTube-ReVanced-Cloud/actions/runs/48955713487
- Overall conclusion: SUCCESS. Steps 1–13 and cleanup completed successfully.
- RVP: `official-vertical-video-swipe-gmscore-20261212-090524.rvp`, SHA-256 `9ce14a1d0fded6cee532a12ec2756b6b524df843f4910e119315e63936ccdec0`.
- Base package APK patch application succeeded for Vertical video swipe, Disable auto captions, Swipe controls, GmsCore support, Spoof video streams and Change package name.
- Update candidate APK: versionCode `1561299937`, package `app.revanced.android.youtube`, versionName `21.39.525`.
- Update candidate patch application succeeded for Vertical video swipe, Disable auto captions, Swipe controls, GmsCore support, Suppress GmsCore uncertified-device screen, Spoof video streams, Change package name and Change version code.
- Package/version and signing-continuity checks: PASS.
- Decoded APK checks: MainActivity direct superclass is SwipeControlsHostActivity; SwipeControlsHostActivity and SwipeControlsConfigurationProvider bytecode present; all 16 implemented preference resources present.
- Update APK SHA-256: `e5615489f9cabd8efe5afe251dc1764d9c203d21f19aa84a7d34d2077724b500`.
- Exact update APK asset:
  https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/download/untagged-da28b333fed164b16915/YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-UPDATE-1561299937-20261212-091029.apk
- Draft Release:
  https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/tag/untagged-da28b333fed164b16915
- GitHub Actions report artifact: `YouTube-ReVanced-21.39.525-48955713487`, artifact ID `16609168845`, 1,065,293 bytes, retention 1 day.
- The APK is built, signed, and statically verified. **It has not yet been installed or tested on the user's SM-S931N device.** Never claim device validation success.
- The next full-feature candidate must use versionCode `1561299938`.


## 11. Next feature port — Video ads (in progress)

The next setting selected from the reference inventory is the official `Video ads` patch:
- Source: `patches/src/main/kotlin/app/revanced/patches/youtube/ad/video/VideoAdsPatch.kt`.
- Setting key: `revanced_hide_video_ads`.
- It adds a real Ads preference, hooks the video-ad load method to return early when the setting is enabled, and changes the Shorts Reel client-context OS name through the official `VideoAdsPatch` extension class.
- Extension class expected in decoded APK: `Lapp/revanced/extension/youtube/patches/VideoAdsPatch;`.
- The pinned source previously listed compatibility only through `20.40.45`. Current work branch adds 21.39.525 through a narrow source edit; this is an experiment until the patch itself applies successfully to the target APK.
- The source/resource string inventory was checked: `revanced_hide_video_ads_title`, `revanced_hide_video_ads_summary_on`, and `revanced_hide_video_ads_summary_off` are defined in the official addresources strings.
- `tools/apply_and_build_vertical_video_swipe_source.ps1` now allows only this exact VideoAdsPatch.kt compatibility-list change.
- `tools/build_independent_package_test.ps1` selects and requires Video ads in the update candidate, verifies `revanced_hide_video_ads` in decoded resources, and requires the VideoAdsPatch extension class in decoded smali.
- New next candidate floor changed from 1561299936 to 1561299937, so expected next candidate is `1561299938`.
- APK output naming updated to `Settings-Video-Ads-GmsCore`.

Cloud runs created by the individual GitHub content commits:
- #28 `48957272646`, commit `1487833e559ef5d2d5788ebcdcd308da1402abfa`: failed because the initial compatibility verification regex was over-escaped; no build/RVP output.
- #29 `48957308936`, commit `922aabe86f4e18591fc743b73852920d1f1af6e9`: cancelled.
- #30 `48957321188`, commit `b95f5a9c4c29a781aa8900ab3ad4297f9ca9adeb`: latest checked in progress during source recovery/RVP build. It was triggered before the updated APK script selection commit and is not the final Video ads candidate build.
- #31 `48957340279`, commit `f41971de3c5e88a15a6dac4f30c30851e0376b79`: queued/pending and contains the updated build script, next versionCode 1561299938, Video ads selection, runtime-class and resource gates.
- Check #30 then #31 before starting another build. Do not treat any intermediate run as the final Video ads output.


## 11. Successful Cloud build #27 — 2026-12-12

Cloud Actions run #27:
- Run ID: `48955713487`
- Result: **SUCCESS**
- Commit built: `3d95631cfb17a7a6626ff3446c8ea75e868afb87`
- URL: https://github.com/davidorff/YouTube-ReVanced-Cloud/actions/runs/48955713487
- All workflow steps 1–13 and cleanup completed successfully.
- Artifact: `YouTube-ReVanced-21.39.525-48955713487`, 1,065,293 bytes, includes the reports/manifest. Distribution APKs and RVP were uploaded to the Draft Release.

Verified source RVP:
- SHA-256: `9ce14a1d0fded6cee532a12ec2756b6b524df843f4910e119315e63936ccdec0`

Verified update candidate:
- Package: `app.revanced.android.youtube`
- Version name: `21.39.525`
- Version code: `1561299937`
- APK: `YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-UPDATE-1561299937-20261212-091029.apk`
- Size: 212,506,721 bytes
- SHA-256: `e5615489f9cabd8efe5afe251dc1764d9c203d21f19aa84a7d34d2077724b500`
- APK package/version metadata check: PASS
- Same-signer update continuity against the existing baseline: PASS
- GmsCore manifest/provider/permission isolation checks: PASS
- Apktool 2.11.1 decode check: PASS
- MainActivity direct superclass is SwipeControlsHostActivity: PASS
- SwipeControlsHostActivity and SwipeControlsConfigurationProvider bytecode present: PASS
- 16 preference resource markers present: PASS, including 14 Swipe controls entries, custom vertical-video navigation, and Disable auto captions.

Explicitly confirmed update patch success:
1. Vertical video swipe
2. Disable auto captions
3. Swipe controls
4. GmsCore support
5. Suppress GmsCore uncertified-device screen
6. Spoof video streams
7. Change package name
8. Change version code

The independent-package build also confirmed its expected package, auto-captions, Swipe controls, GmsCore, Spoof streams and vertical swipe patches. The update contains both the previously working custom next/previous video swipe and the official volume/brightness gesture controls.

Draft Release:
https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/tag/untagged-da28b333fed164b16915

Direct update APK:
https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/download/untagged-da28b333fed164b16915/YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-UPDATE-1561299937-20261212-091029.apk

SHA256 manifest:
https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/download/untagged-da28b333fed164b16915/SHA256SUMS.txt

RVP:
https://github.com/davidorff/YouTube-ReVanced-Cloud/releases/download/untagged-da28b333fed164b16915/official-vertical-video-swipe-gmscore-20261212-090524.rvp

Important: these are source/build/signature/resource validations only. User's actual SM-S931N installation, launch and feature tests remain NOT DONE. Do not tell the user device validation passed. Install update 1561299937 in place over DIAG5 without uninstalling/clearing app data, then test launch, vertical next/previous swipe, brightness/volume gestures, and auto captions toggle.

Next implementation priority:
- Continue the complete-settings project after confirming 1561299937 works on device.
- First inspect the official Video ads patch target fingerprints and target APK DEX evidence, then port and test it separately to populate a real Ads preference.
- Do not enable the 58 other patches still restricted to 20.40.45 merely by adding version strings. Each candidate needs target-specific fingerprint application and decoded APK evidence.
- Full ReVanced 21.10.496 settings parity has NOT been achieved. Current verified user-facing ReVanced additions remain General/Misc framework options, Player > Disable auto captions, and Swipe controls > volume/brightness gesture settings plus custom vertical navigation.
