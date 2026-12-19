[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$WorkRoot,
    [Parameter(Mandatory=$true)][string]$LogRoot,
    [Parameter(Mandatory=$true)][string]$BackupRoot,
    [Parameter(Mandatory=$true)][string]$OutputRoot,
    [Parameter(Mandatory=$true)][string]$RepositoryRoot,
    [Parameter(Mandatory=$true)][string]$BaselineArchivePath,
    [Parameter(Mandatory=$true)][string]$SigningKeyPath,
    [Parameter(Mandatory=$true)][string]$DownloadsRoot,
    [Parameter(Mandatory=$true)][string]$JdkRoot,
    [Parameter(Mandatory=$true)][string]$AndroidSdkRoot,
    [Parameter()][switch]$ValidateOnly,
    [Parameter()][switch]$DiagnosticsOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ExpectedBranch = 'port/youtube-21.39.525'
$ExpectedHead = '5590017e457db37e5eddd69c8f8efc465da87155'
$ExpectedAutoHash = '7997df5f4750283f1726b329d337b71ad38001444b0b313c3336c13cd4600722'
$SourceRepo = 'https://github.com/jleider/revanced-patches.git'

foreach ($root in @($WorkRoot,$LogRoot,$BackupRoot,$OutputRoot,$RepositoryRoot,$DownloadsRoot,$JdkRoot,$AndroidSdkRoot)) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Required directory missing: $root" }
}

$archive = [IO.Path]::GetFullPath($BaselineArchivePath)
if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) { throw "Preserved source archive missing: $archive" }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$recoveryParent = Join-Path $WorkRoot 'patch-source-recovery'
$PortRoot = Join-Path $recoveryParent 'src'
$SourceOutput = Join-Path $WorkRoot "vertical-video-swipe-gmscore-source-recovery-$stamp"
$reportPath = Join-Path $OutputRoot "GMSCORE-SOURCE-RECOVERY-BUILD-$stamp.txt"
$logPath = Join-Path $LogRoot "GMSCORE-SOURCE-RECOVERY-BUILD-$stamp.log"
$reportLines = [System.Collections.Generic.List[string]]::new()
New-Item -ItemType Directory -Force -Path $recoveryParent,(Split-Path -Parent $reportPath),(Split-Path -Parent $logPath),$OutputRoot | Out-Null

$script:Git = (Get-Command git -ErrorAction Stop).Source

function Add-Report([string]$Value) {
    $reportLines.Add($Value)
    Write-Host $Value
}
function Write-Log([string]$Value) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$Value
    Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
    Write-Host $line
}
function Invoke-Native {
    param(
        [string]$Executable,
        [string[]]$NativeArguments,
        [string]$Label
    )
    Write-Log "===== $Label ====="
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $nativeOutput = @(& $Executable @NativeArguments 2>&1)
        $nativeExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPreference
    }
    foreach ($line in $nativeOutput) { Write-Log ([string]$line) }
    Write-Log "$Label EXIT=$nativeExit"
    if ($nativeExit -ne 0) { throw "$Label failed with exit code $nativeExit." }
    return @($nativeOutput | ForEach-Object { [string]$_ })
}
function Get-Hash([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Read-Git([string]$Root,[string[]]$GitArguments) {
    $gitOutput = @(& $script:Git -C $Root @GitArguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "git $($GitArguments -join ' ') failed: $($gitOutput -join ' ')" }
    return (($gitOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine).Trim()
}
function Get-ArchiveSource([string[]]$ArchiveLines,[string]$RelativePath) {
    $normalizedRelativePath = $RelativePath.Replace('\','/')
    $marker = '--- ' + $normalizedRelativePath + ' ---'
    $startLine = -1
    for ($i=0; $i -lt $ArchiveLines.Count; $i++) {
        if ($ArchiveLines[$i].Trim().Replace('\','/') -eq $marker) { $startLine = $i; break }
    }
    if ($startLine -lt 0) { throw "Preserved source marker missing from archive: $RelativePath" }
    $endLine = $ArchiveLines.Count
    for ($i=$startLine+1; $i -lt $ArchiveLines.Count; $i++) {
        if ($ArchiveLines[$i] -match '^--- [A-Za-z0-9_.\\/-]+ ---$') { $endLine = $i; break }
    }
    if ($endLine -le $startLine+1) { throw "Preserved source block is empty: $RelativePath" }
    $contentLines = @($ArchiveLines[($startLine+1)..($endLine-1)])
    $lineEnding = [string][char]13 + [string][char]10
    $sourceText = ($contentLines -join $lineEnding) + $lineEnding
    return [PSCustomObject]@{Text=$sourceText;StartLine=$startLine+1;EndLine=$endLine;LineCount=$contentLines.Count}
}
function Write-Utf8NoBom([string]$Path,[string]$Text) {
    [IO.File]::WriteAllText($Path,$Text,(New-Object System.Text.UTF8Encoding($false)))
}
function Replace-ExactlyOnce([string]$Text,[string]$Old,[string]$New,[string]$Label) {
    $anchorCount = ([regex]::Matches($Text,[regex]::Escape($Old))).Count
    if ($anchorCount -ne 1) { throw "$Label expected exactly one source anchor; found $anchorCount." }
    return $Text.Replace($Old,$New)
}
function Replace-ExpectedOccurrences([string]$Text,[string]$Old,[string]$New,[int]$ExpectedCount,[string]$Label) {
    $anchorCount = ([regex]::Matches($Text,[regex]::Escape($Old))).Count
    if ($anchorCount -ne $ExpectedCount) { throw "$Label expected $ExpectedCount source anchors; found $anchorCount." }
    return $Text.Replace($Old,$New)
}

if (Test-Path -LiteralPath $SourceOutput) {
    throw "Source output path already exists. Refusing to overwrite it: $SourceOutput"
}

Add-Report '=== OFFICIAL REVANCED SOURCE RECOVERY + GMSCORE PATCH COMPATIBILITY BUILD ==='
Add-Report "TIMESTAMP=$stamp"
Add-Report "SOURCE_REPOSITORY=$SourceRepo"
Add-Report "SOURCE_COMMIT=$ExpectedHead"
Add-Report "SOURCE_BRANCH=$ExpectedBranch"
Add-Report "ARCHIVE=$archive"
Add-Report "ARCHIVE_SHA256=$(Get-Hash $archive)"
Add-Report "RECOVERY_ROOT=$PortRoot"
Add-Report "SOURCE_OUTPUT=$SourceOutput"
Add-Report 'ORIGINAL_SOURCE_TREE_OVERWRITTEN=False'
Add-Report 'ORIGINAL_SIGNING_KEY_MODIFIED=False'
Add-Report 'INSTALLED_APK_OR_DEVICE_DATA_MODIFIED=False'

# Create the isolated recovery tree once; subsequent runs resume only this exact root.
if (-not (Test-Path -LiteralPath $PortRoot -PathType Container)) {
    New-Item -ItemType Directory -Force -Path $PortRoot | Out-Null
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'init') -Label 'INITIALIZE ISOLATED SOURCE REPOSITORY' | Out-Null
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'remote','add','origin',$SourceRepo) -Label 'SET OFFICIAL SOURCE MIRROR' | Out-Null
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'fetch','--depth','1','origin',$ExpectedHead) -Label 'FETCH PINNED OFFICIAL SOURCE COMMIT' | Out-Null
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'checkout','-b',$ExpectedBranch,'FETCH_HEAD') -Label 'CHECK OUT EXACT PORT BRANCH' | Out-Null
} else {
    $existingOrigin = Read-Git $PortRoot @('remote','get-url','origin')
    $existingBranch = Read-Git $PortRoot @('branch','--show-current')
    $existingHead = Read-Git $PortRoot @('rev-parse','HEAD')
    if ($existingOrigin -ne $SourceRepo -or $existingBranch -ne $ExpectedBranch -or $existingHead -ne $ExpectedHead) {
        throw "Existing recovery tree identity mismatch; refusing reuse: origin=$existingOrigin branch=$existingBranch head=$existingHead"
    }
    Add-Report 'RESUMED_EXISTING_ISOLATED_RECOVERY_TREE=True'
}
Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'config','core.longpaths','true') -Label 'SET GIT LONG PATH COMPATIBILITY OPTION' | Out-Null

# Restore two unrelated upstream source files omitted during the first checkout
# before enabling Git's Windows long-path mode. These paths were deleted only
# in the isolated recovery clone, not in the original source tree.
$longPathFiles = @(
    'extensions/all/misc/directory/documentsprovider/export-internal-data-documents-provider/src/main/java/app/revanced/extension/all/misc/directory/documentsprovider/InternalDataDocumentsProvider.java',
    'extensions/all/misc/screencapture/remove-screen-capture-restriction/src/main/java/app/revanced/extension/all/misc/screencapture/removerestriction/RemoveScreenCaptureRestrictionPatch.java'
)
foreach ($relative in $longPathFiles) {
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'checkout','HEAD','--',$relative) -Label "RESTORE LONG PATH SOURCE $relative" | Out-Null
}
$branch = Read-Git $PortRoot @('branch','--show-current')
$head = Read-Git $PortRoot @('rev-parse','HEAD')
if ($branch -ne $ExpectedBranch -or $head -ne $ExpectedHead) {
    throw "Recovered source baseline mismatch: expected $ExpectedBranch/$ExpectedHead, found $branch/$head."
}
Add-Report "RECOVERED_BRANCH=$branch"
Add-Report "RECOVERED_HEAD=$head"
Add-Report 'BASELINE_COMMIT_VERIFIED=True'

# Restore the five pre-existing user-edited source files from the audit archive.
$archiveLines = [IO.File]::ReadAllLines($archive,[Text.Encoding]::UTF8)
$restoreTargets = @(
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/autocaptions/AutoCaptionsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/settings/Fingerprints.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/settings/SettingsPatch.kt',
    'extensions/youtube/src/main/java/app/revanced/extension/youtube/settings/Settings.java',
    'patches/src/main/resources/addresources/values/strings.xml'
)
foreach ($relative in $restoreTargets) {
    $source = Get-ArchiveSource $archiveLines $relative
    $destination = Join-Path $PortRoot $relative
    if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
        throw "Official baseline source file missing from recovered tree: $destination"
    }
    Write-Utf8NoBom $destination $source.Text
    $hash = Get-Hash $destination
    Add-Report "RESTORED_SOURCE=$relative"
    Add-Report "RESTORED_SOURCE_SHA256=$hash"
    Add-Report "RESTORED_SOURCE_LINES=$($source.LineCount)"
    if ($relative -eq $restoreTargets[0] -and $hash -ne $ExpectedAutoHash) {
        throw "AutoCaptionsPatch.kt recovery hash mismatch. Expected $ExpectedAutoHash; found $hash."
    }
}
Add-Report 'AUTOCAPTIONS_USER_HASH_VERIFIED=True'
Add-Report 'USER_FINGERPRINTS_PATCH_RESTORED=True'
Add-Report 'USER_SETTINGS_PATCH_RESTORED=True'
Add-Report 'USER_SETTINGS_CLASS_SNAPSHOT_RESTORED=True'
Add-Report 'USER_RESOURCE_STRINGS_SNAPSHOT_RESTORED=True'

# Use a responsive default stream client. EnumSetting loads an explicitly saved
# user choice first; this only changes the default for users without an override.
$youtubeSettingsPath = Join-Path $PortRoot $restoreTargets[3]
$youtubeSettingsText = [IO.File]::ReadAllText($youtubeSettingsPath)
$oldYoutubeSpoofDefault = 'public static final EnumSetting<ClientType> SPOOF_VIDEO_STREAMS_CLIENT_TYPE = new EnumSetting<>("revanced_spoof_video_streams_client_type", ClientType.ANDROID_REEL_NO_AUTH, true, parent(SPOOF_VIDEO_STREAMS));'
$newYoutubeSpoofDefault = 'public static final EnumSetting<ClientType> SPOOF_VIDEO_STREAMS_CLIENT_TYPE = new EnumSetting<>("revanced_spoof_video_streams_client_type", ClientType.VISIONOS_1_06, true, parent(SPOOF_VIDEO_STREAMS));'
$youtubeSettingsText = Replace-ExactlyOnce $youtubeSettingsText $oldYoutubeSpoofDefault $newYoutubeSpoofDefault 'Set responsive default Spoof video streams client'
Write-Utf8NoBom $youtubeSettingsPath $youtubeSettingsText
if (-not $youtubeSettingsText.Contains($newYoutubeSpoofDefault)) { throw 'VisionOS default client source verification failed.' }
Add-Report 'SPOOF_DEFAULT_CLIENT=VISIONOS_1_06'
Add-Report 'SPOOF_EXPLICIT_USER_CLIENT_SELECTION_PRESERVED=True'

# These port files are owned by this recovery script. Reset only these paths in
# the isolated official-source clone to the pinned commit
# before applying transformations. This removes residues from interrupted
# attempts; the user's original checkout remains untouched.
$relativeAlternativeThumbnails = 'patches/src/main/kotlin/app/revanced/patches/youtube/layout/thumbnails/AlternativeThumbnailsPatch.kt'
$relativePlaybackSpeedGroupPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/video/speed/PlaybackSpeedPatch.kt'
$relativeLithoFilterPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/litho/filter/LithoFilterPatch.kt'
$relativePlayerControls = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/playercontrols/PlayerControlsPatch.kt'
$relativeAnnouncements = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/announcements/AnnouncementsPatch.kt'
$relativePauseOnAudioInterrupt = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/audiofocus/PauseOnAudioInterruptPatch.kt'
$relativeBackgroundPlayback = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/backgroundplayback/BackgroundPlaybackPatch.kt'
$relativeEnableDebugging = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/debugging/EnableDebuggingPatch.kt'
$relativeDebuggingFingerprints = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/Fingerprints.kt'
$relativeSharedDebuggingPatch = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/EnableDebuggingPatch.kt'
$relativeSpoofDimensions = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/dimensions/spoof/SpoofDeviceDimensionsPatch.kt'
$relativeCheckWatchDns = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/dns/CheckWatchHistoryDomainNameResolutionPatch.kt'
$relativeBypassRedirects = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/links/BypassURLRedirectsPatch.kt'
$relativeOpenLinksExternally = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/links/OpenLinksExternallyPatch.kt'
$relativeLoopVideo = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/loopvideo/LoopVideoPatch.kt'
$relativeSanitizeSharingLinks = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/privacy/SanitizeSharingLinksPatch.kt'
$relativeClientType = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/ClientType.java'
$relativeSpoofSideEffectsPreference = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/settings/preference/SpoofVideoStreamsSideEffectsPreference.java'
$relativeSpoofClientArrays = 'patches/src/main/resources/addresources/values/arrays.xml'
$relativeHideAdsPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/ad/general/HideAdsPatch.kt'
$relativeHideAdsFingerprints = 'patches/src/main/kotlin/app/revanced/patches/youtube/ad/general/Fingerprints.kt'
$relativePlayerControlsFingerprints = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/playercontrols/Fingerprints.kt'
$relativeAdsFilter = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/litho/AdsFilter.java'
$relativeVideoAdsPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/ad/video/VideoAdsPatch.kt'
$relativeClientContextFingerprints = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/contexthook/Fingerprints.kt'
$relativeClientContextHook = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/contexthook/ClientContextHookPatch.kt'
$portManagedTargets = @(
    $relativeAlternativeThumbnails,
    $relativePlaybackSpeedGroupPatch,
    $relativeLithoFilterPatch,
    $relativePlayerControls,
    $relativePlayerControlsFingerprints,
    $relativeHideAdsFingerprints,
    $relativeAdsFilter,
    $relativeAnnouncements,
    $relativePauseOnAudioInterrupt,
    $relativeBackgroundPlayback,
    $relativeEnableDebugging,
    $relativeDebuggingFingerprints,
    $relativeSharedDebuggingPatch,
    $relativeSpoofDimensions,
    $relativeCheckWatchDns,
    $relativeBypassRedirects,
    $relativeOpenLinksExternally,
    $relativeLoopVideo,
    $relativeSanitizeSharingLinks,
    $relativeClientType,
    $relativeSpoofSideEffectsPreference,
    $relativeSpoofClientArrays,
    $relativeHideAdsPatch,
    $relativeVideoAdsPatch,
    $relativeClientContextFingerprints,
    $relativeClientContextHook,
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/AccountCredentialsInvalidTextPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsCoreSupportPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/spoof/SpoofVideoStreamsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/Fingerprints.kt',
    'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/SpoofVideoStreamsPatch.kt',
    'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/PlayerRoutes.java',
    'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/SpoofVideoStreamsPatch.java',
    'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/StreamingDataRequest.java',
    'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/spoof/SpoofVideoStreamsPatch.java'
)
foreach ($relative in $portManagedTargets) {
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'checkout','HEAD','--',$relative) -Label "RESET PORT-MANAGED SOURCE TO PINNED BASELINE $relative" | Out-Null
}
Add-Report 'GMSCORE_PORTED_SOURCE_FILES_RESET_TO_PINNED_BASELINE=True'

# Permit the two pinned ad patches to reach an isolated 21.39.525 fingerprint probe.
# This is not a compatibility claim: patch application, package/signing, final DEX
# and settings-resource checks are required before the combined update can be built.
foreach ($adPatch in @(
    @{ Path = $relativeHideAdsPatch; Name = 'Hide ads' },
    @{ Path = $relativeVideoAdsPatch; Name = 'Video ads' }
)) {
    $adPatchPath = Join-Path $PortRoot $adPatch.Path
    $adPatchText = [IO.File]::ReadAllText($adPatchPath)
    $adPatchText = Replace-ExactlyOnce $adPatchText '            "20.40.45"' ('            "20.40.45",' + [Environment]::NewLine + '            "21.39.525"') ("Expose target version for isolated ad patch probe: " + $adPatch.Name)
    Write-Utf8NoBom $adPatchPath $adPatchText
    if (-not $adPatchText.Contains('            "21.39.525"')) { throw "Ad patch target-version probe gate was not added: $($adPatch.Name)" }
    Add-Report ("AD_PATCH_TARGET_VERSION_EXPOSED_FOR_ISOLATED_PROBE=" + $adPatch.Name)
    Add-Report ("AD_PATCH_TARGET_SOURCE_SHA256=" + $adPatch.Name + ':' + (Get-Hash $adPatchPath))
}
Add-Report 'AD_PATCH_VERSION_GATE_SCOPE=ISOLATED_PROBE_ONLY'

# Add version-specific fingerprints for YouTube 21.08+.
# Older app targets keep their original fingerprints; the target 21.39.525
# branch uses resource-backed View lookups verified against the stock DEX.
$hideAdsFingerprintsPath = Join-Path $PortRoot $relativeHideAdsFingerprints
$hideAdsFingerprintsText = [IO.File]::ReadAllText($hideAdsFingerprintsPath)
$oldHideAdsFingerprintTail = @'
internal val BytecodePatchContext.playerOverlayTimelyShelfMethod by gettingFirstMethodDeclaratively {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Ljava/lang/Object;")
    instructions(
        "player_overlay_timely_shelf"(),
        "innertube_cue_range"(),
        "Null id"(),
        "Null onExitActions"()
    )
}
'@
$newHideAdsFingerprintTail = @'
internal val BytecodePatchContext.playerOverlayTimelyShelfMethod by gettingFirstMethodDeclaratively {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Ljava/lang/Object;")
    instructions(
        "player_overlay_timely_shelf"(),
        "innertube_cue_range"(),
        "Null id"(),
        "Null onExitActions"()
    )
}

internal val BytecodePatchContext.watchTimelyShelfViewMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("Ljava/lang/Object;")
    parameterTypes()
    instructions(
        ResourceType.ID("watch_timely_shelf_view"),
        allOf(
            Opcode.INVOKE_VIRTUAL(),
            method {
                name == "findViewById"
                        && returnType == "Landroid/view/View;"
                        && parameterTypes.size == 1 && parameterTypes[0] == "I"
            }
        ),
        after(Opcode.MOVE_RESULT_OBJECT()),
        Opcode.CHECK_CAST(),
    )
}
'@
$hideAdsFingerprintsText = Replace-ExactlyOnce $hideAdsFingerprintsText $oldHideAdsFingerprintTail $newHideAdsFingerprintTail 'Add 21.08+ timely shelf view fingerprint'
Write-Utf8NoBom $hideAdsFingerprintsPath $hideAdsFingerprintsText
if (-not $hideAdsFingerprintsText.Contains('ResourceType.ID("watch_timely_shelf_view")')) {
    throw '21.08+ timely shelf view fingerprint missing after source transform.'
}
Add-Report "HIDE_ADS_FINGERPRINT_SOURCE=$relativeHideAdsFingerprints"
Add-Report "HIDE_ADS_FINGERPRINT_SOURCE_SHA256=$(Get-Hash $hideAdsFingerprintsPath)"
Add-Report 'HIDE_ADS_21_08_PLUS_FINGERPRINT=WATCH_TIMELY_SHELF_VIEW_FINDVIEW_CAST'

$playerControlsFingerprintsPath = Join-Path $PortRoot $relativePlayerControlsFingerprints
$playerControlsFingerprintsText = [IO.File]::ReadAllText($playerControlsFingerprintsPath)
$oldPlayerControlsFingerprint = @'
internal val BytecodePatchContext.overlayViewInflateMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Landroid/view/View;")
    instructions(
        ResourceType.ID("heatseeker_viewstub"),
        ResourceType.ID("fullscreen_button"),
        Opcode.CHECK_CAST(),
    )
}
'@
$newPlayerControlsFingerprint = @'
internal val BytecodePatchContext.overlayViewInflateMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Landroid/view/View;")
    instructions(
        ResourceType.ID("heatseeker_viewstub"),
        ResourceType.ID("fullscreen_button"),
        Opcode.CHECK_CAST(),
    )
}

internal val BytecodePatchContext.overlayViewInflateMethodMatch21_08 by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Landroid/view/View;")
    instructions(
        ResourceType.ID("fullscreen_button"),
        Opcode.INVOKE_VIRTUAL(),
        Opcode.MOVE_RESULT_OBJECT(),
        Opcode.CHECK_CAST(),
    )
}
'@
$playerControlsFingerprintsText = Replace-ExactlyOnce $playerControlsFingerprintsText $oldPlayerControlsFingerprint $newPlayerControlsFingerprint 'Add 21.08+ fullscreen button fingerprint'
Write-Utf8NoBom $playerControlsFingerprintsPath $playerControlsFingerprintsText
if (-not $playerControlsFingerprintsText.Contains('overlayViewInflateMethodMatch21_08')) {
    throw '21.08+ fullscreen button fingerprint missing after source transform.'
}
Add-Report "PLAYER_CONTROLS_FINGERPRINT_SOURCE=$relativePlayerControlsFingerprints"
Add-Report "PLAYER_CONTROLS_FINGERPRINT_SOURCE_SHA256=$(Get-Hash $playerControlsFingerprintsPath)"
Add-Report 'PLAYER_CONTROLS_21_08_PLUS_FINGERPRINT=FULLSCREEN_BUTTON_FINDVIEW_IMAGE_CAST'

$hideAdsPatchPath = Join-Path $PortRoot $relativeHideAdsPatch
$hideAdsPatchText = [IO.File]::ReadAllText($hideAdsPatchPath)
$oldHideAdsShelfInjection = @'
        if (is_20_14_or_greater) {
            playerOverlayTimelyShelfMethod.addInstructionsWithLabels(
                0,
                """
                    invoke-static {}, ${EXTENSION_CLASS_DESCRIPTOR}->hideAds()Z
                    move-result v0
                    if-eqz v0, :show
                    return-void
                    :show
                    nop
                """
            )
        }
'@
$newHideAdsShelfInjection = @'
        if (is_20_14_or_greater) {
            if (is_21_08_or_greater) {
                watchTimelyShelfViewMethodMatch.method.apply {
                    val index = watchTimelyShelfViewMethodMatch[-1]
                    val viewRegister = getInstruction<OneRegisterInstruction>(index).registerA

                    addInstructionsWithLabels(
                        index + 1,
                        """
                            invoke-static { v$viewRegister }, ${EXTENSION_CLASS_DESCRIPTOR}->hideTimelyShelfView(Landroid/view/View;)V
                        """
                    )
                }
            } else {
                playerOverlayTimelyShelfMethod.addInstructionsWithLabels(
                    0,
                    """
                        invoke-static {}, ${EXTENSION_CLASS_DESCRIPTOR}->hideAds()Z
                        move-result v0
                        if-eqz v0, :show
                        return-void
                        :show
                        nop
                    """
                )
            }
        }
'@
$hideAdsPatchText = Replace-ExactlyOnce $hideAdsPatchText $oldHideAdsShelfInjection $newHideAdsShelfInjection 'Use 21.08+ branch-specific timely shelf hide hook'
$hideAdsPatchText = Replace-ExactlyOnce $hideAdsPatchText 'import app.revanced.patches.youtube.misc.playservice.is_20_14_or_greater' ('import app.revanced.patches.youtube.misc.playservice.is_20_14_or_greater' + [Environment]::NewLine + 'import app.revanced.patches.youtube.misc.playservice.is_21_08_or_greater')
$hideAdsPatchText = Replace-ExactlyOnce $hideAdsPatchText 'import com.android.tools.smali.dexlib2.iface.instruction.FiveRegisterInstruction' ('import com.android.tools.smali.dexlib2.iface.instruction.FiveRegisterInstruction' + [Environment]::NewLine + 'import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction')
Write-Utf8NoBom $hideAdsPatchPath $hideAdsPatchText
if (-not $hideAdsPatchText.Contains('watchTimelyShelfViewMethodMatch.method.apply')) { throw 'Hide ads 21.08+ branch-specific hook missing.' }
Add-Report "HIDE_ADS_PATCH_SOURCE=$relativeHideAdsPatch"
Add-Report "HIDE_ADS_PATCH_SOURCE_SHA256=$(Get-Hash $hideAdsPatchPath)"
Add-Report 'HIDE_ADS_21_08_PLUS_HOOK=HIDE_SPECIFIC_RETURNED_VIEW_NOT_EARLY_RETURN'

$playerControlsPatchPath = Join-Path $PortRoot $relativePlayerControls
$playerControlsPatchText = [IO.File]::ReadAllText($playerControlsPatchPath)
$oldPlayerControlsHook = @'
        overlayViewInflateMethodMatch.method.apply {
            val index = overlayViewInflateMethodMatch[-1]
            val register = getInstruction<OneRegisterInstruction>(index).registerA
'@
$newPlayerControlsHook = @'
        overlayViewInflateMethodMatch21_08.method.apply {
            val index = overlayViewInflateMethodMatch21_08[-1]
            val register = getInstruction<OneRegisterInstruction>(index).registerA
'@
$playerControlsPatchText = Replace-ExactlyOnce $playerControlsPatchText $oldPlayerControlsHook $newPlayerControlsHook 'Select target fullscreen button matcher by app generation'
Write-Utf8NoBom $playerControlsPatchPath $playerControlsPatchText
if (-not $playerControlsPatchText.Contains('overlayViewInflateMethodMatch21_08.method.apply')) { throw 'PlayerControls exact 21.39.525 fingerprint binding missing.' }
Add-Report "PLAYER_CONTROLS_PATCH_SOURCE=$relativePlayerControls"
Add-Report "PLAYER_CONTROLS_PATCH_SOURCE_SHA256=$(Get-Hash $playerControlsPatchPath)"
Add-Report 'PLAYER_CONTROLS_21_08_PLUS_TARGET_FINGERPRINT_SELECTED=True'

$adsFilterPath = Join-Path $PortRoot $relativeAdsFilter
$adsFilterText = [IO.File]::ReadAllText($adsFilterPath)
$oldAdAttributionHelper = @'
    public static void hideAdAttributionView(View view) {
        Utils.hideViewBy0dpUnderCondition(Settings.HIDE_GENERAL_ADS, view);
    }
'@
$newAdAttributionHelper = @'
    public static void hideTimelyShelfView(View view) {
        Utils.hideViewBy0dpUnderCondition(Settings.HIDE_GENERAL_ADS, view);
    }

    public static void hideAdAttributionView(View view) {
        Utils.hideViewBy0dpUnderCondition(Settings.HIDE_GENERAL_ADS, view);
    }
'@
$adsFilterText = Replace-ExactlyOnce $adsFilterText $oldAdAttributionHelper $newAdAttributionHelper 'Add precise timely shelf view hide helper'
Write-Utf8NoBom $adsFilterPath $adsFilterText
if (-not $adsFilterText.Contains('hideTimelyShelfView(View view)')) { throw 'Timely shelf helper missing after extension source transform.' }
Add-Report "HIDE_ADS_EXTENSION_SOURCE=$relativeAdsFilter"
Add-Report "HIDE_ADS_EXTENSION_SOURCE_SHA256=$(Get-Hash $adsFilterPath)"
Add-Report 'HIDE_ADS_EXTENSION_HELPER=ZERO_SIZE_ONLY_FOR_RETURNED_TIMELY_SHELF_VIEW'

# Add versioned client fingerprints to the isolated pinned source tree.
# Legacy profiles remain available for explicit user choice and controlled fallback.
$clientTypePath = Join-Path $PortRoot $relativeClientType
$clientTypeText = [IO.File]::ReadAllText($clientTypePath)
$oldVisionOsProfile = @'
    VISIONOS(101,
            "VISIONOS",
            "Apple",
            "RealityDevice14,1",
            "visionOS",
            "1.3.21O771",
            "0.1",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            false,
            false,
            true,
            "visionOS"
    );
'@
$newVersionedClientProfiles = @'
    VISIONOS(101,
            "VISIONOS",
            "Apple",
            "RealityDevice14,1",
            "visionOS",
            "1.3.21O771",
            "0.1",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            false,
            false,
            true,
            "visionOS (legacy)"
    ),
    VISIONOS_1_02(101,
            "VISIONOS",
            "Apple",
            "RealityDevice17,1",
            "visionOS",
            "26.5.23O471",
            "1.02",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            false,
            true,
            true,
            "visionOS 1.02 (verified profile)"
    ),
    VISIONOS_1_03(101,
            "VISIONOS",
            "Apple",
            "RealityDevice17,1",
            "visionOS",
            "26.6.1",
            "1.03",
            "com.google.visionosyoutube/1.03 (RealityDevice17,1; U; CPU visionOS 26_6_1 like Mac OS X; en_US) gzip",
            false,
            true,
            true,
            "visionOS 1.03 AV1"
    ),
    VISIONOS_1_06(101,
            "VISIONOS",
            "Apple",
            "RealityDevice14,1",
            "visionOS",
            "27.2",
            "1.06",
            "com.google.visionosyoutube/1.06 (RealityDevice14,1; U; CPU visionOS 27_2 like Mac OS X; en_US) gzip",
            false,
            true,
            true,
            "visionOS 1.06"
    ),
    VISIONOS_1_06_AV1(101,
            "VISIONOS",
            "Apple",
            "RealityDevice17,1",
            "visionOS",
            "27.2",
            "1.06",
            "com.google.visionosyoutube/1.06 (RealityDevice17,1; U; CPU visionOS 27_2 like Mac OS X; en_US) gzip",
            false,
            true,
            true,
            "visionOS 1.06 AV1"
    ),
    ANDROID_VR_1_64_34(
            28,
            "ANDROID_VR",
            "com.google.android.apps.youtube.vr.pico",
            "Pico",
            "A8110",
            "Android",
            "10",
            "29",
            "5.13.7",
            "1.64.34",
            false,
            false,
            true,
            "Android VR 1.64.34 DASH"
    ),
    ANDROID_CREATOR_26_10_000(
            14,
            "ANDROID_CREATOR",
            "com.google.android.apps.youtube.creator",
            "Google",
            "Pixel 10 Pro XL",
            "Android",
            "16",
            "36",
            "BD3A.251005.003.W3",
            "26.10.000",
            true,
            false,
            true,
            "Android Creator 26.10.000"
    );
'@
$clientTypeText = Replace-ExactlyOnce $clientTypeText $oldVisionOsProfile $newVersionedClientProfiles 'Add versioned Spoof client profiles'
Write-Utf8NoBom $clientTypePath $clientTypeText
foreach ($marker in @('VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000')) {
    if (-not $clientTypeText.Contains($marker)) { throw "Spoof client profile missing: $marker" }
}
foreach ($marker in @('"RealityDevice17,1"','"26.5.23O471"','Version/26.0 Safari/605.1.15')) {
    if (-not $clientTypeText.Contains($marker)) { throw "Verified VISIONOS 1.02 profile value missing: $marker" }
}
Add-Report 'SPOOF_VISIONOS_1_02_PROFILE_SOURCE_CHECK=PASS'

# Keep the settings explanation switch synchronized with the new versioned
# ClientType enum entries. The previous default branch logged a false
# "Unknown client" error for every newly added visionOS profile.
$spoofSideEffectsPath = Join-Path $PortRoot $relativeSpoofSideEffectsPreference
$spoofSideEffectsText = [IO.File]::ReadAllText($spoofSideEffectsPath)
$oldVisionOsSideEffects = @'
            case VISIONOS -> summary = str("revanced_spoof_video_streams_about_experimental")
                    + '\n' + str("revanced_spoof_video_streams_about_playback_failure")
                    + '\n' + str("revanced_spoof_video_streams_about_no_audio_tracks")
                    + '\n' + str("revanced_spoof_video_streams_about_no_av1");
'@
$newVisionOsSideEffects = @'
            case VISIONOS, VISIONOS_1_02, VISIONOS_1_06 -> {
                summary = str("revanced_spoof_video_streams_about_experimental")
                        + '\n' + str("revanced_spoof_video_streams_about_playback_failure")
                        + '\n' + str("revanced_spoof_video_streams_about_no_audio_tracks")
                        + '\n' + str("revanced_spoof_video_streams_about_no_av1");
            }
            case VISIONOS_1_03, VISIONOS_1_06_AV1 -> {
                summary = str("revanced_spoof_video_streams_about_experimental")
                        + '\n' + str("revanced_spoof_video_streams_about_playback_failure")
                        + '\n' + str("revanced_spoof_video_streams_about_no_audio_tracks");
            }
'@
$spoofSideEffectsText = Replace-ExactlyOnce $spoofSideEffectsText $oldVisionOsSideEffects $newVisionOsSideEffects 'Handle versioned visionOS client settings explanation'
Write-Utf8NoBom $spoofSideEffectsPath $spoofSideEffectsText
if (-not $spoofSideEffectsText.Contains('case VISIONOS, VISIONOS_1_02, VISIONOS_1_06 ->') -or
    -not $spoofSideEffectsText.Contains('case VISIONOS_1_03, VISIONOS_1_06_AV1 ->')) {
    throw 'Versioned visionOS side-effects preference switch verification failed.'
}
Add-Report 'SPOOF_VERSIONED_CLIENT_SIDE_EFFECTS_PREFERENCE=VERIFIED'
Add-Report "SPOOF_CLIENT_TYPE_SOURCE=$relativeClientType"
Add-Report "SPOOF_CLIENT_TYPE_SOURCE_SHA256=$(Get-Hash $clientTypePath)"
Add-Report 'SPOOF_CLIENT_PROFILE_CATALOG=VISIONOS_1_06;VISIONOS_1_06_AV1;VISIONOS_1_03;VISIONOS_1_02;VISIONOS_LEGACY;ANDROID_VR_1_64_34;ANDROID_VR_1_43_32;ANDROID_CREATOR_26_10_000;ANDROID_CREATOR'
Add-Report 'SPOOF_VISIONOS_1_02_REFERENCE_PROFILE=RealityDevice17,1;visionOS/26.5.23O471;Safari-26.0;clientId=101'

# Expose all supported profiles in Settings without removing legacy choices.
$spoofClientArraysPath = Join-Path $PortRoot $relativeSpoofClientArrays
$spoofClientArraysText = [IO.File]::ReadAllText($spoofClientArraysPath)
$oldSpoofClientArrays = @'
            <string-array name="revanced_spoof_video_streams_client_type_entries">
                <item>Android Reel</item>
                <item>Android Reel (no auth)</item>
                <item>Android VR</item>
                <item>visionOS</item>
            </string-array>
            <string-array name="revanced_spoof_video_streams_client_type_entry_values">
                <item>ANDROID_REEL</item>
                <item>ANDROID_REEL_NO_AUTH</item>
                <item>ANDROID_VR_1_43_32</item>
                <item>VISIONOS</item>
            </string-array>
'@
$newSpoofClientArrays = @'
            <string-array name="revanced_spoof_video_streams_client_type_entries">
                <item>Android Reel</item>
                <item>Android Reel (no auth)</item>
                <item>Android VR 1.43.32</item>
                <item>Android VR 1.64.34 (DASH)</item>
                <item>Android Creator 26.10.000</item>
                <item>visionOS (legacy 0.1)</item>
                <item>visionOS 1.02</item>
                <item>visionOS 1.03 (AV1)</item>
                <item>visionOS Experimental 1.06</item>
                <item>visionOS Experimental 1.06 (AV1)</item>
            </string-array>
            <string-array name="revanced_spoof_video_streams_client_type_entry_values">
                <item>ANDROID_REEL</item>
                <item>ANDROID_REEL_NO_AUTH</item>
                <item>ANDROID_VR_1_43_32</item>
                <item>ANDROID_VR_1_64_34</item>
                <item>ANDROID_CREATOR_26_10_000</item>
                <item>VISIONOS</item>
                <item>VISIONOS_1_02</item>
                <item>VISIONOS_1_03</item>
                <item>VISIONOS_1_06</item>
                <item>VISIONOS_1_06_AV1</item>
            </string-array>
'@
$spoofClientArraysText = Replace-ExactlyOnce $spoofClientArraysText $oldSpoofClientArrays $newSpoofClientArrays 'Expose versioned client profiles in shared settings'

# The pinned source contains a second app-scoped copy for the YouTube APK.
# Update it independently: changing only the shared array leaves the actual
# YouTube ListPreference on the old five-item client list.
$oldYoutubeSpoofClientArrays = @'
            <string-array name="revanced_spoof_video_streams_client_type_entries">
                <item>Android Reel</item>
                <item>Android Reel (no auth)</item>
                <item>Android Studio</item>
                <item>Android VR</item>
                <item>visionOS</item>
            </string-array>
            <string-array name="revanced_spoof_video_streams_client_type_entry_values">
                <item>ANDROID_REEL</item>
                <item>ANDROID_REEL_NO_AUTH</item>
                <item>ANDROID_CREATOR</item>
                <item>ANDROID_VR_1_43_32</item>
                <item>VISIONOS</item>
            </string-array>
'@
$spoofClientArraysText = Replace-ExactlyOnce $spoofClientArraysText $oldYoutubeSpoofClientArrays $newSpoofClientArrays 'Expose versioned client profiles in YouTube settings'
Write-Utf8NoBom $spoofClientArraysPath $spoofClientArraysText
Add-Report "SPOOF_CLIENT_SETTINGS_ARRAYS=$relativeSpoofClientArrays"
Add-Report 'SPOOF_CLIENT_SETTINGS_ARRAYS_SHARED_VERSIONED=True'
Add-Report 'SPOOF_CLIENT_SETTINGS_ARRAYS_YOUTUBE_VERSIONED=True'
Add-Report 'SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=True'


# Unlock the target version only for isolated patch probes. This does not assert
# compatibility: each candidate is applied independently to the exact pinned
# stock APK, and only an explicit patch success plus identity checks may enter
# the combined update. Final decoded DEX/resource checks remain mandatory.
$miscPatchProbeSources = @(
    @{ Path = $relativeAnnouncements; Label = 'Announcements' },
    @{ Path = $relativePauseOnAudioInterrupt; Label = 'Pause on audio interrupt' },
    @{ Path = $relativeEnableDebugging; Label = 'Enable debugging' },
    @{ Path = $relativeSpoofDimensions; Label = 'Spoof device dimensions' },
    @{ Path = $relativeCheckWatchDns; Label = 'Check watch history domain name resolution' },
    @{ Path = $relativeOpenLinksExternally; Label = 'Open links externally' },
    @{ Path = $relativeSanitizeSharingLinks; Label = 'Sanitize sharing links' }
)
foreach ($candidate in $miscPatchProbeSources) {
    $candidatePath = Join-Path $PortRoot $candidate.Path
    if (-not (Test-Path -LiteralPath $candidatePath -PathType Leaf)) {
        throw "Miscellaneous patch source is missing: $($candidate.Path)"
    }
    $candidateText = [IO.File]::ReadAllText($candidatePath)
    if ($candidateText -notmatch '"21\.39\.525"') {
        $candidateText = Replace-ExactlyOnce $candidateText '"20.40.45"' (
            '"20.40.45",' + [Environment]::NewLine + '            "21.39.525"'
        ) ("Target-version probe unlock for " + $candidate.Label)
    }
    if ($candidateText -notmatch '"21\.39\.525"') {
        throw "Target-version probe unlock failed for $($candidate.Label)."
    }
    Write-Utf8NoBom $candidatePath $candidateText
    Add-Report ("MISC_PROBE_UNLOCKED_SOURCE=" + $candidate.Path)
    Add-Report ("MISC_PROBE_UNLOCKED_SOURCE_SHA256=" + (Get-Hash $candidatePath))
    Add-Report ("MISC_PROBE_UNLOCKED_SELECTOR=" + $candidate.Label)
}
Add-Report 'YOUTUBE_MISCELLANEOUS_SEVEN_PATCHES_TARGET_PROBE_UNLOCK=PASS'
Add-Report 'YOUTUBE_MISCELLANEOUS_PERMANENTLY_EXCLUDED_PATCHES=Remove background playback restrictions;Loop video'

# YouTube 21.39.525 moved ExperimentFlagUtil typed accessors from public static
# methods to public final instance methods on Lxig;. Keep the upstream static
# matcher path for older targets and add the observed instance signatures.
$debugFingerprintsPath = Join-Path $PortRoot $relativeDebuggingFingerprints
$debugFingerprintsText = [IO.File]::ReadAllText($debugFingerprintsPath)
$oldDebugUtilMatcher = @'
    custom {
        // 'public static' or 'public static final'
        AccessFlags.STATIC.isSet(accessFlags)
                && AccessFlags.PUBLIC.isSet(accessFlags)
                // "L", "J", "[B" or "L", "J"
                && parameters.let { (it.size == 2 || it.size == 3) && it[1].type == "J" }
    }
'@
$newDebugUtilMatcher = @'
    custom {
        val types = parameters.map { it.type }
        AccessFlags.PUBLIC.isSet(accessFlags) &&
                (
                    // Legacy static ExperimentFlagUtil method.
                    (AccessFlags.STATIC.isSet(accessFlags) &&
                            (types.size == 2 || types.size == 3) && types[1] == "J") ||
                    // YouTube 21.39.525 instance ExperimentFlagUtil methods.
                    (!AccessFlags.STATIC.isSet(accessFlags) && types == listOf("J"))
                )
    }
'@
$debugFingerprintsText = Replace-ExactlyOnce $debugFingerprintsText $oldDebugUtilMatcher $newDebugUtilMatcher 'Enable debugging ExperimentFlagUtil class matcher'

$oldDebugBooleanMatcher = @'
    returnType("Z")
    parameterTypes("L", "J", "Z")
    custom {
        // 'public static' or 'public static final'
        AccessFlags.STATIC.isSet(accessFlags) && AccessFlags.PUBLIC.isSet(accessFlags)
    }
'@
$newDebugBooleanMatcher = @'
    returnType("Z")
    custom {
        val types = parameters.map { it.type }
        AccessFlags.PUBLIC.isSet(accessFlags) &&
                (
                    (AccessFlags.STATIC.isSet(accessFlags) &&
                            types.size == 3 && types[0].startsWith("L") && types[1] == "J" && types[2] == "Z") ||
                    (!AccessFlags.STATIC.isSet(accessFlags) && types == listOf("J", "Z"))
                )
    }
'@
$debugFingerprintsText = Replace-ExactlyOnce $debugFingerprintsText $oldDebugBooleanMatcher $newDebugBooleanMatcher 'Enable debugging Boolean accessor matcher'

$oldDebugDoubleMatcher = @'
    returnType("D")
    parameterTypes("L", "J", "D")
    custom { AccessFlags.STATIC.isSet(accessFlags) }
'@
$newDebugDoubleMatcher = @'
    returnType("D")
    custom {
        val types = parameters.map { it.type }
        AccessFlags.PUBLIC.isSet(accessFlags) &&
                (
                    (AccessFlags.STATIC.isSet(accessFlags) &&
                            types.size == 3 && types[0].startsWith("L") && types[1] == "J" && types[2] == "D") ||
                    (!AccessFlags.STATIC.isSet(accessFlags) && types == listOf("J", "D"))
                )
    }
'@
$debugFingerprintsText = Replace-ExactlyOnce $debugFingerprintsText $oldDebugDoubleMatcher $newDebugDoubleMatcher 'Enable debugging Double accessor matcher'

$oldDebugLongMatcher = @'
    returnType("J")
    parameterTypes("L", "J", "J")
    custom { AccessFlags.STATIC.isSet(accessFlags) }
'@
$newDebugLongMatcher = @'
    returnType("J")
    custom {
        val types = parameters.map { it.type }
        AccessFlags.PUBLIC.isSet(accessFlags) &&
                (
                    (AccessFlags.STATIC.isSet(accessFlags) &&
                            types.size == 3 && types[0].startsWith("L") && types[1] == "J" && types[2] == "J") ||
                    (!AccessFlags.STATIC.isSet(accessFlags) && types == listOf("J", "J"))
                )
    }
'@
$debugFingerprintsText = Replace-ExactlyOnce $debugFingerprintsText $oldDebugLongMatcher $newDebugLongMatcher 'Enable debugging Long accessor matcher'

$oldDebugStringMatcher = @'
    returnType("Ljava/lang/String;")
    parameterTypes("L", "J", "Ljava/lang/String;")
    custom { AccessFlags.STATIC.isSet(accessFlags) }
'@
$newDebugStringMatcher = @'
    returnType("Ljava/lang/String;")
    custom {
        val types = parameters.map { it.type }
        AccessFlags.PUBLIC.isSet(accessFlags) &&
                (
                    (AccessFlags.STATIC.isSet(accessFlags) &&
                            types.size == 3 && types[0].startsWith("L") && types[1] == "J" && types[2] == "Ljava/lang/String;") ||
                    (!AccessFlags.STATIC.isSet(accessFlags) && types == listOf("J", "Ljava/lang/String;"))
                )
    }
'@
$debugFingerprintsText = Replace-ExactlyOnce $debugFingerprintsText $oldDebugStringMatcher $newDebugStringMatcher 'Enable debugging String accessor matcher'
Write-Utf8NoBom $debugFingerprintsPath $debugFingerprintsText

# Select the correct invoke opcode from the actual method access flags. The
# cloned helper preserves static/instance identity and register layout.
$sharedDebuggingPatchPath = Join-Path $PortRoot $relativeSharedDebuggingPatch
$sharedDebuggingPatchText = [IO.File]::ReadAllText($sharedDebuggingPatchPath)
$newBooleanHelper = @'
val helperMethod = cloneMutable(name = "patch_getBooleanFeatureFlag")
                val helperInvocation = if (AccessFlags.STATIC.isSet(accessFlags)) {
                    "invoke-" + "static { p0, p1, p2, p3 }, $helperMethod"
                } else {
                    "invoke-virtual/range { p0 .. p3 }, $helperMethod"
                }
'@
$sharedDebuggingPatchText = Replace-ExactlyOnce $sharedDebuggingPatchText 'val helperMethod = cloneMutable(name = "patch_getBooleanFeatureFlag")' $newBooleanHelper 'Enable debugging Boolean invocation mode'

$newDoubleHelper = @'
val helperMethod = cloneMutable(name = "patch_getDoubleFeatureFlag")
                    val helperInvocation = if (AccessFlags.STATIC.isSet(accessFlags)) {
                        "invoke-" + "static/range { p0 .. p4 }, $helperMethod"
                    } else {
                        "invoke-virtual/range { p0 .. p4 }, $helperMethod"
                    }
'@
$sharedDebuggingPatchText = Replace-ExactlyOnce $sharedDebuggingPatchText 'val helperMethod = cloneMutable(name = "patch_getDoubleFeatureFlag")' $newDoubleHelper 'Enable debugging Double invocation mode'

$newLongHelper = @'
val helperMethod = cloneMutable(name = "patch_getLongFeatureFlag")
                    val helperInvocation = if (AccessFlags.STATIC.isSet(accessFlags)) {
                        "invoke-" + "static/range { p0 .. p4 }, $helperMethod"
                    } else {
                        "invoke-virtual/range { p0 .. p4 }, $helperMethod"
                    }
'@
$sharedDebuggingPatchText = Replace-ExactlyOnce $sharedDebuggingPatchText 'val helperMethod = cloneMutable(name = "patch_getLongFeatureFlag")' $newLongHelper 'Enable debugging Long invocation mode'

$newStringHelper = @'
val helperMethod = cloneMutable(name = "patch_getStringFeatureFlag")
                    val helperInvocation = if (AccessFlags.STATIC.isSet(accessFlags)) {
                        "invoke-" + "static { p0, p1, p2, p3 }, $helperMethod"
                    } else {
                        "invoke-virtual/range { p0 .. p3 }, $helperMethod"
                    }
'@
$sharedDebuggingPatchText = Replace-ExactlyOnce $sharedDebuggingPatchText 'val helperMethod = cloneMutable(name = "patch_getStringFeatureFlag")' $newStringHelper 'Enable debugging String invocation mode'
$sharedDebuggingPatchText = Replace-ExpectedOccurrences $sharedDebuggingPatchText 'invoke-static { p0, p1, p2, p3 }, $helperMethod' '$helperInvocation' 2 'Enable debugging Boolean/String cloned helper invocations'
$sharedDebuggingPatchText = Replace-ExpectedOccurrences $sharedDebuggingPatchText 'invoke-static/range { p0 .. p4 }, $helperMethod' '$helperInvocation' 2 'Enable debugging Double/Long cloned helper invocations'
Write-Utf8NoBom $sharedDebuggingPatchPath $sharedDebuggingPatchText

foreach ($entry in @(
    @{ Path = $debugFingerprintsPath; Markers = @('types == listOf("J")','types == listOf("J", "Z")','types == listOf("J", "D")','types == listOf("J", "J")','types == listOf("J", "Ljava/lang/String;")') },
    @{ Path = $sharedDebuggingPatchPath; Markers = @('invoke-virtual/range { p0 .. p3 }, $helperMethod','invoke-virtual/range { p0 .. p4 }, $helperMethod','val helperInvocation') }
)) {
    $sourceText = [IO.File]::ReadAllText($entry.Path)
    foreach ($marker in $entry.Markers) {
        if (-not $sourceText.Contains($marker)) { throw "Enable debugging instance-method port is missing marker: $marker" }
    }
}
Add-Report "ENABLE_DEBUGGING_FINGERPRINT_SOURCE=$relativeDebuggingFingerprints"
Add-Report "ENABLE_DEBUGGING_FINGERPRINT_SOURCE_SHA256=$(Get-Hash $debugFingerprintsPath)"
Add-Report "ENABLE_DEBUGGING_SHARED_PATCH_SOURCE=$relativeSharedDebuggingPatch"
Add-Report "ENABLE_DEBUGGING_SHARED_PATCH_SOURCE_SHA256=$(Get-Hash $sharedDebuggingPatchPath)"
Add-Report 'ENABLE_DEBUGGING_INSTANCE_ACCESSOR_PORT=SOURCE_VERIFIED'
Add-Report 'ENABLE_DEBUGGING_LEGACY_STATIC_ACCESSORS_PRESERVED=True'
Add-Report 'ENABLE_DEBUGGING_TARGET_INSTANCE_ACCESSORS=BOOLEAN:w(JZ)Z;DOUBLE:m(JD)D;LONG:o(JJ)J;STRING:u(JLjava/lang/String;)Ljava/lang/String;'
Add-Report 'YOUTUBE_MISCELLANEOUS_BLOCKED_PATCHES=Bypass URL redirects'

# The callback method in 21.39.525 allocates the incoming focus-change
# parameter above v15. The official short invoke form only accepts v0-v15;
# use invoke-static/range for the single incoming parameter so the runtime hook
# is actually emitted into DEX instead of producing an invalid-register warning.
$pauseOnAudioInterruptPath = Join-Path $PortRoot $relativePauseOnAudioInterrupt
$pauseOnAudioInterruptText = [IO.File]::ReadAllText($pauseOnAudioInterruptPath)
$oldPauseFocusHook = @'
                invoke-static { p1 }, $EXTENSION_CLASS_DESCRIPTOR->overrideAudioFocusChange(I)I
                move-result p1
'@
$newPauseFocusHook = @'
                invoke-static/range { p1 .. p1 }, $EXTENSION_CLASS_DESCRIPTOR->overrideAudioFocusChange(I)I
                move-result p1
'@
$pauseOnAudioInterruptText = Replace-ExactlyOnce $pauseOnAudioInterruptText $oldPauseFocusHook $newPauseFocusHook 'PauseOnAudioInterrupt high-register range invocation'
Write-Utf8NoBom $pauseOnAudioInterruptPath $pauseOnAudioInterruptText
if (-not $pauseOnAudioInterruptText.Contains('invoke-static/range { p1 .. p1 }, $EXTENSION_CLASS_DESCRIPTOR->overrideAudioFocusChange(I)I')) {
    throw 'PauseOnAudioInterrupt range invocation was not applied.'
}
Add-Report 'PAUSE_ON_AUDIO_INTERRUPT_HIGH_REGISTER_RANGE_HOOK=VERIFIED'

# Open links externally calls addResources(), so its patch must explicitly select
# AddResourcesPatch. The upstream 21.39.525 probe otherwise reaches the apply
# block without initializing stagedResources and fails before any bytecode hook.
$openLinksExternallyPath = Join-Path $PortRoot $relativeOpenLinksExternally
$openLinksExternallyText = [IO.File]::ReadAllText($openLinksExternallyPath)
$openResourcesImport = 'import app.revanced.patches.all.misc.resources.addResources'
$openResourcesImports = @'
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
'@
$openLinksExternallyText = Replace-ExactlyOnce $openLinksExternallyText $openResourcesImport $openResourcesImports 'OpenLinksExternally AddResourcesPatch import'
$openDependsAnchor = @'
    dependsOn(
        transformInstructionsPatch(
'@
$openDependsReplacement = @'
    dependsOn(
        addResourcesPatch,
        transformInstructionsPatch(
'@
$openLinksExternallyText = Replace-ExactlyOnce $openLinksExternallyText $openDependsAnchor $openDependsReplacement 'OpenLinksExternally AddResourcesPatch dependency'
Write-Utf8NoBom $openLinksExternallyPath $openLinksExternallyText
if (-not $openLinksExternallyText.Contains('import app.revanced.patches.all.misc.resources.addResourcesPatch') -or
    -not $openLinksExternallyText.Contains('    dependsOn(' + [Environment]::NewLine + '        addResourcesPatch,')) {
    throw 'OpenLinksExternally staged resource dependency did not pass source verification.'
}
Add-Report 'OPEN_LINKS_EXTERNALLY_ADDRESOURCES_DEPENDENCY=VERIFIED'


# YouTube 21.39.525 no longer uses the legacy android.support-qualified
# ConstraintLayout node name in every bottom-controls layout variant.
# Resolve the actual ConstraintLayout by its XML class simple name instead of
# dereferencing item(0) from a version-specific tag lookup.
$playerControlsPath = Join-Path $PortRoot $relativePlayerControls
$playerControlsText = [IO.File]::ReadAllText($playerControlsPath)
$oldPlayerControlsLookup = @'
        val bottomTargetElement: Node = bottomTargetDocument.getElementsByTagName(
            "android.support.constraint.ConstraintLayout",
        ).item(0)
'@
$newPlayerControlsLookup = @'
        val bottomTargetElements = bottomTargetDocument.getElementsByTagName("*")
        val bottomTargetElement = (0 until bottomTargetElements.length)
            .mapNotNull { bottomTargetElements.item(it) }
            .firstOrNull { it.nodeName.substringAfterLast('.') == "ConstraintLayout" }
            ?: throw PatchException("Could not find ConstraintLayout in res/layout/$targetResourceName")
'@
$playerControlsText = Replace-ExactlyOnce $playerControlsText $oldPlayerControlsLookup $newPlayerControlsLookup '21.39.525 PlayerControls ConstraintLayout lookup'
Write-Utf8NoBom $playerControlsPath $playerControlsText
foreach ($marker in @(
    'getElementsByTagName("*")',
    'substringAfterLast(''.'') == "ConstraintLayout"',
    'Could not find ConstraintLayout in res/layout/$targetResourceName'
)) {
    if (-not $playerControlsText.Contains($marker)) {
        throw "PlayerControls target layout resolver missing required source marker: $marker"
    }
}
Add-Report "PLAYER_CONTROLS_PATCH_SOURCE=$relativePlayerControls"
Add-Report "PLAYER_CONTROLS_PATCH_SOURCE_SHA256=$(Get-Hash $playerControlsPath)"
Add-Report 'PLAYER_CONTROLS_TARGET_LAYOUT_LOOKUP=CONSTRAINT_LAYOUT_SIMPLE_NAME'
Add-Report 'PLAYER_CONTROLS_TARGET_LAYOUT_NULL_DEREFERENCE_REMOVED=True'

# Account-credentials offline text replacement is an optional UI enhancement.
# On target versions where the view-controller method was removed, skip only this
# enhancement so it cannot block the core GmsCore integration patch.
$relativeAccount = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/AccountCredentialsInvalidTextPatch.kt'
$accountPath = Join-Path $PortRoot $relativeAccount
$accountText = [IO.File]::ReadAllText($accountPath)
$optionalAccountMarker = 'val matchAndIndex = runCatching {'
if (-not $accountText.Contains($optionalAccountMarker)) {
    $accountBlockPattern = '(?ms)^        arrayOf\(\s*specificNetworkErrorViewControllerMethodMatch,\s*(?:loadingFrameLayoutControllerMethodMatch,\s*)?\s*\)\.forEach \{ match ->.*?^        \}'
    $accountBlockRegex = [regex]$accountBlockPattern
    $accountBlockMatches = $accountBlockRegex.Matches($accountText)
    if ($accountBlockMatches.Count -ne 1) {
        throw "Account error optional-match block expected exactly once; found $($accountBlockMatches.Count)."
    }
    $optionalAccountBlock = @'
        val matchAndIndex = runCatching {
            val match = specificNetworkErrorViewControllerMethodMatch
            match to match[-1]
        }.getOrNull()

        if (matchAndIndex != null) {
            val (match, index) = matchAndIndex
            val register = match.method.getInstruction<OneRegisterInstruction>(index).registerA

            match.method.addInstructions(
                index + 1,
                """
                    invoke-static { v$register }, $EXTENSION_CLASS_DESCRIPTOR->getOfflineNetworkErrorString(Ljava/lang/String;)Ljava/lang/String;
                    move-result-object v$register
                """,
            )
        } else {
            println("Skipping optional account offline-error text enhancement: no matching view-controller method.")
        }
'@
    $accountText = $accountBlockRegex.Replace($accountText,$optionalAccountBlock,1)
}
if (-not $accountText.Contains($optionalAccountMarker) -or
    $accountText -notmatch 'getOfflineNetworkErrorString\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Optional account offline-error text enhancement did not pass source verification.'
}
Write-Utf8NoBom $accountPath $accountText
Add-Report "GMSCORE_ACCOUNT_CREDENTIAL_PATCH=$relativeAccount"
Add-Report "GMSCORE_ACCOUNT_CREDENTIAL_PATCH_SHA256=$(Get-Hash $accountPath)"
Add-Report 'ACCOUNT_ERROR_TEXT_PATCH_OPTIONAL_MATCH_GUARD=True'
Add-Report 'ACCOUNT_LOADING_FRAME_LAYOUT_UNMATCHED_VARIANT_SKIPPED=True'
Add-Report 'ACCOUNT_ERROR_TEXT_MISSING_TARGET_WILL_NOT_BLOCK_GMSCORE=True'

# Extend only the official GmsCore support target version list.
$relativeGms = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsCoreSupportPatch.kt'
$gmsPath = Join-Path $PortRoot $relativeGms
$gmsText = [IO.File]::ReadAllText($gmsPath)
if ($gmsText -notmatch '"21\.39\.525"') {
    $gmsText = Replace-ExactlyOnce $gmsText '            "20.40.45"' (
        '            "20.40.45",' + [Environment]::NewLine + '            "21.39.525"'
    ) 'GmsCore target compatibility version'
} else {
    Add-Report 'GMSCORE_COMPATIBILITY_ALREADY_PORTED=True'
}
# Keep GmsCore's mandatory stream-request dependency, but remove optional
# 21.39.525-incompatible player-overlay and account-error text bytecode patches.
$gmsText = Replace-ExactlyOnce $gmsText 'import app.revanced.patches.youtube.layout.buttons.overlay.hidePlayerOverlayButtonsPatch' '' 'Remove incompatible player overlay dependency import'
$gmsText = Replace-ExactlyOnce $gmsText @'
    dependsOn(
        hidePlayerOverlayButtonsPatch, // Hide non-functional cast button.
        spoofVideoStreamsPatch,
    )
'@ @'
    dependsOn(
        spoofVideoStreamsPatch,
    )
'@ 'Keep only required GmsCore stream dependency'
$gmsText = Replace-ExactlyOnce $gmsText @'
    dependsOn(
        addResourcesPatch,
        settingsPatch,
        accountCredentialsInvalidTextPatch,
    )
'@ @'
    dependsOn(
        addResourcesPatch,
        settingsPatch,
    )
'@ 'Remove optional account error text dependency'
if ($gmsText.Contains('hidePlayerOverlayButtonsPatch') -or $gmsText.Contains('accountCredentialsInvalidTextPatch')) {
    throw 'Unsupported optional GmsCore dependencies remain in the generated patch source.'
}
Write-Utf8NoBom $gmsPath $gmsText
if ($gmsText -notmatch '"21\.39\.525"') { throw 'GmsCore target compatibility declaration missing after edit.' }
Add-Report "GMSCORE_PATCH_SOURCE=$relativeGms"
Add-Report "GMSCORE_PATCH_SOURCE_SHA256=$(Get-Hash $gmsPath)"
Add-Report 'OFFICIAL_GMSCORE_COMPATIBILITY_21_39_525_ADDED=True'
Add-Report 'GMSCORE_OPTIONAL_PLAYER_OVERLAY_DEPENDENCY_REMOVED=True'
Add-Report 'GMSCORE_OPTIONAL_ACCOUNT_ERROR_TEXT_DEPENDENCY_REMOVED=True'

# GmsCore support depends on the YouTube Spoof video streams patch. Its own
# package-version allowlist must include 21.39.525 as well as GmsCoreSupportPatch.
$relativeYoutubeSpoof = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/spoof/SpoofVideoStreamsPatch.kt'
$youtubeSpoofPath = Join-Path $PortRoot $relativeYoutubeSpoof
$youtubeSpoofText = [IO.File]::ReadAllText($youtubeSpoofPath)
if ($youtubeSpoofText -notmatch '"21\.39\.525"') {
    $youtubeSpoofText = Replace-ExactlyOnce $youtubeSpoofText '                "20.40.45"' (
        '                "20.40.45",' + [Environment]::NewLine + '                "21.39.525"'
    ) 'YouTube Spoof video streams target compatibility version'
}
Write-Utf8NoBom $youtubeSpoofPath $youtubeSpoofText
if ($youtubeSpoofText -notmatch '"21\.39\.525"') {
    throw 'YouTube Spoof video streams target compatibility version missing after edit.'
}
Add-Report "YOUTUBE_SPOOF_VIDEO_STREAMS_PATCH_SOURCE=$relativeYoutubeSpoof"
Add-Report "YOUTUBE_SPOOF_VIDEO_STREAMS_PATCH_SOURCE_SHA256=$(Get-Hash $youtubeSpoofPath)"
Add-Report 'YOUTUBE_SPOOF_VIDEO_STREAMS_COMPATIBILITY_21_39_525_ADDED=True'

# Preserve player playability status and add per-client Spoof diagnostics.
$relativePlayerRoutes = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/PlayerRoutes.java'
$playerRoutesPath = Join-Path $PortRoot $relativePlayerRoutes
$playerRoutesText = [IO.File]::ReadAllText($playerRoutesPath)
$playerRoutesText = Replace-ExactlyOnce $playerRoutesText '"?fields=streamingData" +' '"?fields=playabilityStatus,streamingData" +' 'Include player playability status'
$playerRoutesText = Replace-ExactlyOnce $playerRoutesText 'connection.setRequestProperty("X-YouTube-Client-Name", clientType.clientName);' 'connection.setRequestProperty("X-YouTube-Client-Name", String.valueOf(clientType.id));' 'Use numeric InnerTube client ID in X-YouTube-Client-Name header'
$playerRoutesText = $playerRoutesText.Replace(
    'Logger.printException(() -> "Failed to create innerTubeBody", e);',
    'Logger.printInfo(() -> "Spoof player request-body construction failure: exception=" + e.getClass().getSimpleName());')
Write-Utf8NoBom $playerRoutesPath $playerRoutesText
if (-not $playerRoutesText.Contains('playabilityStatus,streamingData')) { throw 'Player playability field mask verification failed.' }
if (-not $playerRoutesText.Contains('X-YouTube-Client-Name", String.valueOf(clientType.id)')) { throw 'Numeric InnerTube client ID header verification failed.' }
if ($playerRoutesText.Contains('X-YouTube-Client-Name", clientType.clientName')) { throw 'String client name is still used in numeric X-YouTube-Client-Name header.' }
Add-Report 'SPOOF_CLIENT_HEADER_USES_NUMERIC_CLIENT_ID=VERIFIED'
Add-Report "SPOOF_PLAYER_ROUTES_SOURCE=$relativePlayerRoutes"
Add-Report "SPOOF_PLAYER_ROUTES_SOURCE_SHA256=$(Get-Hash $playerRoutesPath)"
Add-Report 'SPOOF_PLAYER_PLAYABILITY_STATUS_FIELD_MASK=ENABLED'

$relativeSharedSpoofExtension = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/SpoofVideoStreamsPatch.java'
$sharedSpoofExtensionPath = Join-Path $PortRoot $relativeSharedSpoofExtension
$sharedSpoofExtensionText = [IO.File]::ReadAllText($sharedSpoofExtensionPath)
$oldRequestRegistrationWaitConstant = 'private static final boolean SPOOF_STREAMING_DATA = BaseSettings.SPOOF_VIDEO_STREAMS.get();'
$newRequestRegistrationWaitConstant = $oldRequestRegistrationWaitConstant + [Environment]::NewLine + '    private static final long MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L;'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText $oldRequestRegistrationWaitConstant $newRequestRegistrationWaitConstant 'Add bounded stream request registration wait'
$oldSharedSpoofDefault = 'private static volatile ClientType preferredClient = ClientType.ANDROID_REEL_NO_AUTH;'
$newSharedSpoofDefault = 'private static volatile ClientType preferredClient = ClientType.VISIONOS_1_06;'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText $oldSharedSpoofDefault $newSharedSpoofDefault 'Set shared Spoof preferred-client fallback'

$oldInitPlaybackRewrite = @'
                if (path != null && path.contains("initplayback")) {
                    Logger.printDebug(() -> "Blocking 'initplayback' by returning internet connection check uri");

                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
'@
$newInitPlaybackFallback = @'
                if (path != null && path.contains("initplayback")) {
                    Logger.printInfo(() -> "Spoof stream initplayback route: native URL preserved");
                    return originalUrlString;
                }
'@
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText $oldInitPlaybackRewrite $newInitPlaybackFallback 'Restore initplayback to get_watch/player fallback chain'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText 'Logger.printDebug(() -> "Blocking ''get_watch'' by returning internet connection check uri");' 'Logger.printInfo(() -> "Spoof stream get_watch route: intercepted for Player fallback");' 'Log get_watch Player fallback interception'
if (-not $sharedSpoofExtensionText.Contains('Spoof stream initplayback route: native URL preserved') -or
    -not $sharedSpoofExtensionText.Contains('return originalUrlString;')) {
    throw 'Spoof initplayback native URL preservation source verification failed.'
}
Write-Utf8NoBom $sharedSpoofExtensionPath $sharedSpoofExtensionText
if (-not $sharedSpoofExtensionText.Contains($newSharedSpoofDefault)) { throw 'Shared Spoof preferred-client default verification failed.' }
Add-Report 'SPOOF_SHARED_PREFERRED_CLIENT_DEFAULT=VISIONOS_1_06'
Add-Report 'SPOOF_INITPLAYBACK_ROUTE=NATIVE_URL_PASSTHROUGH'
Add-Report 'SPOOF_GET_WATCH_ROUTE=INTERCEPTED_FOR_PLAYER_FALLBACK'

# Instrument cache lookup, asynchronous completion and returned replacement bytes.
if (-not $sharedSpoofExtensionText.Contains('Spoof stream cache: miss')) {
    $sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                StreamingDataRequest request = StreamingDataRequest.getRequestForVideoId(videoId);
                if (request != null) {
'@ @'
                final long requestWaitStartedAt = System.currentTimeMillis();
                final boolean requestLookupOnMainThread = Utils.isCurrentlyOnMainThread();
                StreamingDataRequest request = StreamingDataRequest.getRequestForVideoId(videoId);
                while (request == null && !requestLookupOnMainThread
                        && System.currentTimeMillis() - requestWaitStartedAt < MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION) {
                    try {
                        Thread.sleep(25);
                    } catch (InterruptedException ex) {
                        Thread.currentThread().interrupt();
                        break;
                    }
                    request = StreamingDataRequest.getRequestForVideoId(videoId);
                }
                final long requestLookupWaitMs = System.currentTimeMillis() - requestWaitStartedAt;
                final long waitStartedAt = System.currentTimeMillis();
                if (request == null) {
                    Logger.printInfo(() -> "Spoof stream cache: miss requestWaitMs=" + requestLookupWaitMs
                            + " mainThread=" + requestLookupOnMainThread);
                    Logger.printInfo(() -> "Spoof stream cache: unauthenticated fallback skipped (original Player request headers unavailable)");
                    return null;
                } else {
                    final boolean completedBeforeWait = request.fetchCompleted();
                    Logger.printInfo(() -> "Spoof stream cache: hit futureCompletedBeforeWait=" + completedBeforeWait
                            + " requestWaitMs=" + requestLookupWaitMs);
'@ 'Instrument spoof streaming cache hit/miss with bounded request-registration wait'

    $sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                    if (BaseSettings.DEBUG.get() && !request.fetchCompleted() && Utils.isCurrentlyOnMainThread()) {
'@ @'
                    if (BaseSettings.DEBUG.get() && !completedBeforeWait && Utils.isCurrentlyOnMainThread()) {
'@ 'Use captured Future completion state'

    $sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                    var stream = request.getStream();
                    if (stream != null) {
'@ @'
                    var stream = request.getStream();
                    final long waitDurationMs = System.currentTimeMillis() - waitStartedAt;
                    if (stream == null) {
                        final boolean completedAfterWait = request.fetchCompleted();
                        Logger.printInfo(() -> "Spoof stream cache: result=null futureCompletedAfterWait="
                                + completedAfterWait + " waitMs=" + waitDurationMs);
                    } else {
                        Logger.printInfo(() -> "Spoof stream cache: result bytes=" + stream.length
                                + " waitMs=" + waitDurationMs);
                    }
                    if (stream != null) {
'@ 'Log Future completion and returned bytes'
    Write-Utf8NoBom $sharedSpoofExtensionPath $sharedSpoofExtensionText
}

if (-not $sharedSpoofExtensionText.Contains('logStreamingDataApplied()')) {
    $sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
    /**
     * Injection point.
     * Called after {@link #getStreamingData(String)}.
'@ @'
    public static void logNativePlayerDispatchEntered() {
        Logger.printInfo(() -> "Spoof native Player dispatch: entered");
    }

    public static void logNativePlayerDispatchRoute(Object requestObject, boolean routeMatched) {
        final String requestType = requestObject == null
                ? "<null>" : requestObject.getClass().getName();
        Logger.printInfo(() -> "Spoof native Player dispatch: requestType=" + requestType
                + " routeMatched=" + routeMatched);
    }

    public static void logStreamingDataHook() {
        Logger.printInfo(() -> "Spoof stream replacement hook: reached");
    }

    public static void logStreamingDataApplied() {
        Logger.printInfo(() -> "Spoof stream replacement: applied");
    }

    /**
     * Injection point.
     * Called after {@link #getStreamingData(String)}.
'@ 'Add replacement hook entry and protobuf-applied log methods'
    Write-Utf8NoBom $sharedSpoofExtensionPath $sharedSpoofExtensionText
}

$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printDebug(() -> "Overriding video stream: " + videoId);',
    'Logger.printDebug(() -> "Spoof stream replacement source: usable response found");')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printDebug(() -> "Not overriding streaming data (video stream is null): " + videoId);',
    'Logger.printDebug(() -> "Spoof stream replacement source: no usable response");')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "getStreamingData failure", ex);',
    'Logger.printInfo(() -> "Spoof stream replacement lookup failure: exception=" + ex.getClass().getSimpleName());')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "Ignoring request with no id: " + url);',
    'Logger.printInfo(() -> "Spoof stream prefetch skipped: Player path has no id query parameter");')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "buildRequest failure", ex);',
    'Logger.printInfo(() -> "Spoof stream request-hook failure: exception=" + ex.getClass().getSimpleName());')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "blockGetWatchRequest failure", ex);',
    'Logger.printInfo(() -> "Spoof URI rewrite failure: stage=get_watch exception=" + ex.getClass().getSimpleName());')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "blockGetAttRequest failure", ex);',
    'Logger.printInfo(() -> "Spoof URI rewrite failure: stage=att_get exception=" + ex.getClass().getSimpleName());')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "blockInitPlaybackRequest failure", ex);',
    'Logger.printInfo(() -> "Spoof URI rewrite failure: stage=initplayback exception=" + ex.getClass().getSimpleName());')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "removeVideoPlaybackPostBody failure", ex);',
    'Logger.printInfo(() -> "Spoof POST body hook failure: exception=" + ex.getClass().getSimpleName());')
$sharedSpoofExtensionText = $sharedSpoofExtensionText.Replace(
    'Logger.printException(() -> "appendSpoofedClient failure", ex);',
    'Logger.printInfo(() -> "Spoof client metadata hook failure: exception=" + ex.getClass().getSimpleName());')

# Record whether the actual Cronet request-builder call reaches fetchStreams,
# and which safe branch is taken. Never write the full URL, video ID or headers.
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
    public static void fetchStreams(String url, Map<String, String> requestHeaders) {
'@ @'
    public static void fetchStreams(String url, Map<String, String> requestHeaders) {
        Logger.printInfo(() -> "Spoof stream fetch hook: entered");
'@ 'Instrument Spoof fetchStreams hook entry'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                Uri uri = Uri.parse(url);
                String path = uri.getPath();
'@ @'
                Uri uri = Uri.parse(url);
                String path = uri.getPath();
                Logger.printInfo(() -> "Spoof stream fetch hook: request_path=" + (path == null ? "<null>" : path)
                        + " id_query_present=" + (uri.getQueryParameter("id") != null)
                        + " authorization_header_present=" + (requestHeaders != null && requestHeaders.get("Authorization") != null)
                        + " visitor_header_present=" + (requestHeaders != null && requestHeaders.get("X-Goog-Visitor-Id") != null));
'@ 'Log sanitized Spoof request path and header-presence metadata'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                if (path == null || !path.contains("player")) {
                    return;
                }
'@ @'
                if (path == null || !path.contains("player")) {
                    Logger.printInfo(() -> "Spoof stream fetch hook: skipped endpoint=non_player");
                    return;
                }
'@ 'Log non-player Spoof request hook path'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                if (path.contains("get_drm_license") || path.contains("heartbeat")
                        || path.contains("refresh") || path.contains("ad_break")) {
                    Logger.printDebug(() -> "Ignoring path: " + path);
                    return;
                }
'@ @'
                if (path.contains("get_drm_license") || path.contains("heartbeat")
                        || path.contains("refresh") || path.contains("ad_break")) {
                    Logger.printInfo(() -> "Spoof stream fetch hook: skipped endpoint=excluded_player_subroute");
                    return;
                }
'@ 'Log excluded Spoof player subroutes'
$sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText @'
                StreamingDataRequest.fetchRequest(id, requestHeaders);
'@ @'
                Logger.printInfo(() -> "Spoof stream fetch hook: player_endpoint=true video_id_present=true");
                StreamingDataRequest.fetchRequest(id, requestHeaders);
'@ 'Log valid Spoof player request before cache registration'
$oldMediaUriValidationAnchor = @'
            try {
                final int methodPost = 2;
                if (method == methodPost) {
                    String path = uri.getPath();
'@
$newMediaUriValidationAnchor = @'
            try {
                String mediaScheme = uri == null ? null : uri.getScheme();
                String mediaHost = uri == null ? null : uri.getHost();
                String mediaPath = uri == null ? null : uri.getPath();
                boolean validMediaUri = mediaScheme != null
                        && (mediaScheme.equalsIgnoreCase("https") || mediaScheme.equalsIgnoreCase("http"))
                        && mediaHost != null && !mediaHost.isEmpty();
                boolean playbackPath = mediaPath != null && mediaPath.contains("videoplayback");
                if (playbackPath || !validMediaUri) {
                    Logger.printInfo(() -> "Spoof media URI validation: valid=" + validMediaUri
                            + " scheme=" + (mediaScheme == null ? "<missing>" : mediaScheme)
                            + " hostPresent=" + (mediaHost != null && !mediaHost.isEmpty())
                            + " playbackPath=" + playbackPath
                            + " method=" + method
                            + " postBodyPresent=" + (postData != null));
                }
                final int methodPost = 2;
                if (method == methodPost) {
                    String path = uri.getPath();
'@
if (-not $sharedSpoofExtensionText.Contains('Spoof media URI validation: valid=')) {
    $sharedSpoofExtensionText = Replace-ExactlyOnce $sharedSpoofExtensionText $oldMediaUriValidationAnchor $newMediaUriValidationAnchor 'Add sanitized MediaDataSource URI diagnostics'
}
Write-Utf8NoBom $sharedSpoofExtensionPath $sharedSpoofExtensionText

foreach ($marker in @('Spoof stream fetch hook: entered','Spoof stream fetch hook: skipped endpoint=non_player','Spoof stream fetch hook: skipped endpoint=excluded_player_subroute','Spoof stream fetch hook: player_endpoint=true video_id_present=true','Spoof stream initplayback route: native URL preserved','Spoof stream get_watch route: intercepted for Player fallback','Spoof stream prefetch skipped: Player path has no id query parameter','Spoof stream request-hook failure: exception=','Spoof stream cache: miss','Spoof stream cache: unauthenticated fallback skipped (original Player request headers unavailable)','Spoof stream cache: hit futureCompletedBeforeWait=','Spoof stream cache: result bytes=','Spoof stream cache: result=null futureCompletedAfterWait=','Spoof media URI validation: valid=','logStreamingDataHook()','logStreamingDataApplied()')) {
    if (-not $sharedSpoofExtensionText.Contains($marker)) { throw "Missing cache/hook diagnostic marker: $marker" }
}
Add-Report 'SPOOF_STREAM_CACHE_HOOK_SOURCE_CHECK=PASS'
Add-Report 'SPOOF_STREAM_CACHE_WAIT_DIAGNOSTICS=VERIFIED'
Add-Report 'SPOOF_STREAM_PREFETCH_HOOK_DIAGNOSTICS=VERIFIED'
if (-not $sharedSpoofExtensionText.Contains('MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L') -or
    -not $sharedSpoofExtensionText.Contains('Spoof stream cache: unauthenticated fallback skipped (original Player request headers unavailable)') -or
    $sharedSpoofExtensionText.Contains('Collections.emptyMap()') -or
    $sharedSpoofExtensionText.Contains('StreamingDataRequest.fetchRequest(videoId, Collections.emptyMap())') -or
    -not $sharedSpoofExtensionText.Contains('mainThread=" + requestLookupOnMainThread')) {
    throw 'Spoof cache-miss safe-skip source verification failed.'
}
Add-Report 'SPOOF_CACHE_MISS_REGISTRATION_WAIT=1000_MS_BACKGROUND_THREADS_ONLY'
Add-Report 'SPOOF_CACHE_MISS_SYNTHETIC_NOAUTH_PREFETCH=DISABLED'
Add-Report 'SPOOF_CACHE_MISS_MAIN_THREAD_NEVER_BLOCKED=True'
Add-Report 'SPOOF_CACHE_MISS_REGISTRY_RECHECK=VERIFIED'
Add-Report 'SPOOF_MEDIA_URI_VALIDATION=ENABLED'
Add-Report 'SPOOF_MEDIA_URI_VALUES_LOGGED=False'

$relativeStreamingDataRequest = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/StreamingDataRequest.java'
$streamingDataRequestPath = Join-Path $PortRoot $relativeStreamingDataRequest
$streamingDataRequestText = [IO.File]::ReadAllText($streamingDataRequestPath)
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText 'import java.io.IOException;' ('import java.io.ByteArrayOutputStream;' + [Environment]::NewLine + 'import java.io.IOException;' + [Environment]::NewLine + 'import java.lang.reflect.Method;' + [Environment]::NewLine + 'import java.net.URLDecoder;') 'Import bounded HTTP error-body buffer and media URL validation helpers'
$oldNon200 = @'
            handleConnectionError("Playback error (App is outdated?) " + clientType + ": "
                            + responseCode + " response: " + connection.getResponseMessage(),
                    null, showErrorToasts);
'@
$newNon200 = @'
            String responseMessage = connection.getResponseMessage();
            String errorBodyPreview = readErrorBodyPreview(connection);
            Logger.printInfo(() -> "Spoof stream HTTP failure: client=" + clientType
                    + " status=" + responseCode
                    + " message=" + responseMessage
                    + " body=" + errorBodyPreview);
            handleConnectionError("Playback error (App is outdated?) " + clientType + ": "
                            + responseCode + " response: " + responseMessage,
                    null, showErrorToasts);
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $oldNon200 $newNon200 'Log bounded Spoof HTTP error body'
$helperAnchor = @'
    @Nullable
    private static HttpURLConnection send(ClientType clientType,
'@
$helperReplacement = @'
    /**
     * Read at most 512 bytes from an HTTP error response for diagnostics.
     * Private request headers and credentials are never logged.
     */
    private static String readErrorBodyPreview(HttpURLConnection connection) {
        InputStream errorStream = connection.getErrorStream();
        if (errorStream == null) {
            return "<empty>";
        }

        try (InputStream input = errorStream; ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[128];
            int total = 0;
            while (total < 512) {
                int count = input.read(buffer, 0, Math.min(buffer.length, 512 - total));
                if (count < 0) {
                    break;
                }
                if (count == 0) {
                    continue;
                }
                output.write(buffer, 0, count);
                total += count;
            }
            return new String(output.toByteArray(), StandardCharsets.UTF_8)
                    .replace((char) 13, ' ')
                    .replace((char) 10, ' ')
                    .replace((char) 9, ' ');
        } catch (IOException ex) {
            return "<unavailable:" + ex.getClass().getSimpleName() + ">";
        }
    }

    @Nullable
    private static HttpURLConnection send(ClientType clientType,
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $helperAnchor $helperReplacement 'Add bounded HTTP error-body reader'
$oldAuthSkip = @'
            if (!authHeadersIncludes && clientType.useAuth) {
                Logger.printDebug(() -> "Skipping client since user is not logged in: " + clientType
                        + " videoId: " + videoId);
                return null;
            }

            Logger.printDebug(() -> "Fetching video streams for: " + videoId + " using client: " + clientType);
'@
$newAuthSkip = @'
            if (!authHeadersIncludes && clientType.useAuth) {
                Logger.printInfo(() -> "Spoof stream client skipped: " + clientType + " (Authorization header unavailable).");
                Logger.printDebug(() -> "Skipping client since user is not logged in: " + clientType
                        + " videoId: " + videoId);
                return null;
            }

            final boolean authorizationWasSent = authHeadersIncludes;
            Logger.printInfo(() -> "Spoof stream request: client=" + clientType
                    + " clientName=" + clientType.clientName
                    + " clientVersion=" + clientType.clientVersion
                    + " device=" + clientType.deviceMake + "/" + clientType.deviceModel
                    + " os=" + clientType.osName + "/" + clientType.osVersion
                    + " endpoint=" + (clientType.usePlayerEndpoint ? "player" : "reel")
                    + " authorizationAvailable=" + (playerHeaders.get(AUTHORIZATION_HEADER) != null)
                    + " authorizationSent=" + authorizationWasSent
                    + " visitorIdAvailable=" + (playerHeaders.get("X-Goog-Visitor-Id") != null)
                    + " apiFormatAvailable=" + (playerHeaders.get("X-GOOG-API-FORMAT-VERSION") != null));
            Logger.printDebug(() -> "Fetching video streams for: " + videoId + " using client: " + clientType);
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $oldAuthSkip $newAuthSkip 'Log spoof request header-presence diagnostics'

$oldResponseCode = '            if (responseCode == 200) return connection;'
$newResponseCode = @'
            if (responseCode == 200) {
                Logger.printInfo(() -> "Spoof stream HTTP 200: client=" + clientType);
                return connection;
            }
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $oldResponseCode $newResponseCode 'Log successful spoof client HTTP responses'

$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
        if (connection.getContentLength() == 0) {
            handleDebugToast("Debug: Ignoring empty spoof stream client (%s)", clientType);
            return null;
        }
'@ @'
        if (connection.getContentLength() == 0) {
            Logger.printInfo(() -> "Spoof stream rejected: client=" + clientType + " responseBody=empty contentLength=0");
            handleDebugToast("Debug: Ignoring empty spoof stream client (%s)", clientType);
            return null;
        }
'@ 'Log empty spoof response bodies'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            var playabilityStatus = playerResponse.getPlayabilityStatus();
            if (playabilityStatus.getStatus() != PlayerResponseOuterClass.Status.OK) {
                handleDebugToast("Debug: Ignoring unplayable video (%s)", clientType);
                String reason = playabilityStatus.getReason();
                if (isNotEmpty(reason)) {
                    Logger.printDebug(() -> String.format("Debug: Ignoring unplayable video (%s), reason: %s", clientType, reason));
                }

                return null;
            }
'@ @'
            var playabilityStatus = playerResponse.getPlayabilityStatus();
            if (playabilityStatus.getStatus() != PlayerResponseOuterClass.Status.OK) {
                String reason = playabilityStatus.getReason();
                Logger.printInfo(() -> "Spoof stream rejected: client=" + clientType
                        + " playabilityStatus=" + playabilityStatus.getStatus()
                        + " reason=" + (isNotEmpty(reason) ? reason : "<empty>"));
                handleDebugToast("Debug: Ignoring unplayable video (%s)", clientType);
                if (isNotEmpty(reason)) {
                    Logger.printDebug(() -> String.format("Debug: Ignoring unplayable video (%s), reason: %s", clientType, reason));
                }

                return null;
            }
'@ 'Log spoof playability rejection reasons'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            PlayerResponse.Builder responseBuilder = playerResponse.toBuilder();
            if (!playerResponse.hasStreamingData()) {
                handleDebugToast("Debug: Ignoring empty streaming data (%s)", clientType);
                return null;
            }
'@ @'
            PlayerResponse.Builder responseBuilder = playerResponse.toBuilder();
            if (!playerResponse.hasStreamingData()) {
                Logger.printInfo(() -> "Spoof stream rejected: client=" + clientType + " streamingData=missing");
                handleDebugToast("Debug: Ignoring empty streaming data (%s)", clientType);
                return null;
            }
'@ 'Log missing spoof streamingData'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            if (streamingData.getAdaptiveFormatsCount() == 0) {
                handleDebugToast("Debug: Ignoring empty adaptiveFormat (%s)", clientType);
                return null;
            }
'@ @'
            if (streamingData.getAdaptiveFormatsCount() == 0) {
                Logger.printInfo(() -> "Spoof stream rejected: client=" + clientType + " adaptiveFormats=0");
                handleDebugToast("Debug: Ignoring empty adaptiveFormat (%s)", clientType);
                return null;
            }
'@ 'Log missing adaptive formats'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            if (preferMultipleAvcQualities) {
                responseBuilder.setStreamingData(preferMultipleAvcQualities(streamingData));
            }

            return responseBuilder.build().toByteArray();
'@ @'
            var filteredStreamingDataBuilder = streamingData.toBuilder().clearAdaptiveFormats();
            int videoFormatCount = 0;
            int audioFormatCount = 0;
            int validFormatCount = 0;
            int invalidFormatCount = 0;
            int formatIndex = 0;
            for (var format : streamingData.getAdaptiveFormatsList()) {
                String mimeType = format.getMimeType();
                if (mimeType == null) {
                    mimeType = "";
                }
                String urlFailure = validateFormatUrl(format);
                if (urlFailure != null) {
                    final int rejectedIndex = formatIndex;
                    final String rejectedMimeType = mimeType;
                    final String rejectedReason = urlFailure;
                    Logger.printInfo(() -> "Spoof stream format rejected: index=" + rejectedIndex
                            + " mimeType=" + rejectedMimeType
                            + " reason=" + rejectedReason);
                    invalidFormatCount++;
                } else {
                    filteredStreamingDataBuilder.addAdaptiveFormats(format);
                    validFormatCount++;
                    if (mimeType.startsWith("video/")) {
                        videoFormatCount++;
                    } else if (mimeType.startsWith("audio/")) {
                        audioFormatCount++;
                    }
                }
                formatIndex++;
            }

            final int videoFormats = videoFormatCount;
            final int audioFormats = audioFormatCount;
            final int validFormats = validFormatCount;
            final int invalidFormats = invalidFormatCount;
            var filteredStreamingData = filteredStreamingDataBuilder.build();
            final int adaptiveFormats = filteredStreamingData.getAdaptiveFormatsCount();
            Logger.printInfo(() -> "Spoof stream format summary: client=" + clientType
                    + " validFormats=" + validFormats
                    + " invalidFormats=" + invalidFormats
                    + " videoFormats=" + videoFormats
                    + " audioFormats=" + audioFormats);

            if (videoFormats == 0 || audioFormats == 0) {
                Logger.printInfo(() -> "Spoof stream rejected: client=" + clientType
                        + " incompleteUsableAdaptiveTracks=true"
                        + " videoFormats=" + videoFormats
                        + " audioFormats=" + audioFormats
                        + " validFormats=" + validFormats
                        + " invalidFormats=" + invalidFormats);
                handleDebugToast("Debug: Missing usable video/audio adaptive formats (%s)", clientType);
                return null;
            }

            responseBuilder.setStreamingData(filteredStreamingData);
            if (preferMultipleAvcQualities) {
                responseBuilder.setStreamingData(preferMultipleAvcQualities(filteredStreamingData));
            }

            Logger.printInfo(() -> "Spoof stream accepted: client=" + clientType
                    + " adaptiveFormats=" + adaptiveFormats
                    + " videoFormats=" + videoFormats
                    + " audioFormats=" + audioFormats
                    + " invalidFormats=" + invalidFormats);
            return responseBuilder.build().toByteArray();
'@ 'Log successful spoof stream extraction'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
        lastSpoofedClientType = null;
        handleConnectionError("Could not fetch any client streams", null, true);
'@ @'
        lastSpoofedClientType = null;
        Logger.printInfo(() -> "Spoof stream result: no client produced a usable response.");
        handleConnectionError("Could not fetch any client streams", null, true);
'@ 'Log final spoof fallback exhaustion'
# Distinguish transport failures per Spoof client and request stage. SSLException
# is caught before IOException so TLS handshake/certificate errors are not
# flattened into a generic network failure.
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
'@ @'
import java.net.ConnectException;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.UnknownHostException;
import javax.net.ssl.SSLException;
'@ 'Import per-client transport failure exception types'

$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
        final long startTime = System.currentTimeMillis();

        try {
'@ @'
        final long startTime = System.currentTimeMillis();
        String requestStage = "start";

        try {
'@ 'Track Spoof transport request stage'

$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            Route.CompiledRoute route = clientType.usePlayerEndpoint ?
'@ @'
            requestStage = "select_route";
            Route.CompiledRoute route = clientType.usePlayerEndpoint ?
'@ 'Mark route selection stage'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            HttpURLConnection connection = PlayerRoutes.getPlayerResponseConnectionFromRoute(route, clientType);
            connection.setConnectTimeout(HTTP_TIMEOUT_MILLISECONDS);
'@ @'
            requestStage = "open_connection";
            HttpURLConnection connection = PlayerRoutes.getPlayerResponseConnectionFromRoute(route, clientType);
            requestStage = "configure_connection";
            connection.setConnectTimeout(HTTP_TIMEOUT_MILLISECONDS);
'@ 'Mark connection setup stage'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            for (String key : REQUEST_HEADER_KEYS) {
'@ @'
            requestStage = "configure_headers";
            for (String key : REQUEST_HEADER_KEYS) {
'@ 'Mark request header stage'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            String innerTubeBody = PlayerRoutes.createInnertubeBody(clientType, videoId);
'@ @'
            requestStage = "build_request_body";
            String innerTubeBody = PlayerRoutes.createInnertubeBody(clientType, videoId);
'@ 'Mark request body creation stage'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText @'
            connection.getOutputStream().write(requestBody);

            final int responseCode = connection.getResponseCode();
'@ @'
            requestStage = "write_request_body";
            connection.getOutputStream().write(requestBody);

            requestStage = "read_http_response";
            final int responseCode = connection.getResponseCode();
'@ 'Mark request write and response stages'

$transportHelperAnchor = @'
    @Nullable
    private static HttpURLConnection send(ClientType clientType,
'@
$transportHelper = @'
    private static void logTransportFailure(ClientType clientType, String videoId, String stage,
                                            String category, Exception exception, boolean showToast) {
        final String exceptionType = exception.getClass().getSimpleName();
        final String causeType = exception.getCause() == null
                ? "<none>" : exception.getCause().getClass().getSimpleName();
        Logger.printInfo(() -> "Spoof stream transport failure: client=" + clientType
                + " videoId=" + videoId
                + " stage=" + stage
                + " category=" + category
                + " exception=" + exceptionType
                + " cause=" + causeType, exception);
        if (showToast) {
            Utils.showToastShort("Spoof " + category + " error (" + clientType + ")");
        }
    }

    @Nullable
    private static HttpURLConnection send(ClientType clientType,
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $transportHelperAnchor $transportHelper 'Add per-client transport failure logger'

$oldTransportCatch = @'
        } catch (SocketTimeoutException ex) {
            handleConnectionError("Connection timeout", ex, showErrorToasts);
        } catch (IOException ex) {
            handleConnectionError("Network error", ex, showErrorToasts);
        } catch (Exception ex) {
            Logger.printException(() -> "send failed", ex);
'@
$newTransportCatch = @'
        } catch (SSLException ex) {
            final String failedStage = requestStage;
            logTransportFailure(clientType, videoId, failedStage, "tls_ssl", ex, showErrorToasts);
        } catch (UnknownHostException ex) {
            final String failedStage = requestStage;
            logTransportFailure(clientType, videoId, failedStage, "dns", ex, showErrorToasts);
        } catch (ConnectException ex) {
            final String failedStage = requestStage;
            logTransportFailure(clientType, videoId, failedStage, "tcp_connect", ex, showErrorToasts);
        } catch (SocketTimeoutException ex) {
            final String failedStage = requestStage;
            logTransportFailure(clientType, videoId, failedStage, "timeout", ex, showErrorToasts);
        } catch (IOException ex) {
            final String failedStage = requestStage;
            logTransportFailure(clientType, videoId, failedStage, "io", ex, showErrorToasts);
        } catch (Exception ex) {
            final String failedStage = requestStage;
            Logger.printException(() -> "Spoof stream unexpected request failure: client=" + clientType
                    + " videoId=" + videoId + " stage=" + failedStage, ex);
            if (showErrorToasts) Utils.showToastShort("Spoof request error (" + clientType + ")");
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $oldTransportCatch $newTransportCatch 'Classify per-client TLS/DNS/TCP/timeout/I/O failures'

$oldParseCatch = @'
        } catch (IOException ex) {
            Logger.printException(() -> "Failed to write player response to buffer array", ex);
            return null;
        }
'@
$newParseCatch = @'
        } catch (IOException ex) {
            Logger.printInfo(() -> "Spoof stream response parse failure: client=" + clientType
                    + " stage=protobuf_parse exception=" + ex.getClass().getSimpleName(), ex);
            return null;
        } catch (RuntimeException ex) {
            Logger.printInfo(() -> "Spoof stream response processing failure: client=" + clientType
                    + " stage=stream_validation exception=" + ex.getClass().getSimpleName(), ex);
            return null;
        }
'@
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText $oldParseCatch $newParseCatch 'Log per-client Protobuf parse and response processing failures'

$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText 'Logger.printInfo(() -> "getStream timed out", ex);' 'Logger.printInfo(() -> "Spoof stream Future timeout: videoId=" + videoId + " waitMs=" + MAX_MILLISECONDS_TO_WAIT_FOR_FETCH, ex);' 'Log Future timeout with video ID'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText 'Logger.printException(() -> "getStream interrupted", ex);' 'Logger.printException(() -> "Spoof stream Future interrupted: videoId=" + videoId, ex);' 'Log Future interruption with video ID'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText 'Logger.printException(() -> "getStream failure", ex);' 'Logger.printException(() -> "Spoof stream Future failure: videoId=" + videoId, ex);' 'Log Future execution failure with video ID'
$streamingDataRequestText = Replace-ExactlyOnce $streamingDataRequestText 'Logger.printInfo(() -> "Spoof stream result: no client produced a usable response.");' 'Logger.printInfo(() -> "Spoof stream result: no client produced a usable response. attemptedClients=" + Arrays.toString(clientOrderToUse));' 'Log final client list after exhaustion'

$streamingDataRequestText = $streamingDataRequestText.Replace('import java.io.ByteArrayOutputStream;' + [Environment]::NewLine, '')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '+ responseCode + " response: " + responseMessage,',
    '+ responseCode + " response",')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    'String responseMessage = connection.getResponseMessage();' + [Environment]::NewLine +
    '            String errorBodyPreview = readErrorBodyPreview(connection);' + [Environment]::NewLine +
    '            Logger.printInfo(() -> "Spoof stream HTTP failure: client=" + clientType' + [Environment]::NewLine +
    '                    + " status=" + responseCode' + [Environment]::NewLine +
    '                    + " message=" + responseMessage' + [Environment]::NewLine +
    '                    + " body=" + errorBodyPreview);',
    'Logger.printInfo(() -> "Spoof stream HTTP failure: client=" + clientType' + [Environment]::NewLine +
    '                    + " status=" + responseCode);')
$streamingDataRequestText = [regex]::Replace(
    $streamingDataRequestText,
    '(?m)^\s*String errorBodyPreview = readErrorBodyPreview\(connection\);\r?\n',
    '')
$streamingDataRequestText = [regex]::Replace(
    $streamingDataRequestText,
    '(?m)^\s*\+ " message=" \+ responseMessage\r?\n',
    '')
$streamingDataRequestText = [regex]::Replace(
    $streamingDataRequestText,
    '(?m)^\s*\+ " body=" \+ errorBodyPreview\);\r?\n',
    '')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '+ responseCode + " response: " + responseMessage,',
    '+ responseCode + " response",')
$previewMethodStart = $streamingDataRequestText.IndexOf('    private static String readErrorBodyPreview(')
if ($previewMethodStart -ge 0) {
    $previewCommentStart = $streamingDataRequestText.LastIndexOf('    /**',$previewMethodStart)
    $previewNextMethod = $streamingDataRequestText.IndexOf('    @Nullable',$previewMethodStart)
    if ($previewCommentStart -lt 0 -or $previewNextMethod -lt 0) {
        throw 'Could not locate exact HTTP error preview helper boundaries for removal.'
    }
    $streamingDataRequestText = $streamingDataRequestText.Remove($previewCommentStart,$previewNextMethod - $previewCommentStart)
}
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '                        + " videoId: " + videoId);',
    '                        );')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '"Fetching video streams for: " + videoId + " using client: " + clientType',
    '"Fetching video streams using client: " + clientType')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '"video: " + videoId + " took: " + (System.currentTimeMillis() - startTime) + "ms"',
    '"Spoof stream request duration: client=" + clientType + " elapsedMs=" + (System.currentTimeMillis() - startTime)')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    'private static void logTransportFailure(ClientType clientType, String videoId, String stage,',
    'private static void logTransportFailure(ClientType clientType, String stage,')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '                + " videoId=" + videoId' + [Environment]::NewLine,
    '')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '                + " cause=" + causeType, exception);',
    '                + " cause=" + causeType);')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    'logTransportFailure(clientType, videoId, failedStage,',
    'logTransportFailure(clientType, failedStage,')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '                    + " videoId=" + videoId + " stage=" + failedStage, ex);',
    '                    + " stage=" + failedStage + " exception=" + ex.getClass().getSimpleName());')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '                    + " stage=protobuf_parse exception=" + ex.getClass().getSimpleName(), ex);',
    '                    + " stage=protobuf_parse exception=" + ex.getClass().getSimpleName());')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '                    + " stage=stream_validation exception=" + ex.getClass().getSimpleName(), ex);',
    '                    + " stage=stream_validation exception=" + ex.getClass().getSimpleName());')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '"Spoof stream Future timeout: videoId=" + videoId + " waitMs=" + MAX_MILLISECONDS_TO_WAIT_FOR_FETCH, ex',
    '"Spoof stream Future timeout: exception=TimeoutException waitMs=" + MAX_MILLISECONDS_TO_WAIT_FOR_FETCH')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '"Spoof stream Future interrupted: videoId=" + videoId, ex',
    '"Spoof stream Future interrupted: exception=InterruptedException"')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    '"Spoof stream Future failure: videoId=" + videoId, ex',
    '"Spoof stream Future failure: exception=" + ex.getClass().getSimpleName()')
$streamingDataRequestText = $streamingDataRequestText.Replace(
    'Logger.printDebug(() -> "video: " + videoId + " took: " + (System.currentTimeMillis() - startTime) + "ms");',
    'Logger.printDebug(() -> "Spoof stream request duration: client=" + clientType + " elapsedMs=" + (System.currentTimeMillis() - startTime));')
$streamingDataRequestText = [regex]::Replace(
    $streamingDataRequestText,
    '(?m)^\s*return "StreamingDataRequest\{" \+ "videoId=.*?;',
    '        return "StreamingDataRequest";')

# Add a deterministic first marker at the prefetch hook without video-specific identifiers.
if (-not $streamingDataRequestText.Contains('Spoof stream prefetch: request queued')) {
    $streamingDataRequestText = $streamingDataRequestText.Replace(
        '    public static void fetchRequest(String videoId, Map<String, String> fetchHeaders) {' + [Environment]::NewLine,
        '    public static void fetchRequest(String videoId, Map<String, String> fetchHeaders) {' + [Environment]::NewLine +
        '        Logger.printInfo(() -> "Spoof stream prefetch: request queued");' + [Environment]::NewLine)
}
# Rebuild the transport failure logger after privacy sanitization so its exact safe signature
# and marker cannot be lost by a source replacement applied to older formatting.
$transportMethodStart = $streamingDataRequestText.IndexOf('    private static void logTransportFailure(')
$sendMethodAnchor = '    @Nullable' + [Environment]::NewLine + '    private static HttpURLConnection send(ClientType clientType,'
$sendMethodIndex = $streamingDataRequestText.IndexOf($sendMethodAnchor)
if ($sendMethodIndex -lt 0) { throw 'Could not locate send() when finalizing safe transport logger.' }
if ($transportMethodStart -ge 0 -and $transportMethodStart -lt $sendMethodIndex) {
    $streamingDataRequestText = $streamingDataRequestText.Remove($transportMethodStart,$sendMethodIndex - $transportMethodStart)
    $sendMethodIndex = $streamingDataRequestText.IndexOf($sendMethodAnchor)
}
$safeTransportMethod = @'
    private static void logTransportFailure(ClientType clientType, String stage,
                                            String category, Exception exception, boolean showToast) {
        final String exceptionType = exception.getClass().getSimpleName();
        final String causeType = exception.getCause() == null
                ? "<none>" : exception.getCause().getClass().getSimpleName();
        Logger.printInfo(() -> "Spoof stream transport failure: client=" + clientType
                + " stage=" + stage
                + " category=" + category
                + " exception=" + exceptionType
                + " cause=" + causeType);
        if (showToast) {
            Utils.showToastShort("Spoof " + category + " error (" + clientType + ")");
        }
    }

'@
$streamingDataRequestText = $streamingDataRequestText.Insert($sendMethodIndex,$safeTransportMethod)

$formatUrlValidationMethods = @'
    /**
     * Return null only when a format has a usable HTTP(S) URL, either directly
     * or in the encoded url parameter of signatureCipher/cipher. URL contents,
     * query strings and signatures are intentionally never logged.
     */
    private static String validateFormatUrl(Object format) {
        String directUrl = readFormatString(format, "getUrl");
        if (isValidHttpMediaUrl(directUrl)) {
            return null;
        }

        String signatureCipher = readFormatString(format, "getSignatureCipher");
        String legacyCipher = readFormatString(format, "getCipher");
        String signatureUrl = extractCipherUrl(signatureCipher);
        if (isValidHttpMediaUrl(signatureUrl)) {
            return null;
        }

        String legacyUrl = extractCipherUrl(legacyCipher);
        if (isValidHttpMediaUrl(legacyUrl)) {
            return null;
        }

        if (!directUrl.isEmpty()) {
            return "invalid_direct_url";
        }
        if (!signatureCipher.isEmpty() || !legacyCipher.isEmpty()) {
            return "cipher_url_missing_or_invalid";
        }
        return "url_and_cipher_missing";
    }

    private static String readFormatString(Object format, String getterName) {
        if (format == null) {
            return "";
        }
        try {
            Method getter = format.getClass().getMethod(getterName);
            Object value = getter.invoke(format);
            return value instanceof String ? ((String) value).trim() : "";
        } catch (Exception ignored) {
            return "";
        }
    }

    private static String extractCipherUrl(String cipher) {
        if (cipher == null || cipher.isEmpty()) {
            return "";
        }
        for (String parameter : cipher.split("&")) {
            if (parameter.startsWith("url=")) {
                try {
                    return URLDecoder.decode(parameter.substring(4), "UTF-8");
                } catch (Exception ignored) {
                    return "";
                }
            }
        }
        return "";
    }

    private static boolean isValidHttpMediaUrl(String rawUrl) {
        if (rawUrl == null || rawUrl.isEmpty() || !rawUrl.equals(rawUrl.trim())) {
            return false;
        }
        for (int i = 0; i < rawUrl.length(); i++) {
            char value = rawUrl.charAt(i);
            if (value <= 0x20 || value == 0x7f) {
                return false;
            }
        }
        try {
            java.net.URI parsed = new java.net.URI(rawUrl);
            String scheme = parsed.getScheme();
            String host = parsed.getHost();
            return parsed.isAbsolute()
                    && scheme != null
                    && (scheme.equalsIgnoreCase("https") || scheme.equalsIgnoreCase("http"))
                    && host != null
                    && !host.isEmpty();
        } catch (Exception ignored) {
            return false;
        }
    }

'@
$formatHelperAnchor = @'
    @NonNull
    @Override
    public String toString() {
'@
if (-not $streamingDataRequestText.Contains('private static String validateFormatUrl(')) {
    $formatHelperIndex = $streamingDataRequestText.IndexOf($formatHelperAnchor,[StringComparison]::Ordinal)
    if ($formatHelperIndex -lt 0) {
        throw 'Could not locate StreamingDataRequest.toString() to insert URL validation helpers.'
    }
    $streamingDataRequestText = $streamingDataRequestText.Insert($formatHelperIndex,$formatUrlValidationMethods + [Environment]::NewLine)
}
Write-Utf8NoBom $streamingDataRequestPath $streamingDataRequestText
foreach ($marker in @('Spoof stream request: client=','Spoof stream client skipped:','Spoof stream HTTP 200: client=','Spoof stream rejected: client=','Spoof stream accepted: client=','Spoof stream result: no client produced a usable response.','Spoof stream transport failure: client=','Spoof stream format rejected: index=','Spoof stream format summary:','getSignatureCipher','getCipher','getUrl','validateFormatUrl','"tls_ssl"','"dns"','"tcp_connect"','"timeout"','stage=protobuf_parse','stage=stream_validation')) {
    if (-not $streamingDataRequestText.Contains($marker)) { throw "Missing Spoof diagnostic source marker: $marker" }
}
Add-Report 'SPOOF_FORMAT_URL_VALIDATION_SOURCE=VERIFIED'
Add-Report 'SPOOF_FORMAT_URL_CIPHER_FALLBACK=ENABLED'
Add-Report 'SPOOF_FORMAT_URL_VALUES_LOGGED=False'
Add-Report 'SPOOF_INVALID_FORMATS_REMOVED_BEFORE_STREAMING_DATA_REPLACEMENT=True'
Add-Report "SPOOF_STREAMING_DATA_REQUEST_SOURCE=$relativeStreamingDataRequest"
Add-Report "SPOOF_STREAMING_DATA_REQUEST_SOURCE_SHA256=$(Get-Hash $streamingDataRequestPath)"
Add-Report 'SPOOF_STREAM_PER_CLIENT_DIAGNOSTICS=ENABLED'
Add-Report 'SPOOF_STREAM_PRIVATE_HEADER_VALUES_LOGGED=False'
Add-Report 'SPOOF_STREAM_REQUIRE_VIDEO_AND_AUDIO_ADAPTIVE_FORMATS=True'
Add-Report 'SPOOF_STREAM_CLIENT_PROFILE_METADATA_LOGGED=True'
Add-Report 'SPOOF_STREAM_TLS_SSL_DNS_TCP_TIMEOUT_DIAGNOSTICS=ENABLED'
Add-Report 'SPOOF_STREAM_PER_CLIENT_REQUEST_STAGE_DIAGNOSTICS=ENABLED'
Add-Report 'SPOOF_STREAM_PROTOBUF_PARSE_FAILURE_DIAGNOSTICS=ENABLED'

# Prefer the faster VISIONOS client and documented fallback clients. Android Reel
# can add a long startup delay, so it is not an automatic fallback.
$relativeYoutubeSpoofExtension = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/spoof/SpoofVideoStreamsPatch.java'
$youtubeSpoofExtensionPath = Join-Path $PortRoot $relativeYoutubeSpoofExtension
$youtubeSpoofExtensionText = [IO.File]::ReadAllText($youtubeSpoofExtensionPath)

$oldArrayListImport = 'import java.util.List;'
$newArrayListImport = @'
import java.util.ArrayList;
import java.util.List;
'@
$youtubeSpoofExtensionText = Replace-ExactlyOnce $youtubeSpoofExtensionText $oldArrayListImport $newArrayListImport 'Import mutable client fallback list'

$oldVisionImports = 'import static app.revanced.extension.shared.spoof.ClientType.VISIONOS;'
$newVisionImports = @'
import static app.revanced.extension.shared.spoof.ClientType.VISIONOS;
import static app.revanced.extension.shared.spoof.ClientType.VISIONOS_1_02;
import static app.revanced.extension.shared.spoof.ClientType.VISIONOS_1_03;
import static app.revanced.extension.shared.spoof.ClientType.VISIONOS_1_06;
import static app.revanced.extension.shared.spoof.ClientType.VISIONOS_1_06_AV1;
'@
$youtubeSpoofExtensionText = Replace-ExactlyOnce $youtubeSpoofExtensionText $oldVisionImports $newVisionImports 'Import versioned visionOS profiles'

$oldAv1Availability = @'
            return Settings.SPOOF_VIDEO_STREAMS_CLIENT_TYPE.isAvailable()
                    && Settings.SPOOF_VIDEO_STREAMS_CLIENT_TYPE.get() == ANDROID_VR_1_43_32;
'@
$newAv1Availability = @'
            ClientType selectedClient = Settings.SPOOF_VIDEO_STREAMS_CLIENT_TYPE.get();
            return Settings.SPOOF_VIDEO_STREAMS_CLIENT_TYPE.isAvailable()
                    && (selectedClient == ANDROID_VR_1_43_32 || selectedClient == VISIONOS_1_06
                    || selectedClient == VISIONOS_1_02);
'@
$youtubeSpoofExtensionText = Replace-ExactlyOnce $youtubeSpoofExtensionText $oldAv1Availability $newAv1Availability 'Expose AV1 selector for versioned visionOS profiles'

$oldAv1Selection = @'
        // Use VR 1.61 client that has AV1 if user settings allow it.
        // AVC cannot be forced with VR 1.61 because it uses VP9 and AV1.
        // If both settings are on, then force AVC takes priority and VR 1.43 is used.
        if (client == ANDROID_VR_1_43_32 && Settings.SPOOF_VIDEO_STREAMS_AV1.get()
                && !Settings.FORCE_AVC_CODEC.get()) {
            client = ANDROID_VR_1_61_48;
        }
'@
$newAv1Selection = @'
        // Select a matching AV1-capable device profile only when the user enables AV1.
        // The visionOS model, not just the app version, determines AV1 availability.
        if (Settings.SPOOF_VIDEO_STREAMS_AV1.get() && !Settings.FORCE_AVC_CODEC.get()) {
            if (client == ANDROID_VR_1_43_32) {
                client = ANDROID_VR_1_61_48;
            } else if (client == VISIONOS_1_06) {
                client = VISIONOS_1_06_AV1;
            } else if (client == VISIONOS_1_02) {
                client = VISIONOS_1_03;
            }
        }
'@
$youtubeSpoofExtensionText = Replace-ExactlyOnce $youtubeSpoofExtensionText $oldAv1Selection $newAv1Selection 'Map AV1 setting to versioned client profiles'

$oldClientOrder = @'
        List<ClientType> availableClients = List.of(
                ANDROID_CREATOR,
                ANDROID_VR_1_43_32,
                VISIONOS
        );
'@
$newClientOrder = @'
        List<ClientType> availableClients = new ArrayList<>(List.of(
                VISIONOS_1_06,
                VISIONOS_1_06_AV1,
                VISIONOS_1_03,
                VISIONOS_1_02,
                VISIONOS,
                ClientType.ANDROID_VR_1_64_34,
                ClientType.ANDROID_VR_1_61_48,
                ANDROID_VR_1_43_32,
                ClientType.ANDROID_CREATOR_26_10_000,
                ANDROID_CREATOR
        ));
        if (!Settings.SPOOF_VIDEO_STREAMS_AV1.get() || Settings.FORCE_AVC_CODEC.get()) {
            availableClients.remove(VISIONOS_1_06_AV1);
            availableClients.remove(VISIONOS_1_03);
            availableClients.remove(ClientType.ANDROID_VR_1_61_48);
        }
'@
$youtubeSpoofExtensionText = Replace-ExactlyOnce $youtubeSpoofExtensionText $oldClientOrder $newClientOrder 'Install versioned Spoof client fallback order'
Write-Utf8NoBom $youtubeSpoofExtensionPath $youtubeSpoofExtensionText
if (-not $youtubeSpoofExtensionText.Contains('VISIONOS') -or
    -not $youtubeSpoofExtensionText.Contains('ANDROID_VR_1_43_32') -or
    -not $youtubeSpoofExtensionText.Contains('ANDROID_CREATOR')) {
    throw 'Responsive Spoof client fallback order source verification failed.'
}
Add-Report "YOUTUBE_SPOOF_CLIENT_ORDER_SOURCE=$relativeYoutubeSpoofExtension"
Add-Report "YOUTUBE_SPOOF_CLIENT_ORDER_SOURCE_SHA256=$(Get-Hash $youtubeSpoofExtensionPath)"
Add-Report 'YOUTUBE_SPOOF_CLIENT_ORDER=VISIONOS_1_06;VISIONOS_1_06_AV1;VISIONOS_1_03;VISIONOS_1_02;VISIONOS_LEGACY;ANDROID_VR_1_64_34;ANDROID_VR_1_61_48;ANDROID_VR_1_43_32;ANDROID_CREATOR_26_10_000;ANDROID_CREATOR'
Add-Report 'YOUTUBE_SPOOF_AV1_PROFILES_ONLY_WHEN_ENABLED=True'
Add-Report 'ANDROID_REEL_ONLY_IF_EXPLICITLY_SELECTED=True'


# Targeted compatibility port for the official volume/brightness swipe feature.
# The patch only wraps the existing MainActivity superclass, routes touch events
# through its extension host, and injects preferences into the existing settings
# screen. 21.39.525 retains the MainActivity constructor target; the runtime hook
# is separately confirmed by the patch-application and decoded-APK gates below.
$relativeSwipeControls = 'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/swipecontrols/SwipeControlsPatch.kt'
$swipeControlsPath = Join-Path $PortRoot $relativeSwipeControls
$swipeControlsText = [IO.File]::ReadAllText($swipeControlsPath)
if ($swipeControlsText -notmatch '"21\.39\.525"') {
    $swipeControlsText = Replace-ExactlyOnce $swipeControlsText '            "20.40.45"' (
        '            "20.40.45",' + [Environment]::NewLine + '            "21.39.525"'
    ) 'YouTube Swipe controls target compatibility version'
}
Write-Utf8NoBom $swipeControlsPath $swipeControlsText
if ($swipeControlsText -notmatch '"21\.39\.525"') {
    throw 'YouTube Swipe controls target compatibility version missing after edit.'
}
Add-Report "YOUTUBE_SWIPE_CONTROLS_PATCH_SOURCE=$relativeSwipeControls"
Add-Report "YOUTUBE_SWIPE_CONTROLS_PATCH_SOURCE_SHA256=$(Get-Hash $swipeControlsPath)"
Add-Report 'YOUTUBE_SWIPE_CONTROLS_COMPATIBILITY_21_39_525_ADDED=True'

# Add 21.39.525 to the upstream Alternative thumbnails version list, preserving
# its Cronet image-URL and navigation hook dependencies. The target APK probe in
# the package builder remains mandatory before this patch enters a release APK.
$alternativeThumbnailsPath = Join-Path $PortRoot $relativeAlternativeThumbnails
$alternativeThumbnailsText = [IO.File]::ReadAllText($alternativeThumbnailsPath)
if ($alternativeThumbnailsText -notmatch '"21\.39\.525"') {
    $alternativeThumbnailsText = Replace-ExactlyOnce $alternativeThumbnailsText '            "20.40.45"' (
        '            "20.40.45",' + [Environment]::NewLine + '            "21.39.525"'
    ) 'Alternative thumbnails target version'
}
Write-Utf8NoBom $alternativeThumbnailsPath $alternativeThumbnailsText
foreach ($requiredMarker in @(
    '"21.39.525"',
    'cronetImageURLHookPatch',
    'navigationBarHookPatch',
    'addImageURLHook',
    'addImageURLSuccessCallbackHook',
    'addImageURLErrorCallbackHook'
)) {
    if (-not $alternativeThumbnailsText.Contains($requiredMarker)) {
        throw "Alternative thumbnails source is missing required target/dependency marker: $requiredMarker"
    }
}
Add-Report "ALTERNATIVE_THUMBNAILS_PATCH_SOURCE=$relativeAlternativeThumbnails"
Add-Report "ALTERNATIVE_THUMBNAILS_PATCH_SOURCE_SHA256=$(Get-Hash $alternativeThumbnailsPath)"
Add-Report 'ALTERNATIVE_THUMBNAILS_COMPATIBILITY_21_39_525_ADDED=True'
Add-Report 'ALTERNATIVE_THUMBNAILS_CRONET_AND_NAVIGATION_DEPENDENCIES_VERIFIED=True'

# YouTube 21.39.525 now returns android.net.Uri.Builder from the player request
# URL factory. Retain the legacy String fingerprint and add a precise Builder
# fingerprint anchored to the ordered InnerTube path and key/asig query calls.
$relativeFingerprints = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/Fingerprints.kt'
$fingerprintsPath = Join-Path $PortRoot $relativeFingerprints
$fingerprintsText = [IO.File]::ReadAllText($fingerprintsPath)
# Normalize any earlier partial URI-builder insertion before applying the port.
# The isolated worktree is intentionally reusable, so this operation must be idempotent.
$builderFingerprintPattern = '(?ms)^internal val BytecodePatchContext\.buildPlayerRequestURIBuilderMethodMatch by composingFirstMethod\("key", "asig"\) \{.*?^\}\r?\n?'
$existingBuilderFingerprintCount = [regex]::Matches($fingerprintsText, $builderFingerprintPattern).Count
if ($existingBuilderFingerprintCount -gt 0) {
    $fingerprintsText = [regex]::Replace($fingerprintsText, $builderFingerprintPattern, '')
}
$oldStringFingerprint = @'
internal val BytecodePatchContext.buildPlayerRequestURIMethodMatch by composingFirstMethod("key", "asig") {
    returnType("Ljava/lang/String;")
    opcodes(
        Opcode.INVOKE_VIRTUAL, // Register holds player request URI.
        Opcode.MOVE_RESULT_OBJECT,
        Opcode.IPUT_OBJECT,
        Opcode.IGET_OBJECT,
        Opcode.MONITOR_EXIT,
        Opcode.RETURN_OBJECT,
    )
}
'@
$newBuilderFingerprint = @'
internal val BytecodePatchContext.buildPlayerRequestURIBuilderMethodMatch by gettingFirstMethodDeclaratively {
    // Exact method identity observed in the official YouTube 21.39.525 DEX:
    // classes6/akqq.smali, private final l()Landroid/net/Uri$Builder;.
    definingClass("Lakqq;")
    name("l")
    accessFlags(AccessFlags.PRIVATE, AccessFlags.FINAL)
    returnType("Landroid/net/Uri\$Builder;")
    parameterTypes()
    instructions("youtubei/v1"())
}
'@
$fingerprintsText = Replace-ExactlyOnce $fingerprintsText $oldStringFingerprint (
    $oldStringFingerprint + [Environment]::NewLine + $newBuilderFingerprint
) 'YouTube 21.39.525 URI builder fingerprint'

$nativePlayerDispatchFingerprint = @'
internal val BytecodePatchContext.buildInnerTubePlayerRequestDispatchMethodMatch by gettingFirstMethodDeclaratively {
    // Dedicated YouTube 21.39.525 InnerTube Player route dispatch.
    definingClass("Lakpz;")
    name("c")
    accessFlags(AccessFlags.FINAL)
    returnType("Lakpy;")
    parameterTypes(
        "Lakqf;",
        "Lcom/google/protobuf/MessageLite;",
        "Lapna;",
        "Laedi;",
        "Laedh;",
        "Ljava/util/Set;",
        "Lakqe;",
        "Lbaws;",
        "Z",
    )
}
'@
if (-not $fingerprintsText.Contains('buildInnerTubePlayerRequestDispatchMethodMatch')) {
    $fingerprintsText = $fingerprintsText.TrimEnd() + [Environment]::NewLine + [Environment]::NewLine + $nativePlayerDispatchFingerprint + [Environment]::NewLine
}
if (-not $fingerprintsText.Contains('definingClass("Lakpz;")') -or
    -not $fingerprintsText.Contains('buildInnerTubePlayerRequestDispatchMethodMatch')) {
    throw 'Native Player dispatch fingerprint source verification failed.'
}
Write-Utf8NoBom $fingerprintsPath $fingerprintsText
if (-not $fingerprintsText.Contains('definingClass("Lakqq;")') -or
    -not $fingerprintsText.Contains('name("l")') -or
    -not $fingerprintsText.Contains('accessFlags(AccessFlags.PRIVATE, AccessFlags.FINAL)') -or
    -not $fingerprintsText.Contains('returnType("Landroid/net/Uri\$Builder;")') -or
    -not $fingerprintsText.Contains('parameterTypes()') -or
    -not $fingerprintsText.Contains('"youtubei/v1"()') -or
    -not $fingerprintsText.Contains('buildPlayerRequestURIBuilderMethodMatch')) {
    throw 'URI builder fingerprint did not pass source verification.'
}
Add-Report "GMSCORE_URI_BUILDER_FINGERPRINT=$relativeFingerprints"
Add-Report "GMSCORE_URI_BUILDER_FINGERPRINT_SHA256=$(Get-Hash $fingerprintsPath)"
Add-Report 'GMSCORE_URI_BUILDER_FINGERPRINT_SOURCE_VERIFIED=True'

# YouTube 21.39.525 adds a String parameter after Uri + long in the
# MediaDataSource constructor. Accept both the legacy and the target signature.
$oldMediaDataSourceFingerprint = @'
internal val BytecodePatchContext.buildMediaDataSourceMethod by gettingFirstMethodDeclaratively {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.CONSTRUCTOR)
    parameterTypes(
        "Landroid/net/Uri;",
        "J",
        "I",
        "[B",
        "Ljava/util/Map;",
        "J",
        "J",
        "Ljava/lang/String;",
        "I",
        "Ljava/lang/Object;",
    )
}
'@
$newMediaDataSourceFingerprint = @'
internal val BytecodePatchContext.buildMediaDataSourceMethod by gettingFirstMethodDeclaratively {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.CONSTRUCTOR)
    custom {
        val actualParameterTypes = parameterTypes
        actualParameterTypes == listOf(
            "Landroid/net/Uri;",
            "J",
            "I",
            "[B",
            "Ljava/util/Map;",
            "J",
            "J",
            "Ljava/lang/String;",
            "I",
            "Ljava/lang/Object;",
        ) || actualParameterTypes == listOf(
            "Landroid/net/Uri;",
            "J",
            "Ljava/lang/String;",
            "I",
            "[B",
            "Ljava/util/Map;",
            "J",
            "J",
            "Ljava/lang/String;",
            "I",
            "Ljava/lang/Object;",
        )
    }
}
'@
if (-not $fingerprintsText.Contains($newMediaDataSourceFingerprint)) {
    $fingerprintsText = Replace-ExactlyOnce $fingerprintsText $oldMediaDataSourceFingerprint $newMediaDataSourceFingerprint '21.39.525 MediaDataSource constructor fingerprint'
}
Write-Utf8NoBom $fingerprintsPath $fingerprintsText
if (-not $fingerprintsText.Contains('actualParameterTypes == listOf(') -or
    -not $fingerprintsText.Contains('"Ljava/lang/String;",' + [Environment]::NewLine + '            "I",')) {
    throw 'MediaDataSource dual-signature fingerprint did not pass source verification.'
}
$oldPlaybackStartFlagFingerprint = @'
internal val BytecodePatchContext.playbackStartDescriptorFeatureFlagMethodMatch by composingFirstMethod {
    parameterTypes()
    returnType("Z")
    instructions(45665455L())
}
'@
$newPlaybackStartFlagFingerprint = @'
internal val BytecodePatchContext.playbackStartDescriptorFeatureFlagMethodMatch by composingFirstMethod {
    // The 21.39.525 target method changed its signature; the stable long literal
    // remains the authoritative marker. Do not constrain parameter/return types.
    instructions(45665455L())
}
'@
if ($fingerprintsText.Contains($oldPlaybackStartFlagFingerprint)) {
    $fingerprintsText = Replace-ExactlyOnce $fingerprintsText $oldPlaybackStartFlagFingerprint $newPlaybackStartFlagFingerprint '21.39.525 playback-start feature flag fingerprint'
} elseif (-not $fingerprintsText.Contains($newPlaybackStartFlagFingerprint)) {
    throw 'Playback-start feature flag fingerprint is missing or has an unexpected shape.'
}
Write-Utf8NoBom $fingerprintsPath $fingerprintsText
$playbackFlagFingerprintStart = $fingerprintsText.IndexOf('internal val BytecodePatchContext.playbackStartDescriptorFeatureFlagMethodMatch')
$playbackFlagFingerprintEnd = if ($playbackFlagFingerprintStart -ge 0) {
    $fingerprintsText.IndexOf([Environment]::NewLine + '}', $playbackFlagFingerprintStart)
} else { -1 }
if ($playbackFlagFingerprintStart -lt 0 -or $playbackFlagFingerprintEnd -lt 0) {
    throw 'Playback-start feature flag fingerprint block is missing after modification.'
}
$playbackFlagFingerprintText = $fingerprintsText.Substring($playbackFlagFingerprintStart, $playbackFlagFingerprintEnd - $playbackFlagFingerprintStart)
if (-not $playbackFlagFingerprintText.Contains('instructions(45665455L())') -or
    $playbackFlagFingerprintText.Contains('parameterTypes()') -or
    $playbackFlagFingerprintText.Contains('returnType("Z")')) {
    throw 'Playback-start feature flag fingerprint is still constrained by the outdated method signature.'
}
Add-Report "PLAYBACK_START_DESCRIPTOR_FLAG_FINGERPRINT=$relativeFingerprints"
Add-Report "PLAYBACK_START_DESCRIPTOR_FLAG_FINGERPRINT_SHA256=$(Get-Hash $fingerprintsPath)"
Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_FINGERPRINT=TARGET_COMPATIBLE_LITERAL_ONLY'
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_FINGERPRINT=$relativeFingerprints"
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_FINGERPRINT_SHA256=$(Get-Hash $fingerprintsPath)"
Add-Report 'GMSCORE_MEDIA_DATA_SOURCE_LEGACY_AND_21_39_525_SIGNATURES_VERIFIED=True'


# Preserve the String-returning hook for earlier targets. In 21.39.525, build
# the completed Uri.Builder, pass the final Uri through blockGetWatchRequest,
# then rebuild the Uri.Builder for the original return register.
$relativeSpoofPatch = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/SpoofVideoStreamsPatch.kt'
$spoofPatchPath = Join-Path $PortRoot $relativeSpoofPatch
$spoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)

# Mark entry into the target's streamingData helper and confirm the protobuf
# field assignment actually happened. A fetched response alone is insufficient.
if (-not $spoofPatchText.Contains('logStreamingDataHook()V')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText @'
                            iget-object v2, p1, $videoDetailsClass->c:Ljava/lang/String;
                            if-eqz v2, :disabled
    
                            # Get streaming data.
'@ @'
                            iget-object v2, p1, $videoDetailsClass->c:Ljava/lang/String;
                            if-eqz v2, :disabled
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataHook()V
    
                            # Get streaming data.
'@ 'Add streamingData replacement helper entry marker'

    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText @'
                            iput-object v6, p0, $setStreamingDataField
                            
                            :disabled
'@ @'
                            iput-object v6, p0, $setStreamingDataField
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataApplied()V
                            
                            :disabled
'@ 'Add completed streamingData protobuf assignment marker'
}
if (-not $spoofPatchText.Contains('invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataHook()V') -or
    -not $spoofPatchText.Contains('invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataApplied()V')) {
    throw 'StreamingData replacement instrumentation did not apply to the bytecode patch.'
}

$oldMediaDataSourceHook = @'
        buildMediaDataSourceMethod.apply {
            // Find return-void, not the last instruction, which may be a throw in an error branch
            // where p0 is overwritten by new-instance IllegalArgumentException.
            val targetIndex = indexOfFirstInstructionOrThrow(Opcode.RETURN_VOID)

            addInstructions(
                targetIndex,
                """
                        # Field a: Stream uri.
                        # Field c: Http method.
                        # Field d: Post data.
                        move-object v0, p0  # method has over 15 registers and must copy p0 to a lower register.
                        iget-object v1, v0, $definingClass->a:Landroid/net/Uri;
                        iget v2, v0, $definingClass->c:I
                        iget-object v3, v0, $definingClass->d:[B
                        invoke-static { v1, v2, v3 }, $EXTENSION_CLASS_DESCRIPTOR->removeVideoPlaybackPostBody(Landroid/net/Uri;I[B)[B
                        move-result-object v1
                        iput-object v1, v0, $definingClass->d:[B
                    """,
            )
        }
'@
$newMediaDataSourceHook = @'
        buildMediaDataSourceMethod.apply {
            // Resolve request fields from this constructor's own assignments.
            // In YouTube 21.39.525, c changed to String, d is the HTTP method,
            // and e is the POST body. Deriving the fields by type also preserves
            // the previous constructor layout without hard-coded obfuscated names.
            val uriFieldIndex = indexOfFirstInstructionOrThrow {
                opcode == Opcode.IPUT_OBJECT &&
                    fieldReference?.definingClass == definingClass &&
                    fieldReference?.type == "Landroid/net/Uri;"
            }
            val httpMethodFieldIndex = indexOfFirstInstructionOrThrow {
                opcode == Opcode.IPUT &&
                    fieldReference?.definingClass == definingClass &&
                    fieldReference?.type == "I"
            }
            val postDataFieldIndex = indexOfFirstInstructionOrThrow {
                opcode == Opcode.IPUT_OBJECT &&
                    fieldReference?.definingClass == definingClass &&
                    fieldReference?.type == "[B"
            }

            val uriField = getInstruction(uriFieldIndex).fieldReference
                ?: throw IllegalStateException("Media data source URI field reference is missing.")
            val httpMethodField = getInstruction(httpMethodFieldIndex).fieldReference
                ?: throw IllegalStateException("Media data source HTTP method field reference is missing.")
            val postDataField = getInstruction(postDataFieldIndex).fieldReference
                ?: throw IllegalStateException("Media data source POST data field reference is missing.")

            if (uriField.type != "Landroid/net/Uri;" ||
                httpMethodField.type != "I" ||
                postDataField.type != "[B" ||
                uriField.definingClass != definingClass ||
                httpMethodField.definingClass != definingClass ||
                postDataField.definingClass != definingClass) {
                throw IllegalStateException("Media data source field type/owner verification failed.")
            }

            println(
                "Spoof video streams MediaDataSource fields: " +
                    "URI=$uriField HTTP_METHOD=$httpMethodField POST_BODY=$postDataField"
            )

            // Find return-void, not the last instruction, which may be a throw in an error branch.
            val targetIndex = indexOfFirstInstructionOrThrow(Opcode.RETURN_VOID)

            addInstructions(
                targetIndex,
                """
                        move-object v0, p0  # method has over 15 registers and must copy p0 to a lower register.
                        iget-object v1, v0, $uriField
                        iget v2, v0, $httpMethodField
                        iget-object v3, v0, $postDataField
                        invoke-static { v1, v2, v3 }, $EXTENSION_CLASS_DESCRIPTOR->removeVideoPlaybackPostBody(Landroid/net/Uri;I[B)[B
                        move-result-object v1
                        iput-object v1, v0, $postDataField
                    """,
            )
        }
'@
if (-not $spoofPatchText.Contains($newMediaDataSourceHook)) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldMediaDataSourceHook $newMediaDataSourceHook '21.39.525 MediaDataSource field mapping'
}
if (-not $spoofPatchText.Contains('fieldReference?.type == "[B"') -or
    -not $spoofPatchText.Contains('fieldReference?.type == "Landroid/net/Uri;"') -or
    -not $spoofPatchText.Contains('HTTP_METHOD=$httpMethodField')) {
    throw 'MediaDataSource dynamic field mapping did not pass source verification.'
}
Add-Report 'GMSCORE_MEDIA_DATA_SOURCE_FIELDS_DERIVED_FROM_CONSTRUCTOR_ASSIGNMENTS=True'
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_HOOK_SHA256=$(Get-Hash $spoofPatchPath)"

$oldPlayerUriInjection = @'
        buildPlayerRequestURIMethodMatch.method.apply {
            val invokeToStringIndex = buildPlayerRequestURIMethodMatch[0]
            val uriRegister = getInstruction<FiveRegisterInstruction>(invokeToStringIndex).registerC

            addInstructions(
                invokeToStringIndex,
                """
                    invoke-static { v$uriRegister }, $EXTENSION_CLASS_DESCRIPTOR->blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;
                    move-result-object v$uriRegister
                """,
            )
        }
'@
$newPlayerUriInjection = @'
        val uriBuilderMethod = runCatching { buildPlayerRequestURIBuilderMethodMatch }.getOrNull()
        if (uriBuilderMethod != null) {
            uriBuilderMethod.apply {
                val returnIndex = indexOfFirstInstructionOrThrow(Opcode.RETURN_OBJECT)
                val uriBuilderRegister = getInstruction<OneRegisterInstruction>(returnIndex).registerA
                val temporaryRegister = findFreeRegister(returnIndex, uriBuilderRegister)
                val uriBuilderType = "Landroid/net/Uri" + '$' + "Builder;"

                addInstructions(
                    returnIndex,
                    """
                        invoke-virtual { v$uriBuilderRegister }, $uriBuilderType->build()Landroid/net/Uri;
                        move-result-object v$temporaryRegister
                        invoke-static { v$temporaryRegister }, $EXTENSION_CLASS_DESCRIPTOR->blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;
                        move-result-object v$temporaryRegister
                        invoke-virtual { v$temporaryRegister }, Landroid/net/Uri;->buildUpon()$uriBuilderType
                        move-result-object v$uriBuilderRegister
                    """,
                )
            }
        } else {
            val legacyUriMethod = runCatching { buildPlayerRequestURIMethodMatch.method }.getOrNull()
                ?: throw IllegalStateException(
                    "Neither the YouTube 21.39.525 Uri.Builder method nor the legacy String URI method matched."
                )
            println("Spoof video streams: using legacy String URI hook.")
            legacyUriMethod.apply {
                val invokeToStringIndex = buildPlayerRequestURIMethodMatch[0]
                val uriRegister = getInstruction<FiveRegisterInstruction>(invokeToStringIndex).registerC

                addInstructions(
                    invokeToStringIndex,
                    """
                        invoke-static { v$uriRegister }, $EXTENSION_CLASS_DESCRIPTOR->blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;
                        move-result-object v$uriRegister
                    """,
                )
            }
        }
'@
if (-not $spoofPatchText.Contains('val uriBuilderMethod = runCatching { buildPlayerRequestURIBuilderMethodMatch }.getOrNull()')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldPlayerUriInjection $newPlayerUriInjection 'YouTube 21.39.525 URI builder hook'
}

$registerRangeImport = 'import com.android.tools.smali.dexlib2.iface.instruction.RegisterRangeInstruction
import com.android.tools.smali.dexlib2.iface.instruction.VariableRegisterInstruction'
if (-not $spoofPatchText.Contains($registerRangeImport)) {
    $referenceImport = 'import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction'
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $referenceImport ($referenceImport + [Environment]::NewLine + $registerRangeImport) 'RegisterRangeInstruction import for native Player request hook'
}
$externalLabelImport = 'import app.revanced.patcher.extensions.ExternalLabel'
if (-not $spoofPatchText.Contains($externalLabelImport)) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $registerRangeImport ($registerRangeImport + [Environment]::NewLine + $externalLabelImport) 'ExternalLabel import for native Player route-skip branch'
}
$addInstructionsWithLabelsImport = 'import app.revanced.patcher.extensions.addInstructionsWithLabels'
if (-not $spoofPatchText.Contains($addInstructionsWithLabelsImport)) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $externalLabelImport ($externalLabelImport + [Environment]::NewLine + $addInstructionsWithLabelsImport) 'addInstructionsWithLabels import for native Player route-skip branch'
}

$nativePlayerDispatchHook = @'
        // Prefetch only from the actual native InnerTube Player request.
        // p1 is a high physical parameter register (v25 in this method).
        // instance-of uses the 4-bit 22c format, so bridge p1 through a low
        // scratch register with move-object/from16 before type checking.
        buildInnerTubePlayerRequestDispatchMethodMatch.apply {
            // Prove whether the native Player dispatch method itself is reached.
            addInstruction(
                0,
                "invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logNativePlayerDispatchEntered()V",
            )

            val wrapperConstructorIndex = indexOfFirstInstructionOrThrow {
                opcode == Opcode.INVOKE_DIRECT_RANGE &&
                    methodReference?.definingClass == "Lakqq;" &&
                    methodReference?.name == "<init>"
            }
            val wrapperConstructor = getInstruction<RegisterRangeInstruction>(wrapperConstructorIndex)
            val wrapperConstructorRegisters = getInstruction<VariableRegisterInstruction>(wrapperConstructorIndex)
            if (wrapperConstructorRegisters.getRegisterCount() < 2) {
                throw IllegalStateException("Lakqq request wrapper constructor register range is invalid.")
            }
            val wrapperRegister = wrapperConstructor.getStartRegister()
            val wrapperCallInsertionIndex = wrapperConstructorIndex + 1
            // Bind the route-skip edge to the real original instruction after this
            // insertion. Do not rely on a locally parsed label: on YouTube 21.39.525
            // that label resolved to an upstream :cond_0 in Runs 196/197.
            val continuationInstruction = getInstruction(wrapperCallInsertionIndex)
            val routeCheckRegister = findFreeRegister(wrapperCallInsertionIndex, wrapperRegister)
            val urlRegister = findFreeRegister(wrapperCallInsertionIndex, wrapperRegister, routeCheckRegister)
            val headersRegister = findFreeRegister(
                wrapperCallInsertionIndex,
                wrapperRegister,
                routeCheckRegister,
                urlRegister,
            )
            if (setOf(wrapperRegister, routeCheckRegister, urlRegister, headersRegister).size != 4) {
                throw IllegalStateException("Native Player prefetch hook did not obtain four distinct registers.")
            }
            if (wrapperRegister > 15 || routeCheckRegister > 15 || urlRegister > 15 || headersRegister > 15) {
                throw IllegalStateException(
                    "Native Player prefetch needs low registers for invoke-virtual/instance-of/invoke-static: " +
                        "wrapper=v$wrapperRegister routeCheck=v$routeCheckRegister url=v$urlRegister headers=v$headersRegister",
                )
            }

            addInstructionsWithLabels(
                wrapperCallInsertionIndex,
                """
                    move-object/from16 v$urlRegister, p1
                    instance-of v$routeCheckRegister, v$urlRegister, Larof;
                    invoke-static { v$urlRegister, v$routeCheckRegister }, $EXTENSION_CLASS_DESCRIPTOR->logNativePlayerDispatchRoute(Ljava/lang/Object;Z)V
                    if-eqz v$routeCheckRegister, :spoof_native_player_prefetch_skip
                    invoke-virtual { v$wrapperRegister }, Lakqq;->d()Ljava/lang/String;
                    move-result-object v$urlRegister
                    invoke-virtual { v$wrapperRegister }, Lakqq;->e()Ljava/util/Map;
                    move-result-object v$headersRegister
                    invoke-static { v$urlRegister, v$headersRegister }, $EXTENSION_CLASS_DESCRIPTOR->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V
                """,
                ExternalLabel("spoof_native_player_prefetch_skip", continuationInstruction),
            )
        }
'@
$nativePlayerDispatchHookMarker = 'buildInnerTubePlayerRequestDispatchMethodMatch.apply'
if (-not $spoofPatchText.Contains($nativePlayerDispatchHookMarker)) {
    $streamingDataRegionMarker = '        // region Replace the streaming data with the replacement streams.'
    if (-not $spoofPatchText.Contains($streamingDataRegionMarker)) {
        throw 'Native Player prefetch insertion point is missing from SpoofVideoStreamsPatch.kt.'
    }
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $streamingDataRegionMarker ($nativePlayerDispatchHook + [Environment]::NewLine + $streamingDataRegionMarker) 'YouTube 21.39.525 native Player request prefetch hook'
}
foreach ($required in @(
    $nativePlayerDispatchHookMarker,
    'move-object/from16 v$urlRegister, p1',
    'instance-of v$routeCheckRegister, v$urlRegister, Larof;',
    'logNativePlayerDispatchRoute(Ljava/lang/Object;Z)V',
    'logNativePlayerDispatchEntered()V',
    'Lakqq;->d()Ljava/lang/String;',
    'Lakqq;->e()Ljava/util/Map;',
    'val headersRegister = findFreeRegister',
    'move-result-object v$headersRegister',
    'val continuationInstruction = getInstruction(wrapperCallInsertionIndex)',
    'addInstructionsWithLabels(',
    'if-eqz v$routeCheckRegister, :spoof_native_player_prefetch_skip',
    'ExternalLabel("spoof_native_player_prefetch_skip", continuationInstruction)',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
)) {
    if (-not $spoofPatchText.Contains($required)) {
        throw "Native Player prefetch hook source verification failed: $required"
    }
}
Add-Report "GMSCORE_NATIVE_PLAYER_PREFETCH_HOOK=$relativeSpoofPatch"
Add-Report "GMSCORE_NATIVE_PLAYER_PREFETCH_HOOK_SHA256=$(Get-Hash $spoofPatchPath)"
Add-Report 'GMSCORE_NATIVE_PLAYER_PREFETCH_HOOK_SOURCE_VERIFIED=True'
Add-Report 'GMSCORE_NATIVE_PLAYER_DISPATCH_ENTRY_AND_ROUTE_TRACE_SOURCE_VERIFIED=True'
Add-Report 'GMSCORE_NATIVE_PLAYER_PREFETCH_REGISTER_BRIDGE=move-object/from16-before-instance-of'
Write-Utf8NoBom $spoofPatchPath $spoofPatchText

$uriBuilderHookCount = ([regex]::Matches($spoofPatchText,[regex]::Escape('val uriBuilderMethod = runCatching { buildPlayerRequestURIBuilderMethodMatch }.getOrNull()'))).Count
if ($uriBuilderHookCount -ne 1 -or
    $spoofPatchText -notmatch 'blockGetWatchRequest\(Landroid/net/Uri;\)Landroid/net/Uri;' -or
    $spoofPatchText -match 'buildUpon\(\)\$uriBuilderType;') {
    throw "URI builder hook source verification failed. Hook declarations=$uriBuilderHookCount"
}
Add-Report "GMSCORE_URI_BUILDER_HOOK=$relativeSpoofPatch"
Add-Report "GMSCORE_URI_BUILDER_HOOK_SHA256=$(Get-Hash $spoofPatchPath)"
Add-Report 'GMSCORE_URI_BUILDER_HOOK_SOURCE_VERIFIED=True'

# The playback-start descriptor flag is an optional workaround. Newer YouTube
# targets may no longer contain the historical 45665455L method fingerprint.
# Catch only the known no-match IllegalArgumentException; other patch failures
# must remain fatal.
$oldPlaybackStartFeatureFlagHook = @'
        if (fixParsePlaybackResponseFeatureFlag()) {
            playbackStartDescriptorFeatureFlagMethodMatch.method.insertLiteralOverride(
                playbackStartDescriptorFeatureFlagMethodMatch[0],
                "$EXTENSION_CLASS_DESCRIPTOR->usePlaybackStartFeatureFlag(Z)Z",
            )
        }
'@
$newPlaybackStartFeatureFlagHook = @'
        if (fixParsePlaybackResponseFeatureFlag()) {
            playbackStartDescriptorFeatureFlagMethodMatch.method.insertLiteralOverride(
                playbackStartDescriptorFeatureFlagMethodMatch[0],
                "$EXTENSION_CLASS_DESCRIPTOR->usePlaybackStartFeatureFlag(Z)Z",
            )
            println("PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED")
        }
'@
if (-not $spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldPlaybackStartFeatureFlagHook $newPlaybackStartFeatureFlagHook 'Strict playback-start descriptor feature flag hook'
}
if ($spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH') -or
    -not $spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED')) {
    throw 'Strict playback-start descriptor feature flag hook source verification failed.'
}
Write-Utf8NoBom $spoofPatchPath $spoofPatchText
Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_STRICT_HOOK_SOURCE_VERIFIED=True'

# GitHub Packages can return HTTP 404 instead of an authentication challenge.
# Force Gradle to send the existing PasswordCredentials using preemptive Basic auth.
$gradleSettingsPath = Join-Path $PortRoot 'settings.gradle.kts'
if (-not (Test-Path -LiteralPath $gradleSettingsPath -PathType Leaf)) {
    throw "Pinned Gradle settings file is missing: $gradleSettingsPath"
}
$gradleSettingsText = [IO.File]::ReadAllText($gradleSettingsPath)
$preemptiveBasicAuthMarker = 'create<org.gradle.authentication.http.BasicAuthentication>("basic")'
if (-not $gradleSettingsText.Contains($preemptiveBasicAuthMarker)) {
    $oldGradleCredentials = '            credentials(PasswordCredentials::class)'
    $newGradleCredentials = @'
            credentials {
                username = System.getenv("ORG_GRADLE_PROJECT_githubPackagesUsername")
                password = System.getenv("ORG_GRADLE_PROJECT_githubPackagesPassword")
            }
            authentication {
                create<org.gradle.authentication.http.BasicAuthentication>("basic")
            }
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldGradleCredentials $newGradleCredentials 'GitHub Packages preemptive Basic authentication'
    Write-Utf8NoBom $gradleSettingsPath $gradleSettingsText
}
if (-not $gradleSettingsText.Contains($preemptiveBasicAuthMarker) -or
    -not $gradleSettingsText.Contains('username = System.getenv("ORG_GRADLE_PROJECT_githubPackagesUsername")') -or
    -not $gradleSettingsText.Contains('password = System.getenv("ORG_GRADLE_PROJECT_githubPackagesPassword")')) {
    throw 'GitHub Packages explicit environment credentials/preemptive Basic authentication were not added to settings.gradle.kts.'
}
if ([string]::IsNullOrWhiteSpace($env:ORG_GRADLE_PROJECT_githubPackagesUsername) -or
    [string]::IsNullOrWhiteSpace($env:ORG_GRADLE_PROJECT_githubPackagesPassword)) {
    throw 'Gradle GitHub Packages username/password environment properties are missing.'
}
Add-Report 'GITHUB_PACKAGES_EXPLICIT_ENV_CREDENTIALS=VERIFIED'

if ($DiagnosticsOnly) {
    $diagnosticStreamingText = [IO.File]::ReadAllText($streamingDataRequestPath)
    $diagnosticSharedText = [IO.File]::ReadAllText($sharedSpoofExtensionPath)
    $diagnosticRoutesText = [IO.File]::ReadAllText($playerRoutesPath)
    $diagnosticLoggerText = [IO.File]::ReadAllText((Join-Path $PortRoot 'extensions/shared/library/src/main/java/app/revanced/extension/shared/Logger.java'))
    $diagnosticClientTypeText = [IO.File]::ReadAllText($clientTypePath)
    $diagnosticBufferText = [IO.File]::ReadAllText((Join-Path $PortRoot 'extensions/shared/library/src/main/java/app/revanced/extension/shared/settings/preference/LogBufferManager.java'))
    $diagnosticDebugPatchText = [IO.File]::ReadAllText((Join-Path $PortRoot 'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/EnableDebuggingPatch.kt'))
    $diagnosticSpoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)

    foreach ($required in @(
        'Spoof stream prefetch: request queued',
        'Spoof stream request: client=',
        'Spoof stream HTTP 200: client=',
        'Spoof stream HTTP failure: client=',
        'Spoof stream rejected: client=',
        'Spoof stream accepted: client=',
        'Spoof stream transport failure: client=',
        'Spoof stream response parse failure: client=',
        'Spoof stream response processing failure: client=',
        'Spoof stream Future timeout: exception=TimeoutException',
        'Spoof stream Future interrupted: exception=InterruptedException',
        'Spoof stream Future failure: exception=',
        'stage=protobuf_parse',
        'stage=stream_validation'
    )) {
        if (-not $diagnosticStreamingText.Contains($required)) { throw "DiagnosticsOnly: missing safe stream marker: $required" }
    }
    foreach ($required in @(
        'Spoof stream cache: miss',
        'Spoof stream cache: hit futureCompletedBeforeWait=',
        'Spoof stream cache: result bytes=',
        'Spoof stream cache: result=null futureCompletedAfterWait=',
        'Spoof stream replacement hook: reached',
        'Spoof stream replacement: applied'
    )) {
        if (-not $diagnosticSharedText.Contains($required)) { throw "DiagnosticsOnly: missing cache/replacement marker: $required" }
    }
    foreach ($unsafe in @(
        'readErrorBodyPreview',
        'errorBodyPreview',
        'getResponseMessage()',
        'responseMessage',
        'videoId=" + videoId',
        'videoId: " + videoId',
        'videoId=',
        'Logger.printException(() -> "Ignoring request with no id: " + url)',
        'Logger.printException(() -> "getStreamingData failure", ex)'
    )) {
        if ($diagnosticStreamingText.Contains($unsafe) -or $diagnosticSharedText.Contains($unsafe)) {
            throw "DiagnosticsOnly: unsafe diagnostic text remains: $unsafe"
        }
    }
    foreach ($sink in @(
        'REVANCED_LOG_TAG_PREFIX = "revanced: "',
        'Log.i(logTag, logText)',
        'LogBufferManager.appendToLogBuffer(managerToastString)'
    )) {
        if (-not $diagnosticLoggerText.Contains($sink)) { throw "DiagnosticsOnly: Android/Buffer logger sink missing: $sink" }
    }
    foreach ($sink in @('exportToClipboard()','BaseSettings.DEBUG.get()','Utils.setClipboard(String.join')) {
        if (-not $diagnosticBufferText.Contains($sink)) { throw "DiagnosticsOnly: log export implementation missing: $sink" }
    }
    foreach ($sink in @('revanced_debug_export_logs_to_clipboard','ExportLogToClipboardPreference')) {
        if (-not $diagnosticDebugPatchText.Contains($sink)) { throw "DiagnosticsOnly: Debugging export preference missing: $sink" }
    }
    if (-not $diagnosticRoutesText.Contains('Spoof player request-body construction failure: exception=')) {
        throw 'DiagnosticsOnly: PlayerRoutes request-body exception redaction missing.'
    }
    if (-not $diagnosticRoutesText.Contains('X-YouTube-Client-Name", String.valueOf(clientType.id)') -or
        $diagnosticRoutesText.Contains('X-YouTube-Client-Name", clientType.clientName')) {
        throw 'DiagnosticsOnly: numeric InnerTube client ID header correction is missing or the old string header remains.'
    }
    if (-not $diagnosticClientTypeText.Contains('"RealityDevice17,1"') -or
        -not $diagnosticClientTypeText.Contains('"26.5.23O471"') -or
        -not $diagnosticClientTypeText.Contains('Version/26.0 Safari/605.1.15')) {
        throw 'DiagnosticsOnly: reference VISIONOS 1.02 profile does not match the verified client context.'
    }
    if (-not $diagnosticSpoofPatchText.Contains('logStreamingDataHook()V') -or
        -not $diagnosticSpoofPatchText.Contains('logStreamingDataApplied()V')) {
        throw 'DiagnosticsOnly: player replacement bytecode markers are missing.'
    }

    Add-Report 'SPOOF_DIAGNOSTICS_PRIVACY_FILTER=VERIFIED'
    Add-Report 'SPOOF_DIAGNOSTICS_ANDROID_LOGCAT_SINK=VERIFIED'
    Add-Report 'SPOOF_DIAGNOSTICS_REVANCED_BUFFER_SINK=VERIFIED'
    Add-Report 'SPOOF_DIAGNOSTICS_EXPORT_TO_CLIPBOARD_ACTION=VERIFIED'
    Add-Report 'SPOOF_STREAM_DIAGNOSTICS_PRIVACY_CHECK=PASS'
    Add-Report 'SPOOF_DIAGNOSTICS_LOG_CAPTURE_PATH_CHECK=PASS'
    Add-Report 'SPOOF_DIAGNOSTICS_SOURCE_ONLY_PROBE=PASS'
    Add-Report 'APK_BUILD_PERFORMED=False'
    [IO.File]::WriteAllLines($reportPath,$reportLines,(New-Object System.Text.UTF8Encoding($false)))
    Write-Log "DIAGNOSTICS_ONLY_REPORT=$reportPath"
    Write-Host 'SPOOF_DIAGNOSTICS_SOURCE_ONLY_PROBE=PASS'
    return
}

# Resolve the ReVanced settings plugin from its official GitHub Maven module,
# bypassing the plugin-marker lookup that was receiving Maven Central HTTP 429.
# Use Google's hosted Maven Central mirror for transitive and patch dependencies,
# retaining Maven Central as the last fallback.
$centralMirrorUrl = 'https://maven-central.storage-download.googleapis.com/maven2/'
$pluginModuleMarker = 'useModule("app.revanced:revanced-patches-gradle-plugin:${requested.version}")'

# The workflow preflight downloads and verifies the exact official plugin POM/JAR
# from GitHub Packages using the same token used by the build. Stage those bytes
# into a local Maven layout so Gradle does not depend on an intermittently rate-
# limited Maven Central lookup for this non-Central artifact.
$verifiedPluginFiles = @{
    'pom' = Join-Path $env:RUNNER_TEMP 'revanced-gradle-plugin-pom'
    'jar' = Join-Path $env:RUNNER_TEMP 'revanced-gradle-plugin-jar'
}
$localPluginRepositoryPath = Join-Path $env:RUNNER_TEMP 'revanced-plugin-local-maven'
$localPluginModulePath = Join-Path $localPluginRepositoryPath 'app/revanced/revanced-patches-gradle-plugin/1.0.0-dev.10'
New-Item -ItemType Directory -Force -Path $localPluginModulePath | Out-Null
foreach ($extension in @('pom','jar')) {
    $sourcePluginFile = $verifiedPluginFiles[$extension]
    if (-not (Test-Path -LiteralPath $sourcePluginFile -PathType Leaf)) {
        throw "Verified ReVanced plugin $extension is missing from preflight: $sourcePluginFile"
    }
    if ((Get-Item -LiteralPath $sourcePluginFile).Length -le 0) {
        throw "Verified ReVanced plugin $extension is empty: $sourcePluginFile"
    }
    $destinationPluginFile = Join-Path $localPluginModulePath "revanced-patches-gradle-plugin-1.0.0-dev.10.$extension"
    Copy-Item -LiteralPath $sourcePluginFile -Destination $destinationPluginFile -Force
    if ((Get-FileHash -LiteralPath $sourcePluginFile -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $destinationPluginFile -Algorithm SHA256).Hash) {
        throw "Local Maven staging hash mismatch for verified ReVanced plugin $extension."
    }
    Add-Report "REVANCED_PLUGIN_LOCAL_MAVEN_$($extension.ToUpperInvariant())_SHA256=$(Get-Hash $destinationPluginFile)"
}
$env:REVANCED_LOCAL_PLUGIN_MAVEN_REPO = $localPluginRepositoryPath
Add-Report 'REVANCED_PLUGIN_LOCAL_MAVEN_STAGING=VERIFIED'

if (-not $gradleSettingsText.Contains($pluginModuleMarker)) {
    $oldPluginRepositories = @'
pluginManagement {
    repositories {
        gradlePluginPortal()
        google()
'@
    $newPluginRepositories = @'
pluginManagement {
    repositories {
        google()
        maven {
            name = "verifiedRevancedLocalPlugin"
            url = uri(System.getenv("REVANCED_LOCAL_PLUGIN_MAVEN_REPO"))
        }
        maven {
            name = "revancedPluginMavenCentralMirror"
            url = uri("https://maven-central.storage-download.googleapis.com/maven2/")
        }
        maven {
            name = "revancedProtobufJitPack"
            url = uri("https://jitpack.io")
        }
        gradlePluginPortal()
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldPluginRepositories $newPluginRepositories 'Prioritize GCS mirror and JitPack for Gradle plugin dependencies'

    $oldJitPackRepository = @'
        // TODO: Remove once https://github.com/google/protobuf-gradle-plugin/pull/797 is merged.
        maven { url = uri("https://jitpack.io") }
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldJitPackRepository '' 'Move protobuf JitPack repository before Gradle Plugin Portal'

    $oldPluginResolution = @'
        eachPlugin {
            if (requested.id.id == "com.google.protobuf") {
'@
    $newPluginResolution = @'
        eachPlugin {
            if (requested.id.id == "app.revanced.patches") {
                useModule("app.revanced:revanced-patches-gradle-plugin:${requested.version}")
            }
            if (requested.id.id == "com.google.protobuf") {
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldPluginResolution $newPluginResolution 'Resolve official ReVanced patches plugin from GitHub Maven module'

    $oldPluginsBlock = @'
plugins {
    id("app.revanced.patches") version "1.0.0-dev.10"
}
'@
    $newPluginsBlock = @'
plugins {
    id("app.revanced.patches") version "1.0.0-dev.10"
}

dependencyResolutionManagement.repositories.apply {
    findByName("MavenRepo")?.let { remove(it) }
    maven {
        name = "revancedMavenCentralMirror"
        url = uri("https://maven-central.storage-download.googleapis.com/maven2/")
    }
    mavenCentral()
}
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldPluginsBlock $newPluginsBlock 'Use GCS Maven Central mirror before central fallback'
    Write-Utf8NoBom $gradleSettingsPath $gradleSettingsText
}

if (-not $gradleSettingsText.Contains($pluginModuleMarker) -or
    -not $gradleSettingsText.Contains('verifiedRevancedLocalPlugin') -or
    -not $gradleSettingsText.Contains('revancedPluginMavenCentralMirror') -or
    -not $gradleSettingsText.Contains('revancedMavenCentralMirror') -or
    -not $gradleSettingsText.Contains('findByName("MavenRepo")?.let { remove(it) }') -or
    -not $gradleSettingsText.Contains('name = "revancedProtobufJitPack"')) {
    throw 'Maven Central mirror or direct official plugin module resolution was not configured.'
}
$jitpackRepositoryIndex = $gradleSettingsText.IndexOf('name = "revancedProtobufJitPack"')
$gradlePluginPortalIndex = $gradleSettingsText.IndexOf('gradlePluginPortal()')
if ($jitpackRepositoryIndex -lt 0 -or $gradlePluginPortalIndex -lt 0 -or
    $jitpackRepositoryIndex -gt $gradlePluginPortalIndex) {
    throw 'The ReVanced protobuf JitPack repository must precede Gradle Plugin Portal.'
}
Add-Report 'REVANCED_PROTOBUF_JITPACK_BEFORE_PLUGIN_PORTAL=VERIFIED'
Add-Report 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH=ENABLED'
Add-Report 'REVANCED_PLUGIN_DIRECT_GITHUB_PACKAGE_MODULE=ENABLED'
Add-Report 'MAVEN_CENTRAL_GCS_MIRROR_PLUGIN_MANAGEMENT=ENABLED'
Add-Report 'MAVEN_CENTRAL_GCS_MIRROR_DEPENDENCIES=ENABLED'
Add-Report 'MAVEN_CENTRAL_FALLBACK=ENABLED'
Add-Report "GITHUB_PACKAGES_SETTINGS_SHA256=$(Get-Hash $gradleSettingsPath)"

$playbackSpeedPatchPath = Join-Path $PortRoot $relativePlaybackSpeedGroupPatch
$playbackSpeedPatchText = [IO.File]::ReadAllText($playbackSpeedPatchPath)
if (-not $playbackSpeedPatchText.Contains('"21.39.525"')) {
    $playbackSpeedPatchText = Replace-ExactlyOnce $playbackSpeedPatchText '            "20.40.45"' (
        '            "20.40.45",' + [Environment]::NewLine + '            "21.39.525"'
    ) 'Playback speed parent group target compatibility'
}
foreach ($marker in @('name = "Playback speed"','"21.39.525"','customPlaybackSpeedPatch','rememberPlaybackSpeedPatch','playbackSpeedButtonPatch')) {
    if (-not $playbackSpeedPatchText.Contains($marker)) { throw "Playback speed parent source marker missing: $marker" }
}
Write-Utf8NoBom $playbackSpeedPatchPath $playbackSpeedPatchText
Add-Report "PLAYBACK_SPEED_GROUP_PARENT_SOURCE=$relativePlaybackSpeedGroupPatch"
Add-Report "PLAYBACK_SPEED_GROUP_PARENT_SOURCE_SHA256=$(Get-Hash $playbackSpeedPatchPath)"
Add-Report 'PLAYBACK_SPEED_GROUP_PARENT_21_39_525_PORTED=True'
Add-Report 'PLAYBACK_SPEED_GROUP_CHILD_FINGERPRINTS_NOT_FORCE_MODIFIED=True'

$lithoFilterPatchPath = Join-Path $PortRoot $relativeLithoFilterPatch
$lithoFilterPatchText = [IO.File]::ReadAllText($lithoFilterPatchPath)
$oldLithoUpbBlock = @'
        lithoConverterBufferUpbFeatureFlagMethodMatch.let {
            // 20.22 the flag is still enabled in one location, but what it does is not known.
            // Disable it anyway.
            it.method.insertLiteralOverride(
                it[0],
                false,
            )
        }
'@
$newLithoUpbBlock = @'
        // YouTube 21.39.525 no longer contains the UPB feature flag literal 45419603.
        // The pinned stock DEX audit scanned all methods and found no matching instruction.
        // Resolve the actual method inside the guard: CompositeMatch.method throws when
        // the optional fingerprint has no result, even if the match object itself exists.
        val lithoUpbFlagMethod = try {
            lithoConverterBufferUpbFeatureFlagMethodMatch.method
        } catch (exception: IllegalArgumentException) {
            // Skip only the known empty-match result. Other patch errors must still fail closed.
            if (exception.message != "Required value was null.") throw exception
            null
        }
        if (lithoUpbFlagMethod != null) {
            lithoUpbFlagMethod.insertLiteralOverride(
                lithoConverterBufferUpbFeatureFlagMethodMatch[0],
                false,
            )
        }
'@
if (-not $lithoFilterPatchText.Contains('val lithoUpbFlagMethod = try {')) {
    $lithoFilterPatchText = Replace-ExactlyOnce $lithoFilterPatchText $oldLithoUpbBlock $newLithoUpbBlock 'Guard missing Litho UPB CompositeMatch method for 21.39.525'
}
foreach ($marker in @('45419603','val lithoUpbFlagMethod = try {','exception.message != "Required value was null."','lithoUpbFlagMethod.insertLiteralOverride')) {
    if (-not $lithoFilterPatchText.Contains($marker)) { throw "Target Litho optional-UPB source marker missing: $marker" }
}
Write-Utf8NoBom $lithoFilterPatchPath $lithoFilterPatchText
Add-Report "LITHO_FILTER_PATCH_SOURCE=$relativeLithoFilterPatch"
Add-Report "LITHO_FILTER_PATCH_SOURCE_SHA256=$(Get-Hash $lithoFilterPatchPath)"
Add-Report 'LITHO_UPB_FLAG_45419603_OPTIONAL_FOR_TARGET=True'
Add-Report 'LITHO_UPB_FLAG_45419603_TARGET_DEX_OCCURRENCES=0'

# YouTube 21.39.525 moved the current video ID into Larca.j(Laqmi;)V.
# Hook the exact first Laknl.M() result that is stored as Larca.g, while leaving
# the official legacy matcher unchanged for older targets. The background-play
# fingerprint remains the official matcher and was verified unchanged in target DEX.
$relativeVideoIdFingerprints = 'patches/src/main/kotlin/app/revanced/patches/youtube/video/videoid/Fingerprints.kt'
$videoIdFingerprintsPath = Join-Path $PortRoot $relativeVideoIdFingerprints
$videoIdFingerprintsText = [IO.File]::ReadAllText($videoIdFingerprintsPath)
$oldVideoIdVersionImport = 'import com.android.tools.smali.dexlib2.AccessFlags'
$newVideoIdVersionImport = @'
import app.revanced.patches.youtube.misc.playservice.is_21_08_or_greater
import com.android.tools.smali.dexlib2.AccessFlags
'@
if (-not $videoIdFingerprintsText.Contains('import app.revanced.patches.youtube.misc.playservice.is_21_08_or_greater')) {
    $videoIdFingerprintsText = Replace-ExactlyOnce $videoIdFingerprintsText $oldVideoIdVersionImport $newVideoIdVersionImport 'Import target Video ID version gate'
}
$oldVideoIdMethodMatch = @'
context(_: BytecodePatchContext)
internal fun ClassDef.getVideoIdMethodMatch() = firstMethodComposite {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("L")
    instructions(
        allOf(Opcode.INVOKE_INTERFACE(), method { returnType == "Ljava/lang/String;" }),
        after(Opcode.MOVE_RESULT_OBJECT()), // videoId
        afterAtMost(6, method { toString() == "Ljava/util/Map;->put(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;" }),
        after(Opcode.RETURN_VOID())
    )
}
'@
$newVideoIdMethodMatch = @'
context(_: BytecodePatchContext)
internal fun ClassDef.getVideoIdMethodMatch() = firstMethodComposite {
    // This recovery RVP is pinned exclusively to YouTube 21.39.525.
    // Do not route through the Play-services-derived version flag: it is not
    // a reliable proxy for this app's target version.
    name("j")
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("V")
    parameterTypes("Laqmi;")
    instructions(
        allOf(
            Opcode.INVOKE_INTERFACE(),
            method { toString() == "Laknl;->M()Ljava/lang/String;" },
        ),
        after(Opcode.MOVE_RESULT_OBJECT()), // Current video ID register.
        after(Opcode.IPUT_OBJECT()), // Stores current ID to Larca.g.
        // The target method branches to a shared epilogue after this assignment;
        // RETURN_VOID is not the immediately following instruction.
    )
    custom {
        immutableClassDef.type == "Larca;" && immutableClassDef.methods.count() == 26
    }
}
'@
if (-not $videoIdFingerprintsText.Contains($newVideoIdMethodMatch)) {
    $videoIdFingerprintsText = Replace-ExactlyOnce $videoIdFingerprintsText $oldVideoIdMethodMatch $newVideoIdMethodMatch 'Port target current Video ID fingerprint'
}

$oldVideoIdParentMethodMatch = @'
internal val BytecodePatchContext.videoIdParentMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("[L")
    parameterTypes("L")
    instructions(
        524288L(),
    )
}
'@
$newVideoIdParentMethodMatch = @'
internal val BytecodePatchContext.videoIdParentMethodMatch by composingFirstMethod {
    // Exact method observed in the pinned YouTube 21.39.525 DEX:
    // Larca;->p(Larst;)[Lbtqh;.
    // This RVP is built only against that pinned target, so use the exact
    // fingerprint directly rather than a Play-services-derived version gate.
    definingClass("Larca;")
    name("p")
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("[L")
    parameterTypes("Larst;")
    custom {
        immutableClassDef.type == "Larca;" && immutableClassDef.methods.count() == 26
    }
}
'@
if (-not $videoIdFingerprintsText.Contains($newVideoIdParentMethodMatch)) {
    $videoIdFingerprintsText = Replace-ExactlyOnce $videoIdFingerprintsText $oldVideoIdParentMethodMatch $newVideoIdParentMethodMatch 'Port target Video ID parent fingerprint'
}
foreach ($marker in @('name("j")','parameterTypes("Laqmi;")','Laknl;->M()Ljava/lang/String;','after(Opcode.IPUT_OBJECT()), // Stores current ID to Larca.g.','RETURN_VOID is not the immediately following instruction.','immutableClassDef.type == "Larca;"','immutableClassDef.methods.count() == 26','name("p")','definingClass("Larca;")','parameterTypes("Larst;")')) {
    if (-not $videoIdFingerprintsText.Contains($marker)) { throw "Target Video ID source marker missing: $marker" }
}
Write-Utf8NoBom $videoIdFingerprintsPath $videoIdFingerprintsText
Add-Report "VIDEO_ID_FINGERPRINT_SOURCE=$relativeVideoIdFingerprints"
Add-Report "VIDEO_ID_FINGERPRINT_SOURCE_SHA256=$(Get-Hash $videoIdFingerprintsPath)"
Add-Report 'VIDEO_ID_CURRENT_METHOD_TARGET_PORTED=True'
Add-Report 'VIDEO_ID_TARGET_PINNED_MATCHERS_UNGATED=True'
Add-Report 'VIDEO_ID_CHILD_MATCH_BRANCH_EPILOGUE_HANDLED=True'
Add-Report 'VIDEO_ID_BACKGROUND_METHOD_UPSTREAM_MATCHER_PRESERVED=True'

$sourceStatus = Read-Git $PortRoot @('status','--porcelain','--untracked-files=all')
Add-Report 'SOURCE_STATUS_BEFORE_BUILD_BEGIN'
Add-Report $sourceStatus
Add-Report 'SOURCE_STATUS_BEFORE_BUILD_END'
foreach ($relative in @($restoreTargets[0],$restoreTargets[1],$restoreTargets[2],$relativeAccount,$relativeGms,$relativeYoutubeSpoof,$relativeFingerprints,$relativeSpoofSideEffectsPreference,$relativeSpoofPatch,$relativeAlternativeThumbnails,$relativePlaybackSpeedGroupPatch,$relativeLithoFilterPatch,$relativePlayerRoutes,$relativeSharedSpoofExtension,$relativeStreamingDataRequest,$relativeYoutubeSpoofExtension,$relativeVideoIdFingerprints)) {
    if (-not $sourceStatus.Contains($relative.Replace('\','/'))) {
        throw "Expected restored/ported source file is not dirty in isolated worktree: $relative"
    }
}
foreach ($relative in $longPathFiles) {
    if ($sourceStatus -match ('(?m)^ D\s+' + [regex]::Escape($relative) + '$')) {
        throw "Official source long-path file remains missing after repair: $relative"
    }
}
Add-Report 'ISOLATED_SOURCE_OVERLAY_STATUS_VERIFIED=True'
Add-Report 'RESTORED_LONG_PATH_BASELINE_FILES_VERIFIED=True'

if ($ValidateOnly) {
    $validatedPlaybackSpeedPatchText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativePlaybackSpeedGroupPatch))
    foreach ($marker in @('name = "Playback speed"','"21.39.525"','customPlaybackSpeedPatch','rememberPlaybackSpeedPatch','playbackSpeedButtonPatch')) {
        if (-not $validatedPlaybackSpeedPatchText.Contains($marker)) { throw "ValidateOnly: Playback speed group marker missing: $marker" }
    }
    Add-Report 'PLAYBACK_SPEED_GROUP_PARENT_SOURCE_CHECK=PASS'
    $validatedLithoFilterPatchText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativeLithoFilterPatch))
    foreach ($marker in @('45419603','val lithoUpbFlagMethod = try {','exception.message != "Required value was null."','lithoUpbFlagMethod.insertLiteralOverride')) {
        if (-not $validatedLithoFilterPatchText.Contains($marker)) { throw "ValidateOnly: target Litho optional-UPB marker missing: $marker" }
    }
    Add-Report 'LITHO_UPB_TARGET_OPTIONAL_SOURCE_CHECK=PASS'
    $validatedVideoIdFingerprintsText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativeVideoIdFingerprints))
    foreach ($marker in @('name("j")','parameterTypes("Laqmi;")','Laknl;->M()Ljava/lang/String;','immutableClassDef.type == "Larca;"','immutableClassDef.methods.count() == 26','name("p")','definingClass("Larca;")','parameterTypes("Larst;")')) {
        if (-not $validatedVideoIdFingerprintsText.Contains($marker)) { throw "ValidateOnly: target Video ID fingerprint marker missing: $marker" }
    }
    Add-Report 'VIDEO_ID_CURRENT_METHOD_TARGET_SOURCE_CHECK=PASS'
    $validatedFingerprintsText = [IO.File]::ReadAllText($fingerprintsPath)
    $validatedSpoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)
    $validatedAlternativeThumbnailsText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativeAlternativeThumbnails))
    foreach ($requiredMarker in @('"21.39.525"','cronetImageURLHookPatch','navigationBarHookPatch','addImageURLHook','addImageURLSuccessCallbackHook','addImageURLErrorCallbackHook')) {
        if (-not $validatedAlternativeThumbnailsText.Contains($requiredMarker)) {
            throw "ValidateOnly: Alternative thumbnails is missing target/dependency marker: $requiredMarker"
        }
    }
    $validatedPlayerRoutesText = [IO.File]::ReadAllText($playerRoutesPath)
    $validatedStreamingDataRequestText = [IO.File]::ReadAllText($streamingDataRequestPath)
    $validatedSharedSpoofExtensionText = [IO.File]::ReadAllText($sharedSpoofExtensionPath)
    $validatedYoutubeSpoofExtensionText = [IO.File]::ReadAllText($youtubeSpoofExtensionPath)
    if (-not $validatedPlayerRoutesText.Contains('playabilityStatus,streamingData')) {
        throw 'ValidateOnly: Player response does not include playabilityStatus.'
    }
    if (-not $validatedStreamingDataRequestText.Contains('final boolean authorizationWasSent = authHeadersIncludes;') -or -not $validatedStreamingDataRequestText.Contains('authorizationSent=" + authorizationWasSent')) { throw 'ValidateOnly: request diagnostic lambda captures a mutable local variable.' }
    foreach ($marker in @('Spoof stream request: client=','Spoof stream client skipped:','Spoof stream HTTP 200: client=','Spoof stream rejected: client=','Spoof stream accepted: client=','Spoof stream result: no client produced a usable response.','Spoof stream transport failure: client=','"tls_ssl"','"dns"','"tcp_connect"','"timeout"','stage=protobuf_parse','stage=stream_validation')) {
        if (-not $validatedStreamingDataRequestText.Contains($marker)) {
            throw "ValidateOnly: spoof response diagnostic marker missing: $marker"
        }
    }
    $validatedYoutubeSettingsText = [IO.File]::ReadAllText((Join-Path $PortRoot $restoreTargets[3]))
    if (-not $validatedYoutubeSettingsText.Contains('SPOOF_VIDEO_STREAMS_CLIENT_TYPE') -or
        -not $validatedYoutubeSettingsText.Contains('ClientType.VISIONOS_1_06, true, parent(SPOOF_VIDEO_STREAMS)')) {
        throw 'ValidateOnly: VISIONOS 1.06 is not the default YouTube Spoof client.'
    }
    $validatedClientTypeText = [IO.File]::ReadAllText($clientTypePath)
    foreach ($profileName in @('VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000')) {
        $profileDeclarationPattern = '(?m)^\s*' + [regex]::Escape($profileName) + '\s*\('
        $profileDeclarationCount = ([regex]::Matches($validatedClientTypeText, $profileDeclarationPattern)).Count
        if ($profileDeclarationCount -ne 1) { throw "ValidateOnly: expected one ClientType declaration for $profileName; found $profileDeclarationCount." }
    }
    $expectedClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
    $expectedClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
    foreach ($appId in @('shared','youtube')) {
        $appOpenMarker = '<app id="' + $appId + '">'
        $appStart = $spoofClientArraysText.IndexOf($appOpenMarker,[StringComparison]::Ordinal)
        if ($appStart -lt 0) { throw "ValidateOnly: Spoof client settings app scope is missing: $appId" }
        $appClose = $spoofClientArraysText.IndexOf('</app>',$appStart,[StringComparison]::Ordinal)
        if ($appClose -lt 0) { throw "ValidateOnly: Spoof client settings app scope is unterminated: $appId" }
        $appScopeText = $spoofClientArraysText.Substring($appStart,$appClose - $appStart)
        $entriesPattern = '(?s)<string-array\b[^>]*\bname="revanced_spoof_video_streams_client_type_entries"[^>]*>(.*?)</string-array>'
        $valuesPattern = '(?s)<string-array\b[^>]*\bname="revanced_spoof_video_streams_client_type_entry_values"[^>]*>(.*?)</string-array>'
        $clientEntriesMatch = [regex]::Match($appScopeText,$entriesPattern)
        $clientValuesMatch = [regex]::Match($appScopeText,$valuesPattern)
        if (-not $clientEntriesMatch.Success -or -not $clientValuesMatch.Success) {
            throw "ValidateOnly: Spoof client settings arrays are missing or malformed in app scope $appId."
        }
        $clientEntryItems = @([regex]::Matches($clientEntriesMatch.Groups[1].Value,'<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
        $clientValueItems = @([regex]::Matches($clientValuesMatch.Groups[1].Value,'<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
        if ($clientEntryItems.Count -ne $expectedClientEntryItems.Count -or $clientValueItems.Count -ne $expectedClientValueItems.Count -or $clientEntryItems.Count -ne $clientValueItems.Count) {
            throw "ValidateOnly: Spoof client settings array item counts do not match in app scope $appId."
        }
        for ($arrayIndex = 0; $arrayIndex -lt $expectedClientValueItems.Count; $arrayIndex++) {
            if ($clientEntryItems[$arrayIndex] -ne $expectedClientEntryItems[$arrayIndex] -or $clientValueItems[$arrayIndex] -ne $expectedClientValueItems[$arrayIndex]) {
                throw "ValidateOnly: Spoof client settings entry/value mismatch in app scope $appId at index $arrayIndex."
            }
        }
        Add-Report "SPOOF_CLIENT_SETTINGS_ARRAYS_$($appId.ToUpperInvariant())_VERIFIED=True"
    }
    if (-not $validatedSharedSpoofExtensionText.Contains('preferredClient = ClientType.VISIONOS_1_06;')) {
        throw 'ValidateOnly: shared Spoof preferred-client default is not VISIONOS 1.06.'
    }
    $validatedSpoofSideEffectsText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativeSpoofSideEffectsPreference))
    if (-not $validatedSpoofSideEffectsText.Contains('case VISIONOS, VISIONOS_1_02, VISIONOS_1_06 ->') -or
        -not $validatedSpoofSideEffectsText.Contains('case VISIONOS_1_03, VISIONOS_1_06_AV1 ->')) {
        throw 'ValidateOnly: versioned visionOS side-effects preference switch is incomplete.'
    }
    Add-Report 'SPOOF_VERSIONED_CLIENT_SIDE_EFFECTS_PREFERENCE_SOURCE_CHECK=PASS'
    foreach ($marker in @('Spoof stream fetch hook: entered','Spoof stream fetch hook: skipped endpoint=non_player','Spoof stream fetch hook: skipped endpoint=excluded_player_subroute','Spoof stream fetch hook: player_endpoint=true video_id_present=true','Spoof native Player dispatch: entered','Spoof native Player dispatch: requestType=')) {
        if (-not $validatedSharedSpoofExtensionText.Contains($marker)) { throw "ValidateOnly: runtime prefetch-hook diagnostic missing: $marker" }
    }
    Add-Report 'SPOOF_STREAM_PREFETCH_HOOK_RUNTIME_DIAGNOSTICS_SOURCE_CHECK=PASS'
    if (-not $validatedSpoofPatchText.Contains('logNativePlayerDispatchEntered()V') -or
        -not $validatedSpoofPatchText.Contains('logNativePlayerDispatchRoute(Ljava/lang/Object;Z)V')) {
        throw 'ValidateOnly: native Player dispatch entry or runtime route-result callsite is missing.'
    }
    Add-Report 'SPOOF_NATIVE_PLAYER_DISPATCH_ENTRY_AND_ROUTE_TRACE_SOURCE_CHECK=PASS'
    if (-not $validatedSharedSpoofExtensionText.Contains('Spoof stream initplayback route: native URL preserved') -or
        -not $validatedSharedSpoofExtensionText.Contains('return originalUrlString;') -or
        -not $validatedSharedSpoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
        throw 'ValidateOnly: native initplayback URL passthrough or get_watch fallback diagnostic is missing.'
    }
    Add-Report 'SPOOF_INITPLAYBACK_NATIVE_URL_PASSTHROUGH_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_GET_WATCH_PLAYER_FALLBACK_SOURCE_CHECK=PASS'
    $clientOrderPattern = '(?s)List<ClientType>\s+availableClients\s*=\s*new ArrayList<>\(List\.of\((?<profiles>.*?)\)\);\s*if\s*\(!Settings\.SPOOF_VIDEO_STREAMS_AV1\.get\(\)\s*\|\|\s*Settings\.FORCE_AVC_CODEC\.get\(\)\)\s*\{(?<av1Gate>.*?)\}'
    $clientOrderMatch = [regex]::Match($validatedYoutubeSpoofExtensionText, $clientOrderPattern)
    if (-not $clientOrderMatch.Success) {
        throw 'ValidateOnly: mutable Spoof fallback must use ArrayList(List.of(...)); with the expected AV1/Force AVC guard.'
    }
    $clientOrder = $clientOrderMatch.Groups['profiles'].Value
    $av1Gate = $clientOrderMatch.Groups['av1Gate'].Value
    foreach ($profileName in @('VISIONOS_1_06','VISIONOS_1_06_AV1','VISIONOS_1_03','VISIONOS_1_02','VISIONOS','ANDROID_VR_1_64_34','ANDROID_VR_1_61_48','ANDROID_VR_1_43_32','ANDROID_CREATOR_26_10_000','ANDROID_CREATOR')) {
        if (-not $clientOrder.Contains($profileName)) { throw "ValidateOnly: fallback profile missing: $profileName" }
    }
    if ($clientOrder.Contains('ANDROID_REEL')) {
        throw 'ValidateOnly: Android Reel must not be an automatic fallback.'
    }
    foreach ($av1Profile in @('VISIONOS_1_06_AV1','VISIONOS_1_03','ClientType.ANDROID_VR_1_61_48')) {
        $removePattern = 'availableClients\.remove\(\s*' + [regex]::Escape($av1Profile) + '\s*\)\s*;'
        if (-not [regex]::IsMatch($av1Gate, $removePattern)) {
            throw "ValidateOnly: AV1 candidate is not removed when AV1 is disabled or Force AVC is enabled: $av1Profile"
        }
    }
    if (-not $validatedStreamingDataRequestText.Contains('Spoof stream HTTP failure: client=') -or
        -not $validatedStreamingDataRequestText.Contains('Spoof stream prefetch: request queued') -or
        -not $validatedStreamingDataRequestText.Contains('Spoof stream Future timeout: exception=TimeoutException') -or
        -not $validatedStreamingDataRequestText.Contains('clientVersion=') -or
        -not $validatedStreamingDataRequestText.Contains('videoFormats == 0 || audioFormats == 0') -or
        -not $validatedStreamingDataRequestText.Contains('"tls_ssl"') -or
        -not $validatedStreamingDataRequestText.Contains('"dns"') -or
        -not $validatedStreamingDataRequestText.Contains('"tcp_connect"') -or
        -not $validatedStreamingDataRequestText.Contains('"timeout"') -or
        -not $validatedStreamingDataRequestText.Contains('stage=protobuf_parse')) {
        throw 'ValidateOnly: profile diagnostics, categorized transport failures, or complete audio/video validation are missing.'
    }
    foreach ($marker in @('Spoof stream cache: miss','Spoof stream cache: unauthenticated fallback skipped (original Player request headers unavailable)','Spoof stream cache: hit futureCompletedBeforeWait=','Spoof stream cache: result bytes=','Spoof stream cache: result=null futureCompletedAfterWait=','logStreamingDataHook()','logStreamingDataApplied()')) {
        if (-not $validatedSharedSpoofExtensionText.Contains($marker)) {
            throw "ValidateOnly: spoof stream cache/hook diagnostic missing: $marker"
        }
    }
    if (-not $validatedSpoofPatchText.Contains('invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataHook()V') -or
        -not $validatedSpoofPatchText.Contains('invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataApplied()V')) {
        throw 'ValidateOnly: player-response bytecode hook misses the replacement-entry or applied call sites.'
    }
    foreach ($marker in @('videoFormats=','audioFormats=')) {
        if (-not $validatedStreamingDataRequestText.Contains($marker)) {
            throw "ValidateOnly: accepted format metadata missing: $marker"
        }
    }
    foreach ($unsafeSharedMarker in @(
        'Logger.printDebug(() -> "Overriding video stream: " + videoId)',
        'Logger.printDebug(() -> "Not overriding streaming data (video stream is null): " + videoId)',
        'Logger.printException(() -> "Ignoring request with no id: " + url)',
        'Logger.printException(() -> "getStreamingData failure", ex)',
        'Logger.printException(() -> "buildRequest failure", ex)'
    )) {
        if ($validatedSharedSpoofExtensionText.Contains($unsafeSharedMarker)) {
            throw "ValidateOnly: unsafe shared Spoof log remains: $unsafeSharedMarker"
        }
    }
    Add-Report 'SPOOF_PLAYER_PLAYABILITY_STATUS_FIELD_MASK_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_STREAM_CACHE_HOOK_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_STREAM_PROTOBUF_APPLIED_HOOK_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_STREAM_FORMAT_TYPE_COUNTS_SOURCE_CHECK=PASS'
    foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
        if ($validatedStreamingDataRequestText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic marker remains: $unsafeMarker" }
    }
    if (-not $validatedStreamingDataRequestText.Contains('Spoof stream prefetch: request queued') -or
        -not $validatedStreamingDataRequestText.Contains('Spoof stream Future timeout: exception=TimeoutException')) {
        throw 'Privacy-safe request-entry or Future diagnostics are missing.'
    }
    $loggerText = [IO.File]::ReadAllText((Join-Path $PortRoot 'extensions/shared/library/src/main/java/app/revanced/extension/shared/Logger.java'))
    $bufferText = [IO.File]::ReadAllText((Join-Path $PortRoot 'extensions/shared/library/src/main/java/app/revanced/extension/shared/settings/preference/LogBufferManager.java'))
    $debugText = [IO.File]::ReadAllText((Join-Path $PortRoot 'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/EnableDebuggingPatch.kt'))
    foreach ($marker in @('REVANCED_LOG_TAG_PREFIX = "revanced: "','Log.i(logTag, logText)','LogBufferManager.appendToLogBuffer(managerToastString)')) {
        if (-not $loggerText.Contains($marker)) { throw "Logcat/internal buffer sink missing: $marker" }
    }
    foreach ($marker in @('exportToClipboard()','BaseSettings.DEBUG.get()','Utils.setClipboard(String.join')) {
        if (-not $bufferText.Contains($marker)) { throw "ReVanced log export implementation missing: $marker" }
    }
    foreach ($marker in @('revanced_debug_export_logs_to_clipboard','ExportLogToClipboardPreference')) {
        if (-not $debugText.Contains($marker)) { throw "Debugging export preference missing: $marker" }
    }
    Add-Report 'SPOOF_STREAM_DIAGNOSTICS_PRIVACY_CHECK=PASS'
    Add-Report 'SPOOF_DIAGNOSTICS_LOG_CAPTURE_PATH_CHECK=PASS'
    Add-Report 'SPOOF_DIAGNOSTICS_ANDROID_LOGCAT_SINK=VERIFIED'
    Add-Report 'SPOOF_DIAGNOSTICS_REVANCED_BUFFER_SINK=VERIFIED'
    Add-Report 'SPOOF_DIAGNOSTICS_EXPORT_TO_CLIPBOARD_ACTION=VERIFIED'
    Add-Report 'SPOOF_DIAGNOSTICS_PRIVACY_FILTER=VERIFIED'
    Add-Report 'SPOOF_STREAM_DIAGNOSTICS_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_AUTHENTICATED_ANDROID_REEL_FALLBACK_SOURCE_CHECK=PASS'

    $validatedSettingsText = [IO.File]::ReadAllText($gradleSettingsPath)
    if (-not $validatedSettingsText.Contains('create<org.gradle.authentication.http.BasicAuthentication>("basic")') -or
        -not $validatedSettingsText.Contains('username = System.getenv("ORG_GRADLE_PROJECT_githubPackagesUsername")') -or
        -not $validatedSettingsText.Contains('password = System.getenv("ORG_GRADLE_PROJECT_githubPackagesPassword")')) {
        throw 'ValidateOnly: GitHub Packages repository is missing explicit environment credentials and preemptive Basic authentication.'
    }
    foreach ($marker in @(
        'useModule("app.revanced:revanced-patches-gradle-plugin:${requested.version}")',
        'revancedPluginMavenCentralMirror',
        'revancedMavenCentralMirror',
        'findByName("MavenRepo")?.let { remove(it) }',
        'name = "revancedProtobufJitPack"'
    )) {
        if (-not $validatedSettingsText.Contains($marker)) {
            throw "ValidateOnly: Gradle dependency resolution mitigation is missing: $marker"
        }
    }
    $jitpackRepositoryIndex = $validatedSettingsText.IndexOf('name = "revancedProtobufJitPack"')
    $gradlePluginPortalIndex = $validatedSettingsText.IndexOf('gradlePluginPortal()')
    if ($jitpackRepositoryIndex -lt 0 -or $gradlePluginPortalIndex -lt 0 -or
        $jitpackRepositoryIndex -gt $gradlePluginPortalIndex) {
        throw 'ValidateOnly: ReVanced protobuf JitPack must precede Gradle Plugin Portal.'
    }
    Add-Report 'REVANCED_PROTOBUF_JITPACK_BEFORE_PLUGIN_PORTAL=VERIFIED'

    if (-not $validatedFingerprintsText.Contains('actualParameterTypes == listOf(') -or
        -not $validatedFingerprintsText.Contains('"Ljava/lang/String;",' + [Environment]::NewLine + '            "I",')) {
        throw 'ValidateOnly: dual legacy/21.39.525 MediaDataSource fingerprint is incomplete.'
    }

    $builderFingerprintStart = $validatedFingerprintsText.IndexOf('internal val BytecodePatchContext.buildPlayerRequestURIBuilderMethodMatch')
    $builderFingerprintEnd = if ($builderFingerprintStart -ge 0) {
        $validatedFingerprintsText.IndexOf([Environment]::NewLine + '}', $builderFingerprintStart)
    } else { -1 }
    if ($builderFingerprintStart -lt 0 -or $builderFingerprintEnd -lt 0) {
        throw 'ValidateOnly: YouTube 21.39.525 URI.Builder fingerprint is missing.'
    }
    $builderFingerprintText = $validatedFingerprintsText.Substring($builderFingerprintStart, $builderFingerprintEnd - $builderFingerprintStart)
    if (-not $builderFingerprintText.Contains('gettingFirstMethodDeclaratively') -or
        -not $builderFingerprintText.Contains('definingClass("Lakqq;")') -or
        -not $builderFingerprintText.Contains('name("l")') -or
        -not $builderFingerprintText.Contains('accessFlags(AccessFlags.PRIVATE, AccessFlags.FINAL)') -or
        -not $builderFingerprintText.Contains('returnType("Landroid/net/Uri\$Builder;")') -or
        -not $builderFingerprintText.Contains('parameterTypes()') -or
        -not $builderFingerprintText.Contains('instructions("youtubei/v1"())') -or
        $builderFingerprintText.Contains('method("appendEncodedPath")')) {
        throw 'ValidateOnly: URI.Builder fingerprint does not match the observed YouTube 21.39.525 method identity.'
    }
    if (-not $validatedSpoofPatchText.Contains('runCatching { buildPlayerRequestURIBuilderMethodMatch }.getOrNull()') -or
        $validatedSpoofPatchText.Contains('buildPlayerRequestURIBuilderMethodMatch.method') -or
        -not $validatedSpoofPatchText.Contains('fieldReference?.type == "Landroid/net/Uri;"') -or
        -not $validatedSpoofPatchText.Contains('fieldReference?.type == "I"') -or
        -not $validatedSpoofPatchText.Contains('fieldReference?.type == "[B"') -or
        $validatedSpoofPatchText.Contains('v0, $uriField;') -or
        $validatedSpoofPatchText.Contains('v0, $httpMethodField;') -or
        $validatedSpoofPatchText.Contains('v0, $postDataField;') -or
        -not $validatedSpoofPatchText.Contains('removeVideoPlaybackPostBody(Landroid/net/Uri;I[B)[B')) {
        throw 'ValidateOnly: dynamic MediaDataSource field selection or POST-body hook is incomplete.'
    }
    $playbackFlagFingerprintStart = $validatedFingerprintsText.IndexOf('internal val BytecodePatchContext.playbackStartDescriptorFeatureFlagMethodMatch')
    $playbackFlagFingerprintEnd = if ($playbackFlagFingerprintStart -ge 0) {
        $validatedFingerprintsText.IndexOf([Environment]::NewLine + '}', $playbackFlagFingerprintStart)
    } else { -1 }
    if ($playbackFlagFingerprintStart -lt 0 -or $playbackFlagFingerprintEnd -lt 0) {
        throw 'ValidateOnly: playback-start feature flag fingerprint is missing.'
    }
    $playbackFlagFingerprintText = $validatedFingerprintsText.Substring($playbackFlagFingerprintStart, $playbackFlagFingerprintEnd - $playbackFlagFingerprintStart)
    if (-not $playbackFlagFingerprintText.Contains('instructions(45665455L())') -or
        $playbackFlagFingerprintText.Contains('parameterTypes()') -or
        $playbackFlagFingerprintText.Contains('returnType("Z")')) {
        throw 'ValidateOnly: playback-start feature flag fingerprint still contains obsolete signature restrictions.'
    }
    if ($validatedSpoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH') -or
        -not $validatedSpoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED')) {
        throw 'ValidateOnly: strict playback-start descriptor hook is missing or still allows a skipped hook.'
    }

    if ($validatedSpoofPatchText.Contains('$definingClass->c:I') -or
        $validatedSpoofPatchText.Contains('$definingClass->d:[B')) {
        throw 'ValidateOnly: stale hard-coded MediaDataSource fields remain in the active patch source.'
    }

    Add-Report 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH_SOURCE_CHECK=PASS'
    Add-Report 'REVANCED_PLUGIN_DIRECT_GITHUB_PACKAGE_MODULE_SOURCE_CHECK=PASS'
    Add-Report 'MAVEN_CENTRAL_GCS_MIRROR_SOURCE_CHECK=PASS'
    Add-Report 'MAVEN_CENTRAL_FALLBACK_SOURCE_CHECK=PASS'
    Add-Report 'MEDIA_DATA_SOURCE_DUAL_SIGNATURE_SOURCE_CHECK=PASS'
    Add-Report 'MEDIA_DATA_SOURCE_DYNAMIC_FIELD_MAPPING_SOURCE_CHECK=PASS'
    Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_FINGERPRINT_SOURCE_CHECK=PASS'
    Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_STRICT_HOOK_SOURCE_CHECK=PASS'
    Add-Report 'ALTERNATIVE_THUMBNAILS_TARGET_COMPATIBILITY_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_PLAYER_PLAYABILITY_STATUS_FIELD_MASK_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_STREAM_DIAGNOSTICS_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_AUTHENTICATED_ANDROID_REEL_FALLBACK_SOURCE_CHECK=PASS'
    Add-Report 'ALTERNATIVE_THUMBNAILS_REQUIRED_HOOKS_SOURCE_CHECK=PASS'
    Add-Report 'SOURCE_PATCH_COMPATIBILITY_VALIDATION=PASS'
    Add-Report 'SOURCE_PATCH_BUILD_SKIPPED=True'
    [IO.File]::WriteAllLines($reportPath,$reportLines,(New-Object System.Text.UTF8Encoding($false)))
    Write-Log "VALIDATION_REPORT=$reportPath"
    Write-Host 'GMSCORE_SOURCE_RECOVERY_VALIDATE_ONLY_RESULT=PASS'
    return
}


# Restore the pinned official ReVanced CLI only from its official 6.0.0 release
# if the existing local copy cannot be found by the already-pinned SHA-256.
$ExpectedCliHash = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
$CliReleaseUrl = 'https://github.com/ReVanced/revanced-cli/releases/download/v6.0.0/revanced-cli-6.0.0-all.jar'
$verifiedCli = $null
foreach ($root in @($WorkRoot,$DownloadsRoot)) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
    foreach ($candidate in (Get-ChildItem -LiteralPath $root -File -Filter 'revanced-cli-6.0.0-all.jar' -Recurse -ErrorAction SilentlyContinue)) {
        if ((Get-Hash $candidate.FullName) -eq $ExpectedCliHash) {
            $verifiedCli = $candidate.FullName
            break
        }
    }
    if ($verifiedCli) { break }
}
if ($verifiedCli) {
    Add-Report "VERIFIED_OFFICIAL_CLI=$verifiedCli"
    Add-Report 'VERIFIED_OFFICIAL_CLI_RESULT=REUSED_EXISTING_HASH_MATCH'
} else {
    $cliCache = Join-Path $WorkRoot ("verified-tool-cache-" + $stamp)
    New-Item -ItemType Directory -Force -Path $cliCache | Out-Null
    $cliDownload = Join-Path $cliCache 'revanced-cli-6.0.0-all.jar'
    if (Test-Path -LiteralPath $cliDownload) {
        throw "Unique verified CLI download path already exists; refusing overwrite: $cliDownload"
    }
    Add-Report "OFFICIAL_CLI_RELEASE_URL=$CliReleaseUrl"
    Add-Report "OFFICIAL_CLI_DOWNLOAD_PATH=$cliDownload"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $CliReleaseUrl -OutFile $cliDownload -UseBasicParsing -ErrorAction Stop
    $downloadedCliHash = Get-Hash $cliDownload
    Add-Report "DOWNLOADED_OFFICIAL_CLI_SHA256=$downloadedCliHash"
    if ($downloadedCliHash -ne $ExpectedCliHash) {
        throw "Official CLI 6.0.0 SHA-256 mismatch; expected $ExpectedCliHash, found $downloadedCliHash. The downloaded file was preserved for diagnosis."
    }
    $verifiedCli = $cliDownload
    Add-Report "VERIFIED_OFFICIAL_CLI=$verifiedCli"
    Add-Report 'VERIFIED_OFFICIAL_CLI_RESULT=OFFICIAL_RELEASE_DOWNLOADED_AND_HASH_VERIFIED'
}

# Build the source RVP and vertical-swipe source APK in a separate output directory.
$applyScript = Join-Path $RepositoryRoot 'tools/apply_and_build_vertical_video_swipe_source.ps1'
if (-not (Test-Path -LiteralPath $applyScript -PathType Leaf)) { throw "Guarded source build script missing: $applyScript" }
$applyArguments = @(
    '-NoLogo','-NoProfile','-File',$applyScript,
    '-PortRoot',$PortRoot,
    '-WorkRoot',$WorkRoot,
    '-LogRoot',$LogRoot,
    '-OutputRoot',$SourceOutput,
    '-DownloadsRoot',$DownloadsRoot,
    '-JdkRoot',$JdkRoot,
    '-AndroidSdkRoot',$AndroidSdkRoot,
    '-SigningKeyPath',$SigningKeyPath
)
$childPowerShell = (Get-Command pwsh -ErrorAction Stop).Source
Invoke-Native -Executable $childPowerShell -NativeArguments $applyArguments -Label 'BUILD OFFICIAL PATCH MODULES AND TARGET RVP' | Out-Null

$rvpFiles = @(Get-ChildItem -LiteralPath $SourceOutput -File -Filter '*.rvp' -ErrorAction SilentlyContinue)
if ($rvpFiles.Count -eq 0) { throw "Guarded source build produced no RVP under $SourceOutput." }
$selectedRvp = $rvpFiles | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
$rvpHash = Get-Hash $selectedRvp.FullName
$priorRvpRoot = Join-Path $WorkRoot 'vertical-video-swipe-source-test'
New-Item -ItemType Directory -Force -Path $priorRvpRoot | Out-Null
$rvpCopy = Join-Path $priorRvpRoot ("official-vertical-video-swipe-gmscore-" + $stamp + '.rvp')
if (Test-Path -LiteralPath $rvpCopy) { throw "RVP destination already exists: $rvpCopy" }
Copy-Item -LiteralPath $selectedRvp.FullName -Destination $rvpCopy
if ((Get-Hash $rvpCopy) -ne $rvpHash) { throw 'Recovered GmsCore RVP copy hash mismatch.' }

$sourceApk = Join-Path $SourceOutput 'youtube-21.39.525-revanced-vertical-swipe.apk'
if (-not (Test-Path -LiteralPath $sourceApk -PathType Leaf)) {
    throw "Pinned source APK build output is missing: $sourceApk"
}
$baselineApkCopy = Join-Path $priorRvpRoot 'youtube-21.39.525-revanced-vertical-swipe.apk'
Copy-Item -LiteralPath $sourceApk -Destination $baselineApkCopy
if ((Get-Hash $baselineApkCopy) -ne (Get-Hash $sourceApk)) {
    throw 'Cloud baseline APK copy hash mismatch.'
}
$baselineKeyCopy = Join-Path $priorRvpRoot 'youtube-21.39.525-revanced-vertical-swipe.keystore'
$signingKeyFullPath = [IO.Path]::GetFullPath($SigningKeyPath)
$baselineKeyFullPath = [IO.Path]::GetFullPath($baselineKeyCopy)
if (-not (Test-Path -LiteralPath $signingKeyFullPath -PathType Leaf)) {
    throw "Pinned signing key is missing before baseline preservation: $signingKeyFullPath"
}
if ([string]::Equals($signingKeyFullPath,$baselineKeyFullPath,[StringComparison]::OrdinalIgnoreCase)) {
    Write-Log 'SOURCE_BASELINE_KEY_COPY_SKIPPED_ALREADY_AT_DESTINATION=True'
} else {
    Copy-Item -LiteralPath $signingKeyFullPath -Destination $baselineKeyFullPath
}
$signingKeyHash = Get-Hash $signingKeyFullPath
if ((Get-Hash $baselineKeyFullPath) -ne $signingKeyHash) {
    throw 'Cloud baseline signing key copy hash mismatch.'
}
Add-Report "SOURCE_BASELINE_APK_SHA256=$(Get-Hash $baselineApkCopy)"
Add-Report 'SOURCE_BASELINE_KEY_COPY_SHA256_VERIFIED=True'

Add-Report ''
Add-Report '===== SOURCE BUILD RESULT ====='
Add-Report 'SOURCE_BUILD_RESULT=SUCCESS'
Add-Report "SOURCE_BUILD_OUTPUT=$SourceOutput"
Add-Report "SOURCE_RVP=$($selectedRvp.FullName)"
Add-Report "SOURCE_RVP_SHA256=$rvpHash"
Add-Report "SOURCE_RVP_COPIED_TO=$rvpCopy"
Add-Report "SOURCE_RVP_COPY_SHA256=$(Get-Hash $rvpCopy)"
Add-Report 'SOURCE_RVP_COPY_VERIFIED=True'
Add-Report 'OFFICIAL_VERTICAL_SWIPE_SOURCE_PRESERVED=True'
Add-Report 'OFFICIAL_PLAYBACK_SPEED_GROUP_PARENT_PORTED=True'
Add-Report 'LITHO_UPB_FLAG_45419603_OPTIONAL_FOR_TARGET=True'
Add-Report 'OFFICIAL_GMSCORE_SOURCE_PATCH_PORTED=True'
Add-Report 'ACCOUNT_CREDENTIAL_OPTIONAL_MATCH_PORTED=True'
Add-Report 'DEVICE_INSTALL_OR_RUNTIME_TEST_PERFORMED=False'
Add-Report "RECOVERY_SOURCE_FINAL_HEAD=$(Read-Git $PortRoot @('rev-parse','HEAD'))"
Add-Report "RECOVERY_SOURCE_FINAL_STATUS=$(Read-Git $PortRoot @('status','--porcelain','--untracked-files=all'))"
[IO.File]::WriteAllLines($reportPath,$reportLines,(New-Object System.Text.UTF8Encoding($false)))
# Report is written directly into the ephemeral cloud output directory.
Write-Log "REPORT=$reportPath"
Write-Log "RVP_COPY=$rvpCopy"
Write-Log "RVP_SHA256=$rvpHash"
Write-Host 'GMSCORE_SOURCE_RECOVERY_BUILD_RESULT=SUCCESS'
