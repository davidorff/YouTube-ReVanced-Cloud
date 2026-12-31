# YouTube ReVanced — Auto-Port System Foundation

Created: 2026-12-13 (Asia/Seoul)

## Purpose
The 21.39.525 full-feature build is the first pinned baseline for a reusable ReVanced update pipeline. Preserve the feature profile, upstream provenance, user-owned source overlays, compatibility evidence and independently testable acceptance gates as first-class build inputs.

## Current baseline
- Repository: `davidorff/YouTube-ReVanced-Cloud`
- Branch/commit: `work/revanced-full-feature-ports-20261213` / `a258c005d5a7a7def711764327cb62341a999bdd`
- Last successful build: Actions #64 / `49016253471`
- Existing full-feature APK: versionCode `1561299947`
- Next update floor: **`1561299949`**
- Stock APK: YouTube `21.39.525 / 1561299928`
- Stock SHA-256: `6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807`
- Official source pin: `jleider/revanced-patches@5590017e457db37e5eddd69c8f8efc465da87155`

Machine-readable profile: `compatibility/21.39.525/feature-profile.json`.

## Architecture
1. Keep pinned upstream source immutable/reproducible and keep user/target-specific ports in overlays with source/target paths, hashes, rationale and dependency edges.
2. Model feature families by actual top-level patch groups, not the number of preference declarations.
3. Store per-version stock APK hash, upstream commit, DEX class/method descriptors, instruction anchors, resource IDs, feature dependencies, build result, static validation and real-device evidence.
4. Keep prior profile revisions; each new YouTube version receives a new compatibility directory derived from the previous version.
5. Automatically compare DEX/resources and propose candidate mappings, but never auto-accept a guessed fingerprint without independent apply and runtime evidence.

## Correct group selectors
| Feature | Official selector | Scope |
|---|---|---|
| Custom/default/remembered playback speed | `Playback speed` | Custom speed, remembered/default speed and dialog button dependencies |
| Advanced/default/remembered video quality | `Video quality` | Advanced menu, remembered/default quality, dialog button and codec dependencies |
| Tap/slide/hide/precise-seek controls | `Seekbar` | All four dependent seekbar feature hooks |
| Seekbar colors | `Theme` | `SeekbarColorPatch`, shared Litho color hooks and resource mappings |

The previous seven-child-name probe did not use the real top-level catalog names. Those results are **not compatibility findings**. The corrected builder reads the four group selectors from the profile. All four parent groups currently declare compatibility only through 20.40.45; a target port is required rather than bypassing the cap.

## Update workflow
1. Verify downloaded stock APK package/version/ABI/SHA-256.
2. Load the prior feature profile and user-owned overlays.
3. Compare DEX and resources to generate candidate mapping report.
4. Probe exact parent groups in isolated worktrees; classify version-cap blocks separately from fingerprint/resource/build errors.
5. Port only changed target fingerprints, resource mappings and hook adapters.
6. Build an integration APK from groups which passed isolated and dependency checks.
7. Validate decoded DEX, resources, package, signer and update version.
8. Run playback and feature acceptance on a physical Android device.
9. Release only a same-package, same-signer, higher-version in-place update.

## Spoof playback validation
Separate alternate-client HTTP response, protobuf/playability parsing, Future/cache insertion, PlayerResponse hook entry, cache wait/result, protobuf field replacement, and actual media request/decode. Never log Authorization or Visitor ID values, nor media URLs. A successful client fetch is not a successful playback.

## Definition of done
A patch is complete only when its source, dependencies, resources, DEX injection and device behavior are checked. CI build success, static validation, installation/update success and runtime success remain separate states.


## Target DEX audit and port progress
The report-only stock DEX audit passed at Actions #9 / 49065182233. Candidate method identities for the official Playback speed family are stored in `compatibility/21.39.525/feature-profile.json`. Only that parent group's compatibility declaration is being ported for isolated testing. Other capped feature groups remain pending. APK 9948 has been built; the next update versionCode floor is 1561299949.


## Litho UPB target-specific compatibility
The 21.39.525 stock DEX audit (Actions #11 / 49066849970; 293,860 smali methods) found no occurrence of flag literal 45419603 / 0x2b50c53. The source overlay conditionally applies only this optional flag override when the matcher exists. It does not disable the remaining Litho filtering hooks. The next independent Playback speed probe will identify any further target-specific dependencies.


## GitHub Packages Gradle credential correction
Actions #68 confirmed the preflight HTTP requests for the pinned ReVanced Gradle plugin POM and JAR both returned 200, while Gradle did not resolve the same module and fell through to Maven Central (429). The recovery script now writes explicit `System.getenv("ORG_GRADLE_PROJECT_githubPackagesUsername")` and `System.getenv("ORG_GRADLE_PROJECT_githubPackagesPassword")` assignments into the `githubPackages` repository credentials block, retains preemptive Basic authentication, and validates both variables before invoking Gradle. This separates package access from Gradle credential propagation.
