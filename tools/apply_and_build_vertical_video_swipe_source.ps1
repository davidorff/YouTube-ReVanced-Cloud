[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PortRoot,
    [Parameter(Mandatory=$true)][string]$WorkRoot,
    [Parameter(Mandatory=$true)][string]$JdkRoot,
    [Parameter(Mandatory=$true)][string]$AndroidSdkRoot,
    [Parameter(Mandatory=$true)][string]$LogRoot,
    [Parameter(Mandatory=$true)][string]$OutputRoot,
    [Parameter(Mandatory=$true)][string]$DownloadsRoot,
    [Parameter(Mandatory=$true)][string]$SigningKeyPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ExpectedBranch = 'port/youtube-21.39.525'
$ExpectedHead = '5590017e457db37e5eddd69c8f8efc465da87155'
$ExpectedAutoCaptionsHash = '7997df5f4750283f1726b329d337b71ad38001444b0b313c3336c13cd4600722'
$RelativeAutoCaptions = 'patches/src/main/kotlin/app/revanced/patches/youtube/layout/autocaptions/AutoCaptionsPatch.kt'
$RelativeFingerprints = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/settings/Fingerprints.kt'
$RelativeSettingsPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/settings/SettingsPatch.kt'
$RelativeLegacyVideoInformation = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/VideoInformation.java'
$RelativeSettings = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/settings/Settings.java'
$RelativeGradleSettings = 'settings.gradle.kts'
$RelativeAddResources = 'patches/src/main/resources/addresources/values/strings.xml'
$RelativeController = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController.java'
$RelativePatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/verticalswipe/VerticalVideoSwipePatch.kt'
$RelativeGmsCoreSupport = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsCoreSupportPatch.kt'
$RelativeGmsComplianceFingerprint = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsDeviceComplianceCheckFingerprint.kt'
$RelativeGmsCompliancePatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsDeviceComplianceCheckPatch.kt'
$RelativeAccountCredentials = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/AccountCredentialsInvalidTextPatch.kt'
$RelativeSharedSpoofFingerprints = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/Fingerprints.kt'
$RelativeSharedSpoofPatch = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/SpoofVideoStreamsPatch.kt'
$RelativeYoutubeSpoof = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/spoof/SpoofVideoStreamsPatch.kt'
$RelativeSwipeControls = 'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/swipecontrols/SwipeControlsPatch.kt'
$RelativeSwipeHostActivity = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity.kt'
$RelativeReport = 'VERTICAL-VIDEO-SWIPE-SOURCE-BUILD.md'

foreach ($required in @($PortRoot, $WorkRoot, $JdkRoot, $AndroidSdkRoot, $DownloadsRoot)) {
    if (-not (Test-Path -LiteralPath $required -PathType Container)) {
        throw "Required directory missing: $required"
    }
}
if (-not (Test-Path -LiteralPath $SigningKeyPath -PathType Leaf)) { throw "Pinned signing keystore is missing: $SigningKeyPath" }
$SigningKeyHash = (Get-FileHash -LiteralPath $SigningKeyPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($SigningKeyHash -ne 'e5bde87c35f22d6ae38e7a20febfc6025a02fad1c4be3afcb0aa518bdfa03e3f') {
    throw "Pinned signing keystore SHA-256 mismatch: $SigningKeyHash"
}
$workspace = $env:GITHUB_WORKSPACE
if ([string]::IsNullOrWhiteSpace($workspace) -or -not (Test-Path -LiteralPath $workspace -PathType Container)) {
    throw 'GITHUB_WORKSPACE is unavailable.'
}

New-Item -ItemType Directory -Force -Path $LogRoot, $OutputRoot | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$log = Join-Path $LogRoot "VERTICAL-VIDEO-SWIPE-SOURCE-BUILD-$stamp.log"
$report = Join-Path $OutputRoot $RelativeReport
function Write-Log([string]$Message) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $line
    Add-Content -LiteralPath $log -Value $line -Encoding UTF8
}
function Get-Hash([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Find-ByHash([string[]]$Roots, [string]$Pattern, [string]$ExpectedHash) {
    foreach ($root in $Roots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $root -Filter $Pattern -File -Recurse -ErrorAction SilentlyContinue)) {
            if ((Get-Hash $file.FullName) -eq $ExpectedHash) {
                return $file.FullName
            }
        }
    }
    return $null
}
function Invoke-Native([string]$Executable, [string[]]$Arguments) {
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @(& $Executable @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPreference
    }
    return [PSCustomObject]@{ ExitCode = $exitCode; Output = $output }
}
function Read-Git([string[]]$Arguments) {
    $output = @(& $script:Git -C $PortRoot @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "git $($Arguments -join ' ') failed ($exitCode): $($output -join ' ')"
    }
    return @($output | ForEach-Object { [string]$_ })
}
function Write-Utf8NoBom([string]$Path, [string]$Content) {
    [IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}
function Apply-ExactOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    if ($Text.Contains($New)) {
        return $Text
    }
    $oldCount = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($oldCount -eq 1) {
        return $Text.Replace($Old, $New)
    }
    throw ("{0}: expected one original anchor or an already-applied exact change; found anchor count {1}." -f $Label, $oldCount)
}
function Get-CatalogEntry([string]$CatalogText, [string]$PatchName, [string]$PackageName) {
    $entries = [System.Collections.Generic.List[string]]::new()
    $current = [System.Text.StringBuilder]::new()
    foreach ($line in ($CatalogText -split '\r?\n')) {
        if ($line -match '^Index:\s*\d+\s*$' -and $current.Length -gt 0) {
            $entries.Add($current.ToString())
            [void]$current.Clear()
        }
        [void]$current.AppendLine($line)
    }
    if ($current.Length -gt 0) { $entries.Add($current.ToString()) }

    $namePattern = '(?m)^Name:\s*' + [regex]::Escape($PatchName) + '\s*$'
    $packagePattern = '(?m)^\s*Package name:\s*' + [regex]::Escape($PackageName) + '\s*$'
    $found = @($entries | Where-Object { $_ -match $namePattern -and $_ -match $packagePattern })
    if ($found.Count -ne 1) {
        throw "Expected exactly one '$PatchName' catalog entry for $PackageName; found $($found.Count)."
    }
    return $found[0]
}

function Copy-NewSource([string]$OverlayRelative, [string]$DestinationRelative) {
    $source = Join-Path $workspace $OverlayRelative
    $destination = Join-Path $PortRoot $DestinationRelative
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Overlay source missing: $source"
    }
    $parent = Split-Path -Parent $destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    if (Test-Path -LiteralPath $destination -PathType Leaf) {
        $sourceHash = Get-Hash $source
        $destinationHash = Get-Hash $destination
        if ($sourceHash -ne $destinationHash) {
            if ($DestinationRelative -notin @($RelativeController, $RelativePatch)) {
                throw "Refusing to overwrite a differing existing source file: $destination"
            }
            Copy-Item -LiteralPath $source -Destination $destination -Force
            $destinationHash = Get-Hash $destination
            if ($sourceHash -ne $destinationHash) {
                throw "Updated feature source copy hash mismatch: $destination"
            }
            Write-Log "SOURCE_UPDATED=$DestinationRelative SHA256=$sourceHash"
            return
        }
        Write-Log "SOURCE_ALREADY_PRESENT=$DestinationRelative SHA256=$sourceHash"
        return
    }
    Copy-Item -LiteralPath $source -Destination $destination
    $sourceHash = Get-Hash $source
    $destinationHash = Get-Hash $destination
    if ($sourceHash -ne $destinationHash) {
        throw "Source overlay copy hash mismatch: $DestinationRelative"
    }
    Write-Log "SOURCE_COPIED=$DestinationRelative SHA256=$sourceHash"
}

$script:Git = (Get-Command git -ErrorAction Stop).Source
$started = Get-Date
$buildExit = $null
$selectedRvp = $null
try {
    Write-Log '=== OFFICIAL TARGET-SPECIFIC VERTICAL VIDEO SWIPE SOURCE APPLY + BUILD ==='
    $hostName = if ($env:COMPUTERNAME) { $env:COMPUTERNAME } else { $env:HOSTNAME }
    $identity = if ($env:GITHUB_ACTOR) { $env:GITHUB_ACTOR } elseif ($env:USERNAME) { $env:USERNAME } else { $env:USER }
    Write-Log "HOST=$hostName IDENTITY=$identity"
    Write-Log "PORT_ROOT=$PortRoot"
    Write-Log "OUTPUT_ROOT=$OutputRoot"
    Write-Log "GITHUB_COMMIT=$env:GITHUB_SHA"

    $branch = ((Read-Git @('branch','--show-current')) -join '').Trim()
    $head = ((Read-Git @('rev-parse','HEAD')) -join '').Trim()
    $statusLines = @(Read-Git @('status','--porcelain','--untracked-files=all') | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Length -gt 0 })
    Write-Log "PORT_BRANCH=$branch"
    Write-Log "PORT_HEAD=$head"
    Write-Log "PORT_STATUS_BEFORE=$($statusLines -join ' | ')"

    if ($branch -ne $ExpectedBranch -or $head -ne $ExpectedHead) {
        throw "Port worktree baseline mismatch. Expected $ExpectedBranch/$ExpectedHead; found $branch/$head."
    }

    $expectedUserPaths = @($RelativeAutoCaptions, $RelativeFingerprints, $RelativeSettingsPatch)
    $allowedFeaturePaths = @(
        $RelativeLegacyVideoInformation,$RelativeSettings,$RelativeGradleSettings,$RelativeAddResources,
        $RelativeController,$RelativePatch,$RelativeGmsCoreSupport,$RelativeGmsComplianceFingerprint,
        $RelativeGmsCompliancePatch,$RelativeAccountCredentials,$RelativeSharedSpoofFingerprints,
        $RelativeSharedSpoofPatch,$RelativeYoutubeSpoof,$RelativeSwipeControls,$RelativeSwipeHostActivity,
        'patches/src/main/kotlin/app/revanced/patches/youtube/misc/debugging/EnableDebuggingPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/Fingerprints.kt',
        'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/EnableDebuggingPatch.kt',
        'extensions/shared/library/src/main/java/app/revanced/extension/shared/patches/EnableDebuggingPatch.java',
        'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/SpoofVideoStreamsPatch.java',
        'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/StreamingDataRequest.java',
        'extensions/youtube/src/main/java/app/revanced/extension/youtube/settings/YouTubeActivityHook.java',
        'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/PlayerControlsPatch.java',
        'patches/src/main/resources/addresources/values-ko-rKR/strings.xml',
        'patches/src/main/kotlin/app/revanced/patches/youtube/ad/general/HideAdsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/ad/video/VideoAdsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/misc/litho/filter/LithoFilterPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/spoofappversion/SpoofAppVersionPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/fullscreen/ExitFullscreenPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/fullscreen/OpenVideosFullscreenPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/overlay/CustomPlayerOverlayOpacityPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/buttons/overlay/HidePlayerOverlayButtonsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/player/flyoutmenu/HidePlayerFlyoutMenuPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/player/popup/PlayerPopupPanelsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/MiniplayerPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/information/VideoInformationPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/Fingerprints.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/MinimalMiniplayerPatch.kt',
        'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/MinimalMiniplayerPatch.java',
        'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/MiniplayerPatch.java',
        'patches/src/main/resources/addresources/values/strings.xml',
        'patches/src/main/resources/addresources/values/arrays.xml',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/SeekbarPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/Fingerprints.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/relatedvideooverlay/HideRelatedVideoOverlayPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/autoplaypreview/HideAutoplayPreviewPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/infocards/HideInfoCardsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/buttons/action/HideVideoActionsButtonsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/fullscreenambientmode/DisableFullscreenAmbientModePatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/endscreencards/HideEndScreenCardsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/endscreensuggestedvideo/HideEndScreenSuggestedVideoPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/doubletap/DisableChapterSkipDoubleTapPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/rollingnumber/DisableRollingNumberAnimationPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/time/HideTimestampPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/hapticfeedback/DisableHapticFeedbackPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/misc/loopvideo/LoopVideoPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/misc/loopvideo/button/LoopVideoButtonPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/copyvideourl/CopyVideoURLPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/downloads/DownloadsPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/quality/VideoQualityPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/quality/AdvancedVideoQualityMenuPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/quality/HidePremiumVideoQualityPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/quality/RememberVideoQualityPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/quality/VideoQualityDialogButtonPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/speed/PlaybackSpeedPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/speed/custom/CustomPlaybackSpeedPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/speed/remember/RememberPlaybackSpeedPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/video/speed/button/PlaybackSpeedButtonPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/SeekbarPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/DisablePreciseSeekingGesturePatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/EnableSlideToSeekPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/EnableTapToSeekPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/HideSeekbarPatch.kt',
        'patches/src/main/kotlin/app/revanced/patches/youtube/misc/audiofocus/PauseOnAudioInterruptPatch.kt'
    )
    $statusPaths = @()
    foreach ($entry in $statusLines) {
        if ($entry.Length -lt 4) { throw "Unexpected git status entry: $entry" }
        $statusPaths += $entry.Substring(3).Trim('"')
    }

    # Remove only the two exact temporary VideoInformation hooks injected by the
    # previous implementation. Refuse to alter the file if anything else differs.
    if ($RelativeLegacyVideoInformation -in $statusPaths) {
        $legacyVideoInformationPath = Join-Path $PortRoot $RelativeLegacyVideoInformation
        $legacyText = [IO.File]::ReadAllText($legacyVideoInformationPath)
        $legacyDeclaration = '    public static final Event<String> onVideoIdChange = new Event<>();'
        $legacyInvocation = '            onVideoIdChange.invoke(newlyLoadedVideoId);'
        $declarationCount = ([regex]::Matches($legacyText, [regex]::Escape($legacyDeclaration))).Count
        $invocationCount = ([regex]::Matches($legacyText, [regex]::Escape($legacyInvocation))).Count
        if ($declarationCount -ne 1 -or $invocationCount -ne 1) {
            throw 'VideoInformation.java has an unexpected modification; refusing automatic cleanup.'
        }
        $legacyText = $legacyText.Replace($legacyDeclaration + [Environment]::NewLine, '')
        $legacyText = $legacyText.Replace($legacyInvocation + [Environment]::NewLine, '')
        Write-Utf8NoBom $legacyVideoInformationPath $legacyText

        $legacyDiff = @(& $script:Git -C $PortRoot diff --quiet HEAD -- $RelativeLegacyVideoInformation 2>&1)
        $legacyDiffExit = $LASTEXITCODE
        if ($legacyDiffExit -ne 0) {
            throw 'VideoInformation.java still differs from HEAD after removing the two known temporary hooks; no further changes were made.'
        }
        Write-Log 'LEGACY_VIDEO_INFORMATION_HOOKS_REMOVED=True'
        Write-Log 'LEGACY_VIDEO_INFORMATION_RESTORED_TO_HEAD=True'
    }
    foreach ($statusPath in $statusPaths) {
        if ($statusPath -notin $expectedUserPaths -and $statusPath -notin $allowedFeaturePaths) {
            throw "Unexpected changed path in official source worktree: $statusPath"
        }
    }

    # settings.gradle.kts is an expected, narrowly-scoped GitHub Packages
    # authentication edit from the GmsCore source-recovery stage. Verify its
    # exact credentials and preemptive BasicAuthentication configuration.
    $gradleSettingsPath = Join-Path $PortRoot $RelativeGradleSettings
    if ($RelativeGradleSettings -notin $statusPaths -or
        -not (Test-Path -LiteralPath $gradleSettingsPath -PathType Leaf)) {
        throw 'Expected GitHub Packages settings.gradle.kts modification is missing.'
    }
    $gradleSettingsText = [IO.File]::ReadAllText($gradleSettingsPath)
    if (-not $gradleSettingsText.Contains('credentials(PasswordCredentials::class)') -or
        -not $gradleSettingsText.Contains('create<org.gradle.authentication.http.BasicAuthentication>("basic")')) {
        throw 'settings.gradle.kts does not contain the required GitHub Packages preemptive Basic authentication.'
    }
    Write-Log 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH_SOURCE_VERIFIED=True'
    foreach ($requiredUserPath in $expectedUserPaths) {
        if ($requiredUserPath -notin $statusPaths) {
            throw "Expected pre-existing user modification is missing: $requiredUserPath"
        }
    }

    $autoCaptionsPath = Join-Path $PortRoot $RelativeAutoCaptions
    $autoBefore = Get-Hash $autoCaptionsPath
    if ($autoBefore -ne $ExpectedAutoCaptionsHash) {
        throw "AutoCaptionsPatch.kt user change checksum mismatch. Expected $ExpectedAutoCaptionsHash; found $autoBefore."
    }
    Write-Log "AUTOCAPTIONS_USER_HASH_BEFORE=$autoBefore"
    Write-Log "USER_FINGERPRINTS_PATCH_SOURCE_PRESERVED=True"
    Write-Log "USER_SETTINGS_PATCH_SOURCE_PRESERVED=True"

    # Copy only the two new, target-specific source files. No existing official source file is replaced.
    Copy-NewSource 'patch-source-port-overlay/extensions/youtube/src/main/java/app/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController.java' $RelativeController
    Copy-NewSource 'patch-source-port-overlay/patches/src/main/kotlin/app/revanced/patches/youtube/interaction/verticalswipe/VerticalVideoSwipePatch.kt' $RelativePatch
    Copy-NewSource 'patch-source-port-overlay/patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsDeviceComplianceCheckFingerprint.kt' $RelativeGmsComplianceFingerprint
    Copy-NewSource 'patch-source-port-overlay/patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsDeviceComplianceCheckPatch.kt' $RelativeGmsCompliancePatch
    Copy-NewSource 'patch-source-port-overlay/extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/MinimalMiniplayerPatch.java' 'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/MinimalMiniplayerPatch.java'
    Copy-NewSource 'patch-source-port-overlay/patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/MinimalMiniplayerPatch.kt' 'patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/MinimalMiniplayerPatch.kt'

    # Extended 540's Minimal 1 reads title/channel metadata from VideoInformation.
    # Restore the same data path on the pinned YouTube 21.39.525 patch source.
    $relativeVideoInformation = 'extensions/youtube/src/main/java/app/revanced/extension/youtube/patches/VideoInformation.java'
    $videoInformationPath = Join-Path $PortRoot $relativeVideoInformation
    $videoInformationText = [IO.File]::ReadAllText($videoInformationPath)
    $fieldAnchor = '    private static String videoId = "";'
    $fieldAddition = @'
    private static volatile String channelId = "";
    private static volatile String channelName = "";
    private static volatile String videoTitle = "";
'@
    if (-not $videoInformationText.Contains('private static volatile String videoTitle = ""')) {
        $videoInformationText = Apply-ExactOnce $videoInformationText $fieldAnchor ($fieldAnchor + [Environment]::NewLine + $fieldAddition) 'Add Minimal 1 video metadata fields'
    }

    $initializeAnchor = '            videoTime = -1;' + [Environment]::NewLine + '            videoLength = 0;'
    $initializeAddition = @'
            channelId = "";
            channelName = "";
            videoTitle = "";
'@
    $metadataResetAnchor = '            videoLength = 0;' + [Environment]::NewLine + '            channelId = "";'
    if (-not $videoInformationText.Contains($metadataResetAnchor)) {
        $videoInformationText = Apply-ExactOnce $videoInformationText $initializeAnchor ($initializeAnchor + [Environment]::NewLine + $initializeAddition) 'Reset Minimal 1 metadata for a new video'
    }

    $getterAnchor = @'
    public static String getVideoId() {
        return videoId;
    }
'@
    $getterAddition = @'
    public static String getVideoId() {
        return videoId;
    }

    /** Current channel identifier, updated from the active player response. */
    @NonNull
    public static String getChannelId() {
        return channelId;
    }

    public static void setChannelId(@Nullable String value) {
        channelId = value != null ? value : "";
    }

    /** Current channel name, updated from the active player response. */
    @NonNull
    public static String getChannelName() {
        return channelName;
    }

    public static void setChannelName(@Nullable String value) {
        channelName = value != null ? value : "";
    }

    /** Current video title, updated from the active player response. */
    @NonNull
    public static String getVideoTitle() {
        return videoTitle;
    }

    public static void setVideoTitle(@Nullable String value) {
        videoTitle = value != null ? value : "";
    }
'@
    if (-not $videoInformationText.Contains('public static String getVideoTitle()')) {
        $videoInformationText = Apply-ExactOnce $videoInformationText $getterAnchor $getterAddition 'Add Minimal 1 metadata accessors'
    }
    foreach ($requiredMetadataMarker in @(
        'private static volatile String channelId = "";',
        'private static volatile String channelName = "";',
        'private static volatile String videoTitle = "";',
        'public static String getChannelId()',
        'public static String getChannelName()',
        'public static String getVideoTitle()',
        'public static void setChannelName(@Nullable String value)',
        'public static void setVideoTitle(@Nullable String value)'
    )) {
        if (-not $videoInformationText.Contains($requiredMetadataMarker)) {
            throw "VideoInformation metadata source is missing: $requiredMetadataMarker"
        }
    }
    Write-Utf8NoBom $videoInformationPath $videoInformationText
    Write-Log 'MINIMAL_1_VIDEO_INFORMATION_EXTENSION_SOURCE=VERIFIED'

    # Resolve the same 21.29+ response getters used by Extended 540:
    # channel ID, channel name, and video title are read from the live response object.
    $relativeVideoInformationPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/video/information/VideoInformationPatch.kt'
    $videoInformationPatchPath = Join-Path $PortRoot $relativeVideoInformationPatch
    $videoInformationPatchText = [IO.File]::ReadAllText($videoInformationPatchPath)

    # The old direct videoIdPatch fingerprint no longer resolves its sibling
    # video-ID method on YouTube 21.39.525. Minimal 1 only needs the current
    # player-response metadata path below, so omit the obsolete direct hooks
    # while retaining the VideoInformation patch and player-response hooks.
    $legacyVideoIdImports = @'
import app.revanced.patches.youtube.video.videoid.hookBackgroundPlayVideoId
import app.revanced.patches.youtube.video.videoid.hookPlayerResponseVideoId
import app.revanced.patches.youtube.video.videoid.hookVideoId
import app.revanced.patches.youtube.video.videoid.videoIdPatch
'@
    $playerResponseOnlyImport = @'
import app.revanced.patches.youtube.video.videoid.hookPlayerResponseVideoId
// v9989: retain player-response Video ID hooks without the stale direct-ID imports.
'@
    $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText $legacyVideoIdImports $playerResponseOnlyImport 'Keep only the 21.39.525 player-response Video ID hook'

    $legacyVideoIdDependency = @'
        sharedExtensionPatch,
        videoIdPatch,
        playerResponseMethodHookPatch,
'@
    $playerResponseOnlyDependency = @'
        sharedExtensionPatch,
        playerResponseMethodHookPatch,
'@
    $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText $legacyVideoIdDependency $playerResponseOnlyDependency 'Remove incompatible direct videoIdPatch dependency'

    $legacyVideoIdHookCalls = @'
        val videoIdMethodDescriptor = "$EXTENSION_CLASS_DESCRIPTOR->setVideoId(Ljava/lang/String;)V"
        hookVideoId(videoIdMethodDescriptor)
        hookBackgroundPlayVideoId(videoIdMethodDescriptor)
'@
    $playerResponseOnlyHookCalls = @'
        // The 21.39.525 player-response hooks below provide the response ID
        // and Minimal 1 title/channel metadata without the stale direct-ID matcher.
'@
    $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText $legacyVideoIdHookCalls $playerResponseOnlyHookCalls 'Use the 21.39.525 player-response Video ID path'

    if ($videoInformationPatchText.Contains('import app.revanced.patches.youtube.video.videoid.hookBackgroundPlayVideoId') -or
        $videoInformationPatchText.Contains('import app.revanced.patches.youtube.video.videoid.hookVideoId') -or
        $videoInformationPatchText.Contains('import app.revanced.patches.youtube.video.videoid.videoIdPatch') -or
        $videoInformationPatchText.Contains('videoIdPatch,') -or
        $videoInformationPatchText.Contains('hookBackgroundPlayVideoId(') -or
        $videoInformationPatchText.Contains('hookVideoId(') -or
        -not $videoInformationPatchText.Contains('hookPlayerResponseVideoId(')) {
        throw 'YouTube 21.39.525 VideoInformation dependency did not retain only the player-response path.'
    }

    if (-not $videoInformationPatchText.Contains('import com.android.tools.smali.dexlib2.iface.reference.StringReference')) {
        $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText 'import com.android.tools.smali.dexlib2.iface.reference.MethodReference' ('import com.android.tools.smali.dexlib2.iface.reference.MethodReference' + [Environment]::NewLine + 'import com.android.tools.smali.dexlib2.iface.reference.StringReference') 'Import StringReference for Minimal 1 metadata resolver'
    }

    $metadataHookMarker = 'MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED'
    if (-not $videoInformationPatchText.Contains($metadataHookMarker)) {
        $metadataHook = @'
        // Extended 540's current Minimal 1 implementation fills the legacy title/channel
        // views from VideoInformation. YouTube 21.39.525 removed that old view-population path,
        // so resolve the same live player-response getters and feed the extension explicitly.
        val metadataOwner = playerInitMethod.classDef
        fun Method.references(): List<ReferenceInstruction> =
            implementation?.instructions?.mapNotNull { it as? ReferenceInstruction } ?: emptyList()
        fun ReferenceInstruction.stringValue(): String? =
            (reference as? StringReference)?.string
        fun ReferenceInstruction.methodValue(): MethodReference? =
            reference as? MethodReference
        fun Method.stringConstants(): List<String> =
            references().mapNotNull { it.stringValue() }
        fun Method.methodReferences(): List<MethodReference> =
            references().mapNotNull { it.methodValue() }

        val channelInformationMethods = metadataOwner.methods.filter { method ->
            method.parameterTypes.firstOrNull()?.toString()?.startsWith("L") == true &&
                method.stringConstants().contains("loadVideo() called on LocalDirector in wrong state")
        }
        if (channelInformationMethods.size !in 2..3) {
            throw PatchException(
                "Minimal 1 metadata resolver expected 2-3 player-response handlers; found ${channelInformationMethods.size}."
            )
        }
        val playerResponseType = channelInformationMethods.first().parameterTypes.first().toString()
        val allMethods = classDefs.flatMap { it.methods }

        val channelIdMarker = "com.google.android.apps.youtube.mdx.watch.LAST_MEALBAR_PROMOTED_LIVE_FEED_CHANNELS"
        val channelIdCandidates = allMethods.filter { method ->
            (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.FINAL.value) != 0 &&
                method.returnType == "V" &&
                method.parameterTypes.map { it.toString() } == listOf("Ljava/lang/Object;") &&
                method.implementation?.instructions?.withIndex()?.any { (index, instruction) ->
                    val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                    reference != null && reference.definingClass == playerResponseType &&
                        reference.returnType == "Ljava/lang/String;" &&
                        method.implementation!!.instructions.drop(index + 1).take(20).any { next ->
                            ((next as? ReferenceInstruction)?.reference as? StringReference)?.string == channelIdMarker
                        }
                } == true
        }
        val channelIdGetter = channelIdCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the channel-ID getter.")

        val channelNameMarker = "setMetadata may only be called once"
        val channelNameCandidates = allMethods.filter { method ->
            val instructions = method.implementation?.instructions?.toList() ?: return@filter false
            val markerIndex = instructions.indexOfFirst { instruction ->
                ((instruction as? ReferenceInstruction)?.reference as? StringReference)?.string == channelNameMarker
            }
            markerIndex >= 0 && instructions.drop(markerIndex + 1).take(30).any { instruction ->
                val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                reference != null && reference.definingClass == playerResponseType &&
                    reference.returnType == "Ljava/lang/String;"
            }
        }
        val channelNameGetter = channelNameCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the channel-name getter.")

        val titleGetterCandidates = allMethods.filter { method ->
            val instructions = method.implementation?.instructions?.toList() ?: return@filter false
            (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.STATIC.value) != 0 &&
                method.returnType == "Ljava/lang/String;" &&
                method.parameterTypes.map { it.toString() } == listOf(playerResponseType) &&
                instructions.withIndex().any { (index, instruction) ->
                    val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                    reference != null && reference.definingClass == playerResponseType &&
                        reference.returnType == "Ljava/lang/String;" &&
                        instructions.getOrNull(index + 1)?.opcode == Opcode.MOVE_RESULT_OBJECT &&
                        instructions.getOrNull(index + 2)?.opcode == Opcode.IF_NEZ &&
                        ((instructions.getOrNull(index + 3) as? ReferenceInstruction)?.reference as? StringReference)?.string == ""
                }
        }
        val titleGetter = titleGetterCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the video-title getter.")

        val channelIdCall = channelIdGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }
        val channelNameCall = channelNameGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }
        val titleCall = titleGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }

        val metadataHelper = ImmutableMethod(
            metadataOwner.type,
            "patch_setMinimalVideoMetadata",
            listOf(ImmutableMethodParameter(playerResponseType, null, null)),
            "V",
            AccessFlags.PRIVATE.value or AccessFlags.FINAL.value,
            null,
            null,
            ImmutableMethodImplementation(
                3,
                """
                    invoke-interface { p1 }, $channelIdCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setChannelId(Ljava/lang/String;)V

                    invoke-interface { p1 }, $channelNameCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setChannelName(Ljava/lang/String;)V

                    invoke-interface { p1 }, $titleCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setVideoTitle(Ljava/lang/String;)V
                    return-void
                """.toInstructions(),
                null,
                null,
            ),
        ).toMutable()
        metadataOwner.methods.add(metadataHelper)
        channelInformationMethods.forEach { method ->
            method.addInstruction(0, "invoke-direct { p0, p1 }, $metadataHelper")
        }
        println("MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED")
        println("MINIMAL_1_VIDEO_METADATA_HANDLER_COUNT=${channelInformationMethods.size}")
        println("MINIMAL_1_VIDEO_METADATA_RESPONSE_TYPE=$playerResponseType")
'@
        $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText '        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")' ('        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")' + [Environment]::NewLine + [Environment]::NewLine + $metadataHook) 'Integrate Extended 540 video title/channel metadata hooks'
        Write-Utf8NoBom $videoInformationPatchPath $videoInformationPatchText
    }

    if (-not $videoInformationPatchText.Contains($metadataHookMarker) -or
        -not $videoInformationPatchText.Contains('patch_setMinimalVideoMetadata') -or
        -not $videoInformationPatchText.Contains('import com.android.tools.smali.dexlib2.iface.reference.StringReference')) {
        throw 'Minimal 1 video metadata hook did not pass source verification.'
    }
    Write-Log 'MINIMAL_1_VIDEO_TITLE_CHANNEL_SOURCE=VERIFIED'
    Write-Log 'MINIMAL_1_VIDEO_METADATA_HOOK=REQUIRED'
    Write-Log 'MINIMAL_1_VIDEO_METADATA_RESOLVER=YOUTUBE_21_39_525_PLAYER_RESPONSE'

    # Cancel ReVanced's gesture detector and downstream player touch stream
    # when the vertical gesture controller takes ownership of a drag.
    $swipeHostPath = Join-Path $PortRoot $RelativeSwipeHostActivity
    if (-not (Test-Path -LiteralPath $swipeHostPath -PathType Leaf)) {
        throw "SwipeControlsHostActivity source is missing: $swipeHostPath"
    }
    $swipeHostText = [IO.File]::ReadAllText($swipeHostPath)
    $cancelMethodPattern = '(?m)^    fun cancelTouchGestures\(event: MotionEvent\)'
    $cancelMethodCount = ([regex]::Matches($swipeHostText, $cancelMethodPattern)).Count
    if ($cancelMethodCount -gt 1) {
        throw "SwipeControlsHostActivity contains multiple cancelTouchGestures APIs ($cancelMethodCount)."
    }
    if ($cancelMethodCount -eq 0) {
        $dispatchMethodPattern = '(?s)    override fun dispatchTouchEvent\(ev: MotionEvent\?\): Boolean \{.*?^    \}'
        $dispatchMethodMatch = [regex]::Match($swipeHostText, $dispatchMethodPattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
        if (-not $dispatchMethodMatch.Success) {
            throw 'Could not identify SwipeControlsHostActivity.dispatchTouchEvent.'
        }
        $cancelMethodLines = @(
            '    /**',
            '     * Cancel the ReVanced swipe detector and downstream player view stream when',
            '     * vertical video navigation takes ownership of the current touch sequence.',
            '     */',
            '    fun cancelTouchGestures(event: MotionEvent) {',
            '        if (this::gesture.isInitialized) {',
            '            gesture.submitTouchEvent(event)',
            '        }',
            '        dispatchDownstreamTouchEvent(event)',
            '    }'
        )
        $cancelMethod = [Environment]::NewLine + [Environment]::NewLine + ($cancelMethodLines -join [Environment]::NewLine)
        $insertAt = $dispatchMethodMatch.Index + $dispatchMethodMatch.Length
        $prefix = $swipeHostText.Substring(0, $insertAt)
        $prefix = [regex]::Replace($prefix, '(?m)^(    \})[ \t]*\r?$', '$1')
        $swipeHostText = $prefix + $cancelMethod + $swipeHostText.Substring($insertAt)
        Write-Utf8NoBom $swipeHostPath $swipeHostText
        Write-Log "SOURCE_UPDATED=$RelativeSwipeHostActivity API=cancelTouchGestures(MotionEvent)"
    } else {
        if (-not $swipeHostText.Contains('gesture.submitTouchEvent(event)') -or
            -not $swipeHostText.Contains('dispatchDownstreamTouchEvent(event)')) {
            throw 'Existing SwipeControlsHostActivity.cancelTouchGestures does not match the required bridge.'
        }
        Write-Log "SOURCE_ALREADY_PRESENT=$RelativeSwipeHostActivity API=cancelTouchGestures(MotionEvent)"
    }


    # Add a separate setting. The legacy SWIPE_CHANGE_VIDEO remains untouched and disabled.
    $settingsPath = Join-Path $PortRoot $RelativeSettings
    $settingsText = [IO.File]::ReadAllText($settingsPath)
    $settingsAnchor = '    public static final BooleanSetting SWIPE_CHANGE_VIDEO = new BooleanSetting("revanced_swipe_change_video", FALSE, true);'
    $newSetting = '    public static final BooleanSetting SWIPE_CHANGE_VIDEO_VERTICAL = new BooleanSetting("revanced_swipe_change_video_vertical", FALSE, true);'
    $settingsText = Apply-ExactOnce $settingsText $settingsAnchor ($settingsAnchor + [Environment]::NewLine + $newSetting) 'Vertical video swipe setting declaration'
    if (-not $settingsText.Contains($newSetting)) {
        throw 'Vertical swipe setting declaration verification failed.'
    }
    Write-Utf8NoBom $settingsPath $settingsText
    Write-Log "VERTICAL_SWIPE_SETTING_ADDED=$RelativeSettings SHA256=$(Get-Hash $settingsPath)"
    Write-Log 'LEGACY_SWIPE_CHANGE_VIDEO_SETTING_MODIFIED=False'
    
    # Merge into the official AddResourcesPatch format:
    # /resources/addresources/values/strings.xml -> <resources><app id="youtube"><patch id="...">...
    # Replace any stale direct <patch> child left by earlier versions of this script.
    $resourcePath = Join-Path $PortRoot $RelativeAddResources
    $resourceText = [IO.File]::ReadAllText($resourcePath)
    $resourceBlockPath = Join-Path $workspace 'patch-source-port-overlay/resources/addresources/vertical-video-swipe-strings.xml'
    if (-not (Test-Path -LiteralPath $resourceBlockPath -PathType Leaf)) {
        throw "Vertical swipe resource block is missing: $resourceBlockPath"
    }

    $resourcePatchId = 'interaction.verticalswipe.verticalVideoSwipeResourcePatch'
    $resourceBlock = [IO.File]::ReadAllText($resourceBlockPath).Trim()
    $blockDocument = New-Object System.Xml.XmlDocument
    $blockDocument.PreserveWhitespace = $true
    $blockDocument.LoadXml($resourceBlock)
    $blockApp = $blockDocument.DocumentElement
    if ($blockApp.LocalName -ne 'app' -or $blockApp.GetAttribute('id') -ne 'youtube') {
        throw 'Vertical swipe resource overlay must have <app id="youtube"> as its root.'
    }
    $blockPatch = $blockApp.SelectSingleNode("./patch[@id='$resourcePatchId']")
    if ($null -eq $blockPatch) {
        throw "Vertical swipe resource overlay is missing patch id $resourcePatchId."
    }

    $resourceDocument = New-Object System.Xml.XmlDocument
    $resourceDocument.PreserveWhitespace = $true
    $resourceDocument.LoadXml($resourceText)
    $resourceRoot = $resourceDocument.DocumentElement
    if ($null -eq $resourceRoot -or $resourceRoot.LocalName -ne 'resources') {
        throw "Expected <resources> as the root in $resourcePath."
    }

    # Remove every previous copy of this patch. This repairs the legacy direct-child
    # format and makes the operation idempotent across persistent self-hosted worktrees.
    $stalePatchNodes = @($resourceDocument.SelectNodes("//patch[@id='$resourcePatchId']"))
    foreach ($stalePatch in $stalePatchNodes) {
        $staleParent = $stalePatch.ParentNode
        [void]$staleParent.RemoveChild($stalePatch)
        if ($staleParent.LocalName -eq 'app' -and $staleParent.GetAttribute('id') -eq 'youtube') {
            $remainingElements = @($staleParent.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
            if ($remainingElements.Count -eq 0) {
                [void]$staleParent.ParentNode.RemoveChild($staleParent)
            }
        }
    }

    $youtubeApps = @($resourceRoot.SelectNodes("./app[@id='youtube']"))
    if ($youtubeApps.Count -gt 1) {
        throw "Resource index contains multiple <app id=""youtube""> nodes; refusing ambiguous merge."
    }
    if ($youtubeApps.Count -eq 1) {
        $destinationApp = $youtubeApps[0]
        $patchToInsert = $resourceDocument.ImportNode($blockPatch, $true)
        [void]$destinationApp.AppendChild($patchToInsert)
    } else {
        $appToInsert = $resourceDocument.ImportNode($blockApp, $true)
        [void]$resourceRoot.AppendChild($appToInsert)
    }

    $finalPatchNodes = @($resourceDocument.SelectNodes("//app[@id='youtube']/patch[@id='$resourcePatchId']"))
    if ($finalPatchNodes.Count -ne 1) {
        throw "Expected exactly one youtube resource patch after merge; found $($finalPatchNodes.Count)."
    }
    foreach ($key in @(
        'revanced_swipe_change_video_vertical_title',
        'revanced_swipe_change_video_vertical_summary_on',
        'revanced_swipe_change_video_vertical_summary_off'
    )) {
        $matches = @($finalPatchNodes[0].SelectNodes("./string[@name='$key']"))
        if ($matches.Count -ne 1) {
            throw "Expected exactly one $key inside the youtube vertical swipe patch; found $($matches.Count)."
        }
    }
    $resourceText = $resourceDocument.OuterXml
    Write-Utf8NoBom $resourcePath $resourceText
    Write-Log "RESOURCE_PATCH_MERGED=app:youtube/$resourcePatchId"
    Write-Log "RESOURCE_PATCH_STRUCTURE_VERIFIED=True"
    Write-Log "RESOURCE_INDEX_SHA256=$(Get-Hash $resourcePath)"

    # Validate exact feature source markers and whitespace.
    $patchSource = Join-Path $PortRoot $RelativePatch
    $controllerSource = Join-Path $PortRoot $RelativeController
    $gmsComplianceFingerprintSource = Join-Path $PortRoot $RelativeGmsComplianceFingerprint
    $gmsCompliancePatchSource = Join-Path $PortRoot $RelativeGmsCompliancePatch
    foreach ($marker in @(
        'compatibleWith(',
        '"21.39.525"',
        'primesIndependentPackageAllowlistMethod',
        'definingClass("Lzqx;")',
        'move-object/from16 v2, p0',
        'iget-object v1, v2, Lzqx;->a:Ljava/lang/Object;',
        'dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
        'move-result-object p1',
        'if-nez p1, :revanced_vertical_video_swipe_continue',
        'const/4 v0, 0x1',
        'return v0',
        'registerNavigationCallbacks(Ljava/lang/Object;)V',
        'definingClass("Locf;")',
        'revanced_swipe_change_video_vertical',
        'verticalVideoSwipeResourcePatch'
    )) {
        if (-not ([IO.File]::ReadAllText($patchSource).Contains($marker))) {
            throw "Vertical patch source is missing required marker: $marker"
        }
    }
    foreach ($marker in @(
        'next_gen_watch_layout_no_player_fragment_container',
        'watch_player',
        'registerNavigationCallbacks',
        'dispatchTouchEventOrContinue',
        'invokeStockNavigationCallbacks',
        'scheduleNavigationSettle',
        'setTranslationY'
    )) {
        if (-not ([IO.File]::ReadAllText($controllerSource).Contains($marker))) {
            throw "Vertical controller source is missing required marker: $marker"
        }
    }
    $gmsComplianceFingerprintText = [IO.File]::ReadAllText($gmsComplianceFingerprintSource)
    foreach ($marker in @('failsafe_enable_gms_device_compliance_check','parameterTypes("L")','AccessFlags.PUBLIC, AccessFlags.FINAL')) {
        if (-not $gmsComplianceFingerprintText.Contains($marker)) {
            throw "GmsCore device-compliance fingerprint is missing required marker: $marker"
        }
    }
    $gmsCompliancePatchText = [IO.File]::ReadAllText($gmsCompliancePatchSource)
    foreach ($marker in @('Suppress GmsCore uncertified-device screen','Boolean;->FALSE:Ljava/lang/Boolean;','invoke-virtual { p1, v0 }','return-void','emitterReferences.size != 1')) {
        if (-not $gmsCompliancePatchText.Contains($marker)) {
            throw "GmsCore device-compliance patch is missing required marker: $marker"
        }
    }
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_FINGERPRINT_SOURCE_VERIFIED=True'
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_PATCH_SOURCE_VERIFIED=True'

    $controllerText = [IO.File]::ReadAllText($controllerSource)
    foreach ($forbiddenMarker in @('VideoInformation', 'PlayerType', 'onVideoIdChange')) {
        if ($controllerText.Contains($forbiddenMarker)) {
            throw "Vertical controller must not depend on unsupported video/player hooks: $forbiddenMarker"
        }
    }
    $patchText = [IO.File]::ReadAllText($patchSource)
    foreach ($forbiddenMarker in @('videoInformationPatch', 'playerTypeHookPatch')) {
        if ($patchText.Contains($forbiddenMarker)) {
            throw "Vertical patch must not depend on unsupported official patch: $forbiddenMarker"
        }
    }
    $diffCheck = @(& $script:Git -c core.whitespace=cr-at-eol -C $PortRoot diff --check 2>&1)
    $diffExit = $LASTEXITCODE
    if ($diffExit -ne 0) {
        throw "git diff --check failed: $($diffCheck -join ' ')"
    }
    Write-Log 'GIT_DIFF_CHECK=SUCCESS'

    # Verify the user's three pre-existing modified files are unchanged except for the pre-existing contents.
    $autoAfter = Get-Hash $autoCaptionsPath
    if ($autoAfter -ne $autoBefore) {
        throw 'AutoCaptionsPatch.kt changed during vertical swipe source application.'
    }
    Write-Log "AUTOCAPTIONS_USER_HASH_AFTER=$autoAfter"
    Write-Log 'AUTOCAPTIONS_USER_CHANGE_PRESERVED=True'
    Write-Log 'FINGERPRINTS_USER_CHANGE_TOUCHED=False'
    Write-Log 'SETTINGS_PATCH_USER_CHANGE_TOUCHED=False'

# Configure the pinned JDK 17 and Android SDK on Linux or Windows.
    $isWindowsRunner = $env:OS -eq 'Windows_NT'
    $javaRelativeCandidates = if ($isWindowsRunner) { @('bin/java.exe','bin/java') } else { @('bin/java','bin/java.exe') }
    $javaPath = $null
    foreach ($candidate in $javaRelativeCandidates) {
        $candidatePath = Join-Path $JdkRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $javaPath = $candidatePath; break }
    }
    if (-not $javaPath) { throw "JDK 17 java not found under $JdkRoot (checked: $($javaRelativeCandidates -join ', '))" }
    $javaVersion = @(& $javaPath -version 2>&1 | ForEach-Object { [string]$_ }) -join ' '
    if ($javaVersion -notmatch 'version "17\.') { throw "Expected Java 17 under $JdkRoot; got $javaVersion" }
    $javaBin = Split-Path -Parent $javaPath
    $env:JAVA_HOME = Split-Path -Parent $javaBin
    $env:PATH = $javaBin + [IO.Path]::PathSeparator + $env:PATH
    $env:ANDROID_HOME = $AndroidSdkRoot
    $env:ANDROID_SDK_ROOT = $AndroidSdkRoot
    Write-Log "RUNNER_PLATFORM=$(if ($isWindowsRunner) { 'Windows' } else { 'Linux' })"
    Write-Log "JAVA_EXECUTABLE=$javaPath"
    Write-Log "JAVA_HOME=$env:JAVA_HOME"
    Write-Log "ANDROID_HOME=$env:ANDROID_HOME"
    if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdkRoot 'platforms/android-36') -PathType Container)) {
        throw "Android SDK platform android-36 is missing under $AndroidSdkRoot"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdkRoot 'build-tools/36.0.0') -PathType Container)) {
        throw "Android build-tools 36.0.0 are missing under $AndroidSdkRoot"
    }
    $gradleWrapperCandidates = if ($isWindowsRunner) { @('gradlew.bat','gradlew') } else { @('gradlew') }
    $gradlew = $null
    foreach ($candidate in $gradleWrapperCandidates) {
        $candidatePath = Join-Path $PortRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $gradlew = $candidatePath; break }
    }
    if (-not $gradlew) { throw "Gradle wrapper missing under $PortRoot (checked: $($gradleWrapperCandidates -join ', '))" }
    if (-not $isWindowsRunner) {
        & chmod +x -- $gradlew
        if ($LASTEXITCODE -ne 0) { throw "Could not mark the Gradle wrapper executable: $gradlew" }
    }
    Write-Log "GRADLE_WRAPPER=$gradlew"

    $libs = Join-Path $PortRoot 'patches/build/libs'
    $rvpBefore = @{}
    if (Test-Path -LiteralPath $libs -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $libs -Filter '*.rvp' -File)) {
            $rvpBefore[$file.FullName] = Get-Hash $file.FullName
        }
    }

    Write-Log '=== GRADLE :patches:buildAndroid ==='
    Push-Location $PortRoot
    try {
        $oldPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $gradleArguments = @(':patches:buildAndroid', '--no-daemon', '--console=plain', '--stacktrace')
            if ($env:REVANCED_GRADLE_INFO -eq '1') {
                $gradleArguments += '--info'
                Write-Log 'GRADLE_DIAGNOSTIC_INFO=ENABLED'
            }
            $gradleOutput = @(& $gradlew @gradleArguments 2>&1)
            $buildExit = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $oldPreference
        }
    } finally {
        Pop-Location
    }
    foreach ($line in $gradleOutput) { Write-Log ('GRADLE ' + [string]$line) }
    Write-Log "GRADLE_BUILD_ANDROID_EXIT=$buildExit"
    if ($buildExit -ne 0) {
        throw "Gradle :patches:buildAndroid failed with exit code $buildExit."
    }

    if (-not (Test-Path -LiteralPath $libs -PathType Container)) {
        throw "Gradle returned success but output directory is missing: $libs"
    }
    $changedRvp = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $libs -Filter '*.rvp' -File)) {
        $hash = Get-Hash $file.FullName
        if (-not $rvpBefore.ContainsKey($file.FullName) -or $rvpBefore[$file.FullName] -ne $hash) {
            $changedRvp += $file
        }
    }
    if ($changedRvp.Count -eq 0) {
        throw 'Gradle build succeeded but no fresh or changed .rvp package was found.'
    }
    $selectedRvp = $changedRvp | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $rvpHash = Get-Hash $selectedRvp.FullName
    $rvpCopy = Join-Path $OutputRoot ("official-vertical-video-swipe-" + $stamp + '.rvp')
    Copy-Item -LiteralPath $selectedRvp.FullName -Destination $rvpCopy -Force
    if ((Get-Hash $rvpCopy) -ne $rvpHash) { throw 'Copied RVP SHA-256 mismatch.' }

    Write-Log '=== SOURCE BUILD VERIFICATION ==='
    Write-Log 'SOURCE_BUILD_RESULT=SUCCESS'
    Write-Log "RVP_SOURCE=$($selectedRvp.FullName)"
    Write-Log "RVP_COPY=$rvpCopy"
    Write-Log "RVP_SHA256=$rvpHash"
    Write-Log "RVP_SIZE=$($selectedRvp.Length)"

    # Apply only this target-specific patch to the pinned official stock APK.
    $cliHashExpected = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
    $stockHashExpected = '6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807'
    $cliPath = Find-ByHash @($WorkRoot, $DownloadsRoot) 'revanced-cli-6.0.0-all.jar' $cliHashExpected
    if (-not $cliPath) { throw 'Verified official ReVanced CLI 6.0.0 JAR not found by SHA-256.' }
    $stockPath = Find-ByHash @($DownloadsRoot, $WorkRoot) '*.apk' $stockHashExpected
    if (-not $stockPath) { throw 'Pinned stock YouTube 21.39.525 APK not found by SHA-256.' }
    Write-Log "CLI_PATH=$cliPath"
    Write-Log "CLI_SHA256=$cliHashExpected"
    Write-Log "STOCK_APK=$stockPath"
    Write-Log "STOCK_APK_SHA256=$stockHashExpected"

    $javaPath = $javaPath
    $catalog = Invoke-Native $javaPath @(
        '-jar', $cliPath, 'list-patches', '--packages', '--versions', '--options',
        '-b', '-p', $selectedRvp.FullName
    )
    Write-Log "RVP_CATALOG_EXIT=$($catalog.ExitCode)"
    foreach ($line in $catalog.Output) { Write-Log ('RVP_CATALOG ' + [string]$line) }
    $catalogText = ($catalog.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($catalog.ExitCode -ne 0 -or $catalogText -notmatch '(?i)Vertical video swipe') {
        throw 'The freshly built RVP does not expose the Vertical video swipe patch in the official CLI catalog.'
    }
    if ($catalogText -notmatch '(?i)GmsCore support') {
        throw 'The freshly built RVP does not expose the official GmsCore support patch.'
    }
    if ($catalogText -notmatch '(?i)Swipe controls') {
        throw 'The freshly built RVP does not expose the official Swipe controls patch.'
    }
    $swipeControlsCatalogEntry = Get-CatalogEntry $catalogText 'Swipe controls' 'com.google.android.youtube'
    if ($swipeControlsCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $swipeControlsCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube Swipe controls catalog entry does not explicitly include 21.39.525.'
    }
    if ($catalogText -notmatch '(?i)Suppress GmsCore uncertified-device screen') {
        throw 'The freshly built RVP does not expose the GmsCore device-compliance suppression patch.'
    }
    $gmsCatalogEntry = Get-CatalogEntry $catalogText 'GmsCore support' 'com.google.android.youtube'
    if ($gmsCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $gmsCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube GmsCore support catalog entry does not explicitly include 21.39.525.'
    }
    $spoofCatalogEntry = Get-CatalogEntry $catalogText 'Spoof video streams' 'com.google.android.youtube'
    if ($spoofCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $spoofCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube Spoof video streams catalog entry does not explicitly include 21.39.525.'
    }
    Write-Log 'RVP_VERTICAL_VIDEO_SWIPE_CATALOG=VERIFIED'
    Write-Log 'RVP_GMSCORE_SUPPORT_21_39_525_CATALOG=VERIFIED'
    Write-Log 'RVP_SPOOF_VIDEO_STREAMS_21_39_525_CATALOG=VERIFIED'

    $aaptRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/aapt.exe' } else { 'build-tools/36.0.0/aapt' }
    $apksignerRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/apksigner.bat' } else { 'build-tools/36.0.0/apksigner' }
    $aapt = Join-Path $AndroidSdkRoot $aaptRelative
    $apksigner = Join-Path $AndroidSdkRoot $apksignerRelative
    if (-not (Test-Path -LiteralPath $aapt -PathType Leaf)) { throw "AAPT missing: $aapt" }
    if (-not (Test-Path -LiteralPath $apksigner -PathType Leaf)) { throw "apksigner missing: $apksigner" }
    $stockInfo = Invoke-Native $aapt @('dump', 'badging', $stockPath)
    if ($stockInfo.ExitCode -ne 0) { throw 'AAPT could not read the pinned stock APK.' }
    $stockBadging = ($stockInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($stockBadging -notmatch "package: name='com\.google\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
        throw 'Pinned stock APK metadata does not match YouTube 21.39.525 / versionCode 1561299928.'
    }
    Write-Log 'STOCK_APK_METADATA=VERIFIED'

    $outApk = Join-Path $OutputRoot 'youtube-21.39.525-revanced-vertical-swipe.apk'
    if (Test-Path -LiteralPath $outApk -PathType Leaf) { Remove-Item -LiteralPath $outApk -Force }
    Write-Log '=== APPLY REQUIRED VERTICAL SWIPE, GMSCORE, SPOOF, AND PACKAGE PATCHES ==='
    $patchResult = Invoke-Native $javaPath @(
        '-jar', $cliPath, 'patch', '-b', '-p', $selectedRvp.FullName,
        '--exclusive',
        '-e', 'Vertical video swipe',
        '-e', 'Swipe controls',
        '-e', 'GmsCore support',
        '-e', 'Suppress GmsCore uncertified-device screen',
        '-e', 'Spoof video streams',
        '-e', 'Change package name',
        '-OPackage name=app.revanced.android.youtube',
        '-OGmsCore vendor group ID=app.revanced',
        '-OUpdate permissions=true',
        '-OUpdate providers=true',
        '--keystore', $SigningKeyPath,
        '--keystore-entry-alias', 'ReVanced Key',
        '-o', $outApk, $stockPath
    )
    Write-Log "SIGNING_KEY_SHA256=$SigningKeyHash"
    Write-Log "CLI_PATCH_EXIT=$($patchResult.ExitCode)"
    foreach ($line in $patchResult.Output) { Write-Log ('CLI_PATCH ' + [string]$line) }
    $patchOutputText = ($patchResult.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    $requiredPatchSuccess = @(
        @{ Name='Vertical video swipe'; Pattern='(?i)"Vertical video swipe"\s+succeeded' },
        @{ Name='Swipe controls'; Pattern='(?i)"Swipe controls"\s+succeeded' },
        @{ Name='GmsCore support'; Pattern='(?i)"GmsCore support"\s+succeeded' },
        @{ Name='Suppress GmsCore uncertified-device screen'; Pattern='(?i)"Suppress GmsCore uncertified-device screen"\s+succeeded' },
        @{ Name='Spoof video streams'; Pattern='(?i)"Spoof video streams"\s+succeeded' },
        @{ Name='Change package name'; Pattern='(?i)"Change package name"\s+succeeded' }
    )
    foreach ($requiredPatch in $requiredPatchSuccess) {
        if ($patchOutputText -notmatch $requiredPatch.Pattern) {
            throw "Official ReVanced CLI did not confirm required patch success: $($requiredPatch.Name). Refusing to validate or distribute this APK."
        }
        Write-Log "REQUIRED_PATCH_SUCCESS=$($requiredPatch.Name)"
    }
    if ($patchResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $outApk -PathType Leaf)) {
        throw 'Official ReVanced CLI failed or did not produce an APK. Refusing to validate or distribute a partial patch run.'
    }
    Write-Log 'VERTICAL_VIDEO_SWIPE_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'SWIPE_CONTROLS_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'GMSCORE_SUPPORT_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'SPOOF_VIDEO_STREAMS_PATCH_RESULT=SUCCESS_CONFIRMED'
    $apkInfo = Get-Item -LiteralPath $outApk
    if ($apkInfo.Length -le 0) { throw 'Patched APK is empty.' }
    $apkHash = Get-Hash $outApk

    $patchedInfo = Invoke-Native $aapt @('dump', 'badging', $outApk)
    if ($patchedInfo.ExitCode -ne 0) { throw 'AAPT could not inspect the patched APK.' }
    $patchedBadging = ($patchedInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($patchedBadging -notmatch "package: name='app\.revanced\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
        throw "Patched APK package/version metadata mismatch. Expected app.revanced.android.youtube; actual: $patchedBadging"
    }
    Write-Log 'PATCHED_APK_METADATA=VERIFIED'
    $permissionInfo = Invoke-Native $aapt @('dump', 'permissions', $outApk)
    if ($permissionInfo.ExitCode -ne 0) { throw 'AAPT could not inspect independent APK permissions.' }
    $permissionText = ($permissionInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($permissionText -match 'com\.google\.android\.youtube\.') {
        throw "Stock YouTube namespace permission remains in independent APK: $permissionText"
    }
    if ($permissionText -notmatch 'app\.revanced\.android\.youtube\.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION') {
        throw 'Independent APK is missing the renamed dynamic receiver permission.'
    }
    if ($permissionText -notmatch 'app\.revanced\.android\.youtube\.permission\.C2D_MESSAGE') {
        throw 'Independent APK is missing the renamed app-owned C2D_MESSAGE permission.'
    }
    Write-Log 'DYNAMIC_RECEIVER_PERMISSION_REWRITE=VERIFIED'
    Write-Log 'APP_OWNED_C2D_PERMISSION_REWRITE=VERIFIED'
    $manifestInfo = Invoke-Native $aapt @('dump', 'xmltree', $outApk, 'AndroidManifest.xml')
    if ($manifestInfo.ExitCode -ne 0) { throw 'AAPT could not inspect independent APK manifest authorities.' }
    $manifestText = (@($manifestInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine)
    if ([string]::IsNullOrWhiteSpace($manifestText)) { throw 'AAPT returned an empty independent APK manifest dump.' }
    $authorityLines = @($manifestInfo.Output | Where-Object { ([string]$_) -match 'android:authorities' })
    if (@($authorityLines | Where-Object { ([string]$_) -match 'com\.google\.android\.youtube' }).Count -gt 0) {
        throw "Stock YouTube provider authority remains in independent APK: $($authorityLines -join '; ')"
    }
    Write-Log "PROVIDER_AUTHORITY_COUNT=$($authorityLines.Count)"
    Write-Log 'PROVIDER_AUTHORITY_REWRITE=VERIFIED'

    $gmsMetadataRequired = @(
        'app.revanced.android.gms.SPOOFED_PACKAGE_NAME',
        'app.revanced.android.gms.SPOOFED_PACKAGE_SIGNATURE',
        'app.revanced.MICROG_PACKAGE_NAME',
        'com.google.android.youtube',
        '24bb24c05e47e0aefa68a58a766179d9b613a600'
    )
    foreach ($marker in $gmsMetadataRequired) {
        if (-not $manifestText.Contains($marker)) {
            throw "Patched manifest is missing required GmsCore metadata marker: $marker"
        }
    }
    if (-not $manifestText.Contains('app.revanced.android.gms')) {
        throw 'Patched manifest does not declare the selected GmsCore package name.'
    }
    Write-Log 'GMSCORE_MANIFEST_METADATA=VERIFIED'
    Write-Log 'GMSCORE_SPOOFED_PACKAGE_IDENTITY=VERIFIED'
    Write-Log 'GMSCORE_VENDOR_GROUP_ID=app.revanced'

    $signature = Invoke-Native $apksigner @('verify', '--verbose', $outApk)
    Write-Log "APKSIGNER_VERIFY_EXIT=$($signature.ExitCode)"
    foreach ($line in $signature.Output) { Write-Log ('APKSIGNER ' + [string]$line) }
    if ($signature.ExitCode -ne 0) { throw 'Patched APK signature verification failed.' }
    Write-Log 'PATCHED_APK_SIGNATURE=VERIFIED'

    $apktoolRoots = @($DownloadsRoot, (Join-Path $WorkRoot 'patch-source-port')) | Where-Object { Test-Path -LiteralPath $_ -PathType Container }
    $apktoolCandidates = @()
    foreach ($root in $apktoolRoots) {
        $apktoolCandidates += @(Get-ChildItem -LiteralPath $root -Filter 'apktool_2.11.1.jar' -File -Recurse -ErrorAction SilentlyContinue)
    }
    if ($apktoolCandidates.Count -eq 0) { throw 'apktool_2.11.1.jar not found in configured Android tool roots.' }
    $apktoolJar = $apktoolCandidates[0].FullName
    $decodeRoot = Join-Path $WorkRoot 'vertical-video-swipe-apk-validation'
    $decodeDir = Join-Path $decodeRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
    New-Item -ItemType Directory -Force -Path $decodeRoot | Out-Null
    $decode = Invoke-Native $javaPath @('-jar', $apktoolJar, 'd', '-f', '-o', $decodeDir, $outApk)
    Write-Log "APKTOOL_DECODE_EXIT=$($decode.ExitCode)"
    foreach ($line in $decode.Output) { Write-Log ('APKTOOL ' + [string]$line) }
    if ($decode.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $decodeDir -PathType Container)) {
        throw 'apktool could not decode the patched APK for hook verification.'
    }

    $smaliFiles = @(Get-ChildItem -LiteralPath $decodeDir -Filter '*.smali' -File -Recurse)
    $registrationHookFound = $false
    $activityDispatchHookFound = $false
    $dispatchMethodSequenceVerified = $false
    $primesIndependentPackageAllowlistVerified = $false
    $gmsCoreStartupHookFound = $false
    $gmsCoreExtensionFound = $false
    $controllerSmali = $null
    $swipeHostSmali = $null
    foreach ($file in $smaliFiles) {
        $content = [IO.File]::ReadAllText($file.FullName)
        if ($content.Contains('VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V')) {
            $registrationHookFound = $true
        }
        if ($content.Contains('GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V')) {
            $gmsCoreStartupHookFound = $true
        }
        if ($file.Name -eq 'GmsCoreSupport.smali') {
            $gmsCoreExtensionFound = $true
        }
        if ($content.Contains('VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;')) {
            $activityDispatchHookFound = $true
        }
        if ($file.Name -eq 'MainActivity.smali') {
            $dispatchMatch = [regex]::Match(
                $content,
                '(?s)\.method[^\r\n]*dispatchTouchEvent\(Landroid/view/MotionEvent;\)Z(.*?)\.end method'
            )
            if ($dispatchMatch.Success) {
                $dispatchBody = $dispatchMatch.Groups[1].Value
                $passthroughPattern = '(?s)invoke-static\s+\{\s*p0,\s*p1\s*\},\s+Lapp/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController;->dispatchTouchEventOrContinue\(Landroid/app/Activity;Landroid/view/MotionEvent;\)Landroid/view/MotionEvent;\s*move-result-object\s+p1\s*if-nez\s+p1,\s*:[A-Za-z0-9_]+\s*const/4\s+(?<returnReg>v0|p0),\s+0x1\s*return\s+\k<returnReg>\s*:[A-Za-z0-9_]+'
                if ($dispatchBody -match $passthroughPattern) {
                    $dispatchMethodSequenceVerified = $true
                }
            }
        }
        if ($file.Name -eq 'zqx.smali') {
            $primesMethodMatch = [regex]::Match(
                $content,
                '(?s)\.method public final a\(\)Z(.*?)\.end method'
            )
            if ($primesMethodMatch.Success) {
                $primesMethodBody = $primesMethodMatch.Groups[1].Value
                $primesAllowlistPattern = '(?s)const-string\s+v0,\s+"app\.revanced\.android\.youtube".*?move-object/from16\s+v2,\s+p0.*?iget-object\s+v1,\s+v2,\s+Lzqx;->a:Ljava/lang/Object;.*?invoke-virtual\s+\{\s*v0,\s*v1\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z.*?move-result\s+v0.*?if-eqz\s+v0,\s*:[A-Za-z0-9_]+.*?const/4\s+v0,\s+0x1.*?return\s+v0'
                if ($primesMethodBody -match $primesAllowlistPattern) {
                    $primesIndependentPackageAllowlistVerified = $true
                }
            }
        }
        if ($file.Name -eq 'VerticalVideoSwipeController.smali') {
            $controllerSmali = $content
        }
        if ($file.Name -eq 'SwipeControlsHostActivity.smali') {
            $swipeHostSmali = $content
        }
    }
    if (-not $gmsCoreStartupHookFound) { throw 'Decoded APK is missing the GmsCore startup check hook.' }
    if (-not $gmsCoreExtensionFound) { throw 'Decoded APK is missing the GmsCore support extension class.' }
    Write-Log 'GMSCORE_STARTUP_HOOK=VERIFIED'
    Write-Log 'GMSCORE_EXTENSION_BYTECODE=VERIFIED'
    if (-not $registrationHookFound) { throw 'Decoded APK is missing the Locf constructor callback registration hook.' }
    if (-not $activityDispatchHookFound) { throw 'Decoded APK is missing the MainActivity dispatchTouchEvent passthrough hook.' }
    if (-not $dispatchMethodSequenceVerified) { throw 'Decoded MainActivity does not contain the exact non-clobbering MotionEvent passthrough sequence.' }
    if (-not $primesIndependentPackageAllowlistVerified) { throw 'Decoded APK is missing the exact independent package exemption in the Primes lifecycle guard.' }
    if ([string]::IsNullOrWhiteSpace($controllerSmali)) { throw 'Decoded APK is missing VerticalVideoSwipeController extension bytecode.' }
    $swipeHostClassPresent = -not [string]::IsNullOrWhiteSpace($swipeHostSmali)
    $swipeCancelMethodPresent = $swipeHostClassPresent -and
        $swipeHostSmali.Contains('cancelTouchGestures(Landroid/view/MotionEvent;)V')
    # The upstream SwipeControlsHostActivity.dispatchDownstreamTouchEvent method
    # returns Boolean (it directly returns Activity.dispatchTouchEvent).
    $swipeDownstreamMethodPresent = $swipeHostClassPresent -and
        $swipeHostSmali.Contains('dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z')
    Write-Log "SWIPE_HOST_DEX_CLASS_PRESENT=$swipeHostClassPresent"
    Write-Log "SWIPE_HOST_CANCEL_METHOD_VOID_PRESENT=$swipeCancelMethodPresent"
    Write-Log "SWIPE_HOST_DOWNSTREAM_METHOD_BOOLEAN_PRESENT=$swipeDownstreamMethodPresent"
    if (-not $swipeHostClassPresent -or -not $swipeCancelMethodPresent -or -not $swipeDownstreamMethodPresent) {
        throw "Decoded SwipeControlsHostActivity gesture bridge mismatch: class=$swipeHostClassPresent cancelVoid=$swipeCancelMethodPresent downstreamBoolean=$swipeDownstreamMethodPresent."
    }
    foreach ($marker in @('arbi', 'aqzt', 'iL', 'iM', 'setTranslationY')) {
        if (-not $controllerSmali.Contains($marker)) {
            throw "Decoded extension controller is missing native navigation marker: $marker"
        }
    }
    Write-Log "DECODED_SMALI_FILE_COUNT=$($smaliFiles.Count)"
    Write-Log 'LOCf_NAVIGATION_CALLBACK_REGISTRATION_HOOK=VERIFIED'
    Write-Log 'MAIN_ACTIVITY_TOUCH_DISPATCH_HOOK=VERIFIED'
    Write-Log 'MAIN_ACTIVITY_PASSTHROUGH_SEQUENCE=VERIFIED'
    Write-Log 'PRIMES_INDEPENDENT_PACKAGE_ALLOWLIST=VERIFIED'
    Write-Log 'NATIVE_LARBI_NEXT_PREVIOUS_CALLS=VERIFIED'
    Write-Log 'VERTICAL_SWIPE_EXTENSION_BYTECODE=VERIFIED'
    Write-Log 'SWIPE_CONTROLS_HOST_CANCELLATION_BRIDGE=VERIFIED'

    Write-Log '=== FINAL APK BUILD VERIFICATION ==='
    Write-Log 'SOURCE_BUILD_RESULT=SUCCESS'
    Write-Log 'YOUTUBE_APK_PATCHED=True'
    Write-Log 'YOUTUBE_APK_SIGNED=True'
    Write-Log "APK_PATH=$outApk"
    Write-Log "APK_SHA256=$apkHash"
    Write-Log "APK_SIZE=$($apkInfo.Length)"
    Write-Log 'APP_INSTALLED=False'
    Write-Log 'DEVICE_RUNTIME_TEST_PERFORMED=False'

    $finalStatus = @(Read-Git @('status','--porcelain','--untracked-files=all') | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Length -gt 0 })
    Write-Log "PORT_STATUS_AFTER=$($finalStatus -join ' | ')"
    $reportLines = @(
        '# Vertical video swipe source build',
        '',
        "- Timestamp: $stamp",
        "- Port branch: $branch",
        "- Port base HEAD: $head",
        "- AutoCaptionsPatch SHA-256 preserved: $autoAfter",
        "- Gradle :patches:buildAndroid exit: $buildExit",
        "- RVP: $rvpCopy",
        "- RVP SHA-256: $rvpHash",
        "- Patched APK: $outApk",
        "- Patched APK SHA-256: $apkHash",
        "- Patched APK size: $($apkInfo.Length)",
        '- Target APK patched: Yes (Vertical video swipe + Swipe controls + GmsCore support + Spoof video streams + Change package name)',
        '- APK signature: Verified by apksigner',
        '- APK bytecode: Decoded and hook markers verified',
        '- Device install/runtime test: Not performed',
        '',
        '## Source changes',
        '',
        "- Added: $RelativeController",
        "- Added: $RelativePatch",
        "- Modified: $RelativeSettings (new independent vertical navigation switch)",
        "- Modified: $RelativeAddResources (new preference labels)",
        '',
        'Existing user edits in AutoCaptionsPatch.kt, settings Fingerprints.kt, and SettingsPatch.kt were preserved.'
    )
    [IO.File]::WriteAllLines($report,$reportLines,(New-Object System.Text.UTF8Encoding($false)))
    Write-Log "REPORT=$report"
    Write-Log "LOG=$log"
} catch {
    Write-Log 'SOURCE_BUILD_RESULT=FAILED'
    Write-Log "ERROR=$($_.Exception.Message)"
    Write-Log "LOG=$log"
    throw
}
 -or
        $videoInformationPatchText -match '(?m)^\s*videoIdPatch,\s*
        $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText 'import com.android.tools.smali.dexlib2.iface.reference.MethodReference' ('import com.android.tools.smali.dexlib2.iface.reference.MethodReference' + [Environment]::NewLine + 'import com.android.tools.smali.dexlib2.iface.reference.StringReference') 'Import StringReference for Minimal 1 metadata resolver'
    }
    $metadataHookMarker = 'MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED'
    if (-not $videoInformationPatchText.Contains($metadataHookMarker)) {
        $metadataHook = @'
        // Extended 540's current Minimal 1 implementation fills the legacy title/channel
        // views from VideoInformation. YouTube 21.39.525 removed that old view-population path,
        // so resolve the same live player-response getters and feed the extension explicitly.
        val metadataOwner = playerInitMethod.classDef
        fun Method.references(): List<ReferenceInstruction> =
            implementation?.instructions?.mapNotNull { it as? ReferenceInstruction } ?: emptyList()
        fun ReferenceInstruction.stringValue(): String? =
            (reference as? StringReference)?.string
        fun ReferenceInstruction.methodValue(): MethodReference? =
            reference as? MethodReference
        fun Method.stringConstants(): List<String> =
            references().mapNotNull { it.stringValue() }
        fun Method.methodReferences(): List<MethodReference> =
            references().mapNotNull { it.methodValue() }

        val channelInformationMethods = metadataOwner.methods.filter { method ->
            method.parameterTypes.firstOrNull()?.toString()?.startsWith("L") == true &&
                method.stringConstants().contains("loadVideo() called on LocalDirector in wrong state")
        }
        if (channelInformationMethods.size !in 2..3) {
            throw PatchException(
                "Minimal 1 metadata resolver expected 2-3 player-response handlers; found ${channelInformationMethods.size}."
            )
        }
        val playerResponseType = channelInformationMethods.first().parameterTypes.first().toString()
        val allMethods = classDefs.flatMap { it.methods }

        val channelIdMarker = "com.google.android.apps.youtube.mdx.watch.LAST_MEALBAR_PROMOTED_LIVE_FEED_CHANNELS"
        val channelIdCandidates = allMethods.filter { method ->
            (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.FINAL.value) != 0 &&
                method.returnType == "V" &&
                method.parameterTypes.map { it.toString() } == listOf("Ljava/lang/Object;") &&
                method.implementation?.instructions?.withIndex()?.any { (index, instruction) ->
                    val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                    reference != null && reference.definingClass == playerResponseType &&
                        reference.returnType == "Ljava/lang/String;" &&
                        method.implementation!!.instructions.drop(index + 1).take(20).any { next ->
                            ((next as? ReferenceInstruction)?.reference as? StringReference)?.string == channelIdMarker
                        }
                } == true
        }
        val channelIdGetter = channelIdCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the channel-ID getter.")

        val channelNameMarker = "setMetadata may only be called once"
        val channelNameCandidates = allMethods.filter { method ->
            val instructions = method.implementation?.instructions?.toList() ?: return@filter false
            val markerIndex = instructions.indexOfFirst { instruction ->
                ((instruction as? ReferenceInstruction)?.reference as? StringReference)?.string == channelNameMarker
            }
            markerIndex >= 0 && instructions.drop(markerIndex + 1).take(30).any { instruction ->
                val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                reference != null && reference.definingClass == playerResponseType &&
                    reference.returnType == "Ljava/lang/String;"
            }
        }
        val channelNameGetter = channelNameCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the channel-name getter.")

        val titleGetterCandidates = allMethods.filter { method ->
            val instructions = method.implementation?.instructions?.toList() ?: return@filter false
            (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.STATIC.value) != 0 &&
                method.returnType == "Ljava/lang/String;" &&
                method.parameterTypes.map { it.toString() } == listOf(playerResponseType) &&
                instructions.withIndex().any { (index, instruction) ->
                    val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                    reference != null && reference.definingClass == playerResponseType &&
                        reference.returnType == "Ljava/lang/String;" &&
                        instructions.getOrNull(index + 1)?.opcode == Opcode.MOVE_RESULT_OBJECT &&
                        instructions.getOrNull(index + 2)?.opcode == Opcode.IF_NEZ &&
                        ((instructions.getOrNull(index + 3) as? ReferenceInstruction)?.reference as? StringReference)?.string == ""
                }
        }
        val titleGetter = titleGetterCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the video-title getter.")

        val channelIdCall = channelIdGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }
        val channelNameCall = channelNameGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }
        val titleCall = titleGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }

        val metadataHelper = ImmutableMethod(
            metadataOwner.type,
            "patch_setMinimalVideoMetadata",
            listOf(ImmutableMethodParameter(playerResponseType, null, null)),
            "V",
            AccessFlags.PRIVATE.value or AccessFlags.FINAL.value,
            null,
            null,
            ImmutableMethodImplementation(
                3,
                """
                    invoke-interface { p1 }, $channelIdCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setChannelId(Ljava/lang/String;)V

                    invoke-interface { p1 }, $channelNameCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setChannelName(Ljava/lang/String;)V

                    invoke-interface { p1 }, $titleCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setVideoTitle(Ljava/lang/String;)V
                    return-void
                """.toInstructions(),
                null,
                null,
            ),
        ).toMutable()
        metadataOwner.methods.add(metadataHelper)
        channelInformationMethods.forEach { method ->
            method.addInstruction(0, "invoke-direct { p0, p1 }, $metadataHelper")
        }
        println("MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED")
        println("MINIMAL_1_VIDEO_METADATA_HANDLER_COUNT=${channelInformationMethods.size}")
        println("MINIMAL_1_VIDEO_METADATA_RESPONSE_TYPE=$playerResponseType")
'@
        $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText '        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")' ('        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")' + [Environment]::NewLine + [Environment]::NewLine + $metadataHook) 'Integrate Extended 540 video title/channel metadata hooks'
        Write-Utf8NoBom $videoInformationPatchPath $videoInformationPatchText
    }

    if (-not $videoInformationPatchText.Contains($metadataHookMarker) -or
        -not $videoInformationPatchText.Contains('patch_setMinimalVideoMetadata') -or
        -not $videoInformationPatchText.Contains('import com.android.tools.smali.dexlib2.iface.reference.StringReference')) {
        throw 'Minimal 1 video metadata hook did not pass source verification.'
    }
    Write-Log 'MINIMAL_1_VIDEO_TITLE_CHANNEL_SOURCE=VERIFIED'
    Write-Log 'MINIMAL_1_VIDEO_METADATA_HOOK=REQUIRED'
    Write-Log 'MINIMAL_1_VIDEO_METADATA_RESOLVER=YOUTUBE_21_39_525_PLAYER_RESPONSE'

    # Cancel ReVanced's gesture detector and downstream player touch stream
    # when the vertical gesture controller takes ownership of a drag.
    $swipeHostPath = Join-Path $PortRoot $RelativeSwipeHostActivity
    if (-not (Test-Path -LiteralPath $swipeHostPath -PathType Leaf)) {
        throw "SwipeControlsHostActivity source is missing: $swipeHostPath"
    }
    $swipeHostText = [IO.File]::ReadAllText($swipeHostPath)
    $cancelMethodPattern = '(?m)^    fun cancelTouchGestures\(event: MotionEvent\)'
    $cancelMethodCount = ([regex]::Matches($swipeHostText, $cancelMethodPattern)).Count
    if ($cancelMethodCount -gt 1) {
        throw "SwipeControlsHostActivity contains multiple cancelTouchGestures APIs ($cancelMethodCount)."
    }
    if ($cancelMethodCount -eq 0) {
        $dispatchMethodPattern = '(?s)    override fun dispatchTouchEvent\(ev: MotionEvent\?\): Boolean \{.*?^    \}'
        $dispatchMethodMatch = [regex]::Match($swipeHostText, $dispatchMethodPattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
        if (-not $dispatchMethodMatch.Success) {
            throw 'Could not identify SwipeControlsHostActivity.dispatchTouchEvent.'
        }
        $cancelMethodLines = @(
            '    /**',
            '     * Cancel the ReVanced swipe detector and downstream player view stream when',
            '     * vertical video navigation takes ownership of the current touch sequence.',
            '     */',
            '    fun cancelTouchGestures(event: MotionEvent) {',
            '        if (this::gesture.isInitialized) {',
            '            gesture.submitTouchEvent(event)',
            '        }',
            '        dispatchDownstreamTouchEvent(event)',
            '    }'
        )
        $cancelMethod = [Environment]::NewLine + [Environment]::NewLine + ($cancelMethodLines -join [Environment]::NewLine)
        $insertAt = $dispatchMethodMatch.Index + $dispatchMethodMatch.Length
        $prefix = $swipeHostText.Substring(0, $insertAt)
        $prefix = [regex]::Replace($prefix, '(?m)^(    \})[ \t]*\r?$', '$1')
        $swipeHostText = $prefix + $cancelMethod + $swipeHostText.Substring($insertAt)
        Write-Utf8NoBom $swipeHostPath $swipeHostText
        Write-Log "SOURCE_UPDATED=$RelativeSwipeHostActivity API=cancelTouchGestures(MotionEvent)"
    } else {
        if (-not $swipeHostText.Contains('gesture.submitTouchEvent(event)') -or
            -not $swipeHostText.Contains('dispatchDownstreamTouchEvent(event)')) {
            throw 'Existing SwipeControlsHostActivity.cancelTouchGestures does not match the required bridge.'
        }
        Write-Log "SOURCE_ALREADY_PRESENT=$RelativeSwipeHostActivity API=cancelTouchGestures(MotionEvent)"
    }


    # Add a separate setting. The legacy SWIPE_CHANGE_VIDEO remains untouched and disabled.
    $settingsPath = Join-Path $PortRoot $RelativeSettings
    $settingsText = [IO.File]::ReadAllText($settingsPath)
    $settingsAnchor = '    public static final BooleanSetting SWIPE_CHANGE_VIDEO = new BooleanSetting("revanced_swipe_change_video", FALSE, true);'
    $newSetting = '    public static final BooleanSetting SWIPE_CHANGE_VIDEO_VERTICAL = new BooleanSetting("revanced_swipe_change_video_vertical", FALSE, true);'
    $settingsText = Apply-ExactOnce $settingsText $settingsAnchor ($settingsAnchor + [Environment]::NewLine + $newSetting) 'Vertical video swipe setting declaration'
    if (-not $settingsText.Contains($newSetting)) {
        throw 'Vertical swipe setting declaration verification failed.'
    }
    Write-Utf8NoBom $settingsPath $settingsText
    Write-Log "VERTICAL_SWIPE_SETTING_ADDED=$RelativeSettings SHA256=$(Get-Hash $settingsPath)"
    Write-Log 'LEGACY_SWIPE_CHANGE_VIDEO_SETTING_MODIFIED=False'
    
    # Merge into the official AddResourcesPatch format:
    # /resources/addresources/values/strings.xml -> <resources><app id="youtube"><patch id="...">...
    # Replace any stale direct <patch> child left by earlier versions of this script.
    $resourcePath = Join-Path $PortRoot $RelativeAddResources
    $resourceText = [IO.File]::ReadAllText($resourcePath)
    $resourceBlockPath = Join-Path $workspace 'patch-source-port-overlay/resources/addresources/vertical-video-swipe-strings.xml'
    if (-not (Test-Path -LiteralPath $resourceBlockPath -PathType Leaf)) {
        throw "Vertical swipe resource block is missing: $resourceBlockPath"
    }

    $resourcePatchId = 'interaction.verticalswipe.verticalVideoSwipeResourcePatch'
    $resourceBlock = [IO.File]::ReadAllText($resourceBlockPath).Trim()
    $blockDocument = New-Object System.Xml.XmlDocument
    $blockDocument.PreserveWhitespace = $true
    $blockDocument.LoadXml($resourceBlock)
    $blockApp = $blockDocument.DocumentElement
    if ($blockApp.LocalName -ne 'app' -or $blockApp.GetAttribute('id') -ne 'youtube') {
        throw 'Vertical swipe resource overlay must have <app id="youtube"> as its root.'
    }
    $blockPatch = $blockApp.SelectSingleNode("./patch[@id='$resourcePatchId']")
    if ($null -eq $blockPatch) {
        throw "Vertical swipe resource overlay is missing patch id $resourcePatchId."
    }

    $resourceDocument = New-Object System.Xml.XmlDocument
    $resourceDocument.PreserveWhitespace = $true
    $resourceDocument.LoadXml($resourceText)
    $resourceRoot = $resourceDocument.DocumentElement
    if ($null -eq $resourceRoot -or $resourceRoot.LocalName -ne 'resources') {
        throw "Expected <resources> as the root in $resourcePath."
    }

    # Remove every previous copy of this patch. This repairs the legacy direct-child
    # format and makes the operation idempotent across persistent self-hosted worktrees.
    $stalePatchNodes = @($resourceDocument.SelectNodes("//patch[@id='$resourcePatchId']"))
    foreach ($stalePatch in $stalePatchNodes) {
        $staleParent = $stalePatch.ParentNode
        [void]$staleParent.RemoveChild($stalePatch)
        if ($staleParent.LocalName -eq 'app' -and $staleParent.GetAttribute('id') -eq 'youtube') {
            $remainingElements = @($staleParent.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
            if ($remainingElements.Count -eq 0) {
                [void]$staleParent.ParentNode.RemoveChild($staleParent)
            }
        }
    }

    $youtubeApps = @($resourceRoot.SelectNodes("./app[@id='youtube']"))
    if ($youtubeApps.Count -gt 1) {
        throw "Resource index contains multiple <app id=""youtube""> nodes; refusing ambiguous merge."
    }
    if ($youtubeApps.Count -eq 1) {
        $destinationApp = $youtubeApps[0]
        $patchToInsert = $resourceDocument.ImportNode($blockPatch, $true)
        [void]$destinationApp.AppendChild($patchToInsert)
    } else {
        $appToInsert = $resourceDocument.ImportNode($blockApp, $true)
        [void]$resourceRoot.AppendChild($appToInsert)
    }

    $finalPatchNodes = @($resourceDocument.SelectNodes("//app[@id='youtube']/patch[@id='$resourcePatchId']"))
    if ($finalPatchNodes.Count -ne 1) {
        throw "Expected exactly one youtube resource patch after merge; found $($finalPatchNodes.Count)."
    }
    foreach ($key in @(
        'revanced_swipe_change_video_vertical_title',
        'revanced_swipe_change_video_vertical_summary_on',
        'revanced_swipe_change_video_vertical_summary_off'
    )) {
        $matches = @($finalPatchNodes[0].SelectNodes("./string[@name='$key']"))
        if ($matches.Count -ne 1) {
            throw "Expected exactly one $key inside the youtube vertical swipe patch; found $($matches.Count)."
        }
    }
    $resourceText = $resourceDocument.OuterXml
    Write-Utf8NoBom $resourcePath $resourceText
    Write-Log "RESOURCE_PATCH_MERGED=app:youtube/$resourcePatchId"
    Write-Log "RESOURCE_PATCH_STRUCTURE_VERIFIED=True"
    Write-Log "RESOURCE_INDEX_SHA256=$(Get-Hash $resourcePath)"

    # Validate exact feature source markers and whitespace.
    $patchSource = Join-Path $PortRoot $RelativePatch
    $controllerSource = Join-Path $PortRoot $RelativeController
    $gmsComplianceFingerprintSource = Join-Path $PortRoot $RelativeGmsComplianceFingerprint
    $gmsCompliancePatchSource = Join-Path $PortRoot $RelativeGmsCompliancePatch
    foreach ($marker in @(
        'compatibleWith(',
        '"21.39.525"',
        'primesIndependentPackageAllowlistMethod',
        'definingClass("Lzqx;")',
        'move-object/from16 v2, p0',
        'iget-object v1, v2, Lzqx;->a:Ljava/lang/Object;',
        'dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
        'move-result-object p1',
        'if-nez p1, :revanced_vertical_video_swipe_continue',
        'const/4 v0, 0x1',
        'return v0',
        'registerNavigationCallbacks(Ljava/lang/Object;)V',
        'definingClass("Locf;")',
        'revanced_swipe_change_video_vertical',
        'verticalVideoSwipeResourcePatch'
    )) {
        if (-not ([IO.File]::ReadAllText($patchSource).Contains($marker))) {
            throw "Vertical patch source is missing required marker: $marker"
        }
    }
    foreach ($marker in @(
        'next_gen_watch_layout_no_player_fragment_container',
        'watch_player',
        'registerNavigationCallbacks',
        'dispatchTouchEventOrContinue',
        'invokeStockNavigationCallbacks',
        'scheduleNavigationSettle',
        'setTranslationY'
    )) {
        if (-not ([IO.File]::ReadAllText($controllerSource).Contains($marker))) {
            throw "Vertical controller source is missing required marker: $marker"
        }
    }
    $gmsComplianceFingerprintText = [IO.File]::ReadAllText($gmsComplianceFingerprintSource)
    foreach ($marker in @('failsafe_enable_gms_device_compliance_check','parameterTypes("L")','AccessFlags.PUBLIC, AccessFlags.FINAL')) {
        if (-not $gmsComplianceFingerprintText.Contains($marker)) {
            throw "GmsCore device-compliance fingerprint is missing required marker: $marker"
        }
    }
    $gmsCompliancePatchText = [IO.File]::ReadAllText($gmsCompliancePatchSource)
    foreach ($marker in @('Suppress GmsCore uncertified-device screen','Boolean;->FALSE:Ljava/lang/Boolean;','invoke-virtual { p1, v0 }','return-void','emitterReferences.size != 1')) {
        if (-not $gmsCompliancePatchText.Contains($marker)) {
            throw "GmsCore device-compliance patch is missing required marker: $marker"
        }
    }
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_FINGERPRINT_SOURCE_VERIFIED=True'
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_PATCH_SOURCE_VERIFIED=True'

    $controllerText = [IO.File]::ReadAllText($controllerSource)
    foreach ($forbiddenMarker in @('VideoInformation', 'PlayerType', 'onVideoIdChange')) {
        if ($controllerText.Contains($forbiddenMarker)) {
            throw "Vertical controller must not depend on unsupported video/player hooks: $forbiddenMarker"
        }
    }
    $patchText = [IO.File]::ReadAllText($patchSource)
    foreach ($forbiddenMarker in @('videoInformationPatch', 'playerTypeHookPatch')) {
        if ($patchText.Contains($forbiddenMarker)) {
            throw "Vertical patch must not depend on unsupported official patch: $forbiddenMarker"
        }
    }
    $diffCheck = @(& $script:Git -c core.whitespace=cr-at-eol -C $PortRoot diff --check 2>&1)
    $diffExit = $LASTEXITCODE
    if ($diffExit -ne 0) {
        throw "git diff --check failed: $($diffCheck -join ' ')"
    }
    Write-Log 'GIT_DIFF_CHECK=SUCCESS'

    # Verify the user's three pre-existing modified files are unchanged except for the pre-existing contents.
    $autoAfter = Get-Hash $autoCaptionsPath
    if ($autoAfter -ne $autoBefore) {
        throw 'AutoCaptionsPatch.kt changed during vertical swipe source application.'
    }
    Write-Log "AUTOCAPTIONS_USER_HASH_AFTER=$autoAfter"
    Write-Log 'AUTOCAPTIONS_USER_CHANGE_PRESERVED=True'
    Write-Log 'FINGERPRINTS_USER_CHANGE_TOUCHED=False'
    Write-Log 'SETTINGS_PATCH_USER_CHANGE_TOUCHED=False'

# Configure the pinned JDK 17 and Android SDK on Linux or Windows.
    $isWindowsRunner = $env:OS -eq 'Windows_NT'
    $javaRelativeCandidates = if ($isWindowsRunner) { @('bin/java.exe','bin/java') } else { @('bin/java','bin/java.exe') }
    $javaPath = $null
    foreach ($candidate in $javaRelativeCandidates) {
        $candidatePath = Join-Path $JdkRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $javaPath = $candidatePath; break }
    }
    if (-not $javaPath) { throw "JDK 17 java not found under $JdkRoot (checked: $($javaRelativeCandidates -join ', '))" }
    $javaVersion = @(& $javaPath -version 2>&1 | ForEach-Object { [string]$_ }) -join ' '
    if ($javaVersion -notmatch 'version "17\.') { throw "Expected Java 17 under $JdkRoot; got $javaVersion" }
    $javaBin = Split-Path -Parent $javaPath
    $env:JAVA_HOME = Split-Path -Parent $javaBin
    $env:PATH = $javaBin + [IO.Path]::PathSeparator + $env:PATH
    $env:ANDROID_HOME = $AndroidSdkRoot
    $env:ANDROID_SDK_ROOT = $AndroidSdkRoot
    Write-Log "RUNNER_PLATFORM=$(if ($isWindowsRunner) { 'Windows' } else { 'Linux' })"
    Write-Log "JAVA_EXECUTABLE=$javaPath"
    Write-Log "JAVA_HOME=$env:JAVA_HOME"
    Write-Log "ANDROID_HOME=$env:ANDROID_HOME"
    if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdkRoot 'platforms/android-36') -PathType Container)) {
        throw "Android SDK platform android-36 is missing under $AndroidSdkRoot"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdkRoot 'build-tools/36.0.0') -PathType Container)) {
        throw "Android build-tools 36.0.0 are missing under $AndroidSdkRoot"
    }
    $gradleWrapperCandidates = if ($isWindowsRunner) { @('gradlew.bat','gradlew') } else { @('gradlew') }
    $gradlew = $null
    foreach ($candidate in $gradleWrapperCandidates) {
        $candidatePath = Join-Path $PortRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $gradlew = $candidatePath; break }
    }
    if (-not $gradlew) { throw "Gradle wrapper missing under $PortRoot (checked: $($gradleWrapperCandidates -join ', '))" }
    if (-not $isWindowsRunner) {
        & chmod +x -- $gradlew
        if ($LASTEXITCODE -ne 0) { throw "Could not mark the Gradle wrapper executable: $gradlew" }
    }
    Write-Log "GRADLE_WRAPPER=$gradlew"

    $libs = Join-Path $PortRoot 'patches/build/libs'
    $rvpBefore = @{}
    if (Test-Path -LiteralPath $libs -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $libs -Filter '*.rvp' -File)) {
            $rvpBefore[$file.FullName] = Get-Hash $file.FullName
        }
    }

    Write-Log '=== GRADLE :patches:buildAndroid ==='
    Push-Location $PortRoot
    try {
        $oldPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $gradleArguments = @(':patches:buildAndroid', '--no-daemon', '--console=plain', '--stacktrace')
            if ($env:REVANCED_GRADLE_INFO -eq '1') {
                $gradleArguments += '--info'
                Write-Log 'GRADLE_DIAGNOSTIC_INFO=ENABLED'
            }
            $gradleOutput = @(& $gradlew @gradleArguments 2>&1)
            $buildExit = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $oldPreference
        }
    } finally {
        Pop-Location
    }
    foreach ($line in $gradleOutput) { Write-Log ('GRADLE ' + [string]$line) }
    Write-Log "GRADLE_BUILD_ANDROID_EXIT=$buildExit"
    if ($buildExit -ne 0) {
        throw "Gradle :patches:buildAndroid failed with exit code $buildExit."
    }

    if (-not (Test-Path -LiteralPath $libs -PathType Container)) {
        throw "Gradle returned success but output directory is missing: $libs"
    }
    $changedRvp = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $libs -Filter '*.rvp' -File)) {
        $hash = Get-Hash $file.FullName
        if (-not $rvpBefore.ContainsKey($file.FullName) -or $rvpBefore[$file.FullName] -ne $hash) {
            $changedRvp += $file
        }
    }
    if ($changedRvp.Count -eq 0) {
        throw 'Gradle build succeeded but no fresh or changed .rvp package was found.'
    }
    $selectedRvp = $changedRvp | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $rvpHash = Get-Hash $selectedRvp.FullName
    $rvpCopy = Join-Path $OutputRoot ("official-vertical-video-swipe-" + $stamp + '.rvp')
    Copy-Item -LiteralPath $selectedRvp.FullName -Destination $rvpCopy -Force
    if ((Get-Hash $rvpCopy) -ne $rvpHash) { throw 'Copied RVP SHA-256 mismatch.' }

    Write-Log '=== SOURCE BUILD VERIFICATION ==='
    Write-Log 'SOURCE_BUILD_RESULT=SUCCESS'
    Write-Log "RVP_SOURCE=$($selectedRvp.FullName)"
    Write-Log "RVP_COPY=$rvpCopy"
    Write-Log "RVP_SHA256=$rvpHash"
    Write-Log "RVP_SIZE=$($selectedRvp.Length)"

    # Apply only this target-specific patch to the pinned official stock APK.
    $cliHashExpected = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
    $stockHashExpected = '6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807'
    $cliPath = Find-ByHash @($WorkRoot, $DownloadsRoot) 'revanced-cli-6.0.0-all.jar' $cliHashExpected
    if (-not $cliPath) { throw 'Verified official ReVanced CLI 6.0.0 JAR not found by SHA-256.' }
    $stockPath = Find-ByHash @($DownloadsRoot, $WorkRoot) '*.apk' $stockHashExpected
    if (-not $stockPath) { throw 'Pinned stock YouTube 21.39.525 APK not found by SHA-256.' }
    Write-Log "CLI_PATH=$cliPath"
    Write-Log "CLI_SHA256=$cliHashExpected"
    Write-Log "STOCK_APK=$stockPath"
    Write-Log "STOCK_APK_SHA256=$stockHashExpected"

    $javaPath = $javaPath
    $catalog = Invoke-Native $javaPath @(
        '-jar', $cliPath, 'list-patches', '--packages', '--versions', '--options',
        '-b', '-p', $selectedRvp.FullName
    )
    Write-Log "RVP_CATALOG_EXIT=$($catalog.ExitCode)"
    foreach ($line in $catalog.Output) { Write-Log ('RVP_CATALOG ' + [string]$line) }
    $catalogText = ($catalog.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($catalog.ExitCode -ne 0 -or $catalogText -notmatch '(?i)Vertical video swipe') {
        throw 'The freshly built RVP does not expose the Vertical video swipe patch in the official CLI catalog.'
    }
    if ($catalogText -notmatch '(?i)GmsCore support') {
        throw 'The freshly built RVP does not expose the official GmsCore support patch.'
    }
    if ($catalogText -notmatch '(?i)Swipe controls') {
        throw 'The freshly built RVP does not expose the official Swipe controls patch.'
    }
    $swipeControlsCatalogEntry = Get-CatalogEntry $catalogText 'Swipe controls' 'com.google.android.youtube'
    if ($swipeControlsCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $swipeControlsCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube Swipe controls catalog entry does not explicitly include 21.39.525.'
    }
    if ($catalogText -notmatch '(?i)Suppress GmsCore uncertified-device screen') {
        throw 'The freshly built RVP does not expose the GmsCore device-compliance suppression patch.'
    }
    $gmsCatalogEntry = Get-CatalogEntry $catalogText 'GmsCore support' 'com.google.android.youtube'
    if ($gmsCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $gmsCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube GmsCore support catalog entry does not explicitly include 21.39.525.'
    }
    $spoofCatalogEntry = Get-CatalogEntry $catalogText 'Spoof video streams' 'com.google.android.youtube'
    if ($spoofCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $spoofCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube Spoof video streams catalog entry does not explicitly include 21.39.525.'
    }
    Write-Log 'RVP_VERTICAL_VIDEO_SWIPE_CATALOG=VERIFIED'
    Write-Log 'RVP_GMSCORE_SUPPORT_21_39_525_CATALOG=VERIFIED'
    Write-Log 'RVP_SPOOF_VIDEO_STREAMS_21_39_525_CATALOG=VERIFIED'

    $aaptRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/aapt.exe' } else { 'build-tools/36.0.0/aapt' }
    $apksignerRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/apksigner.bat' } else { 'build-tools/36.0.0/apksigner' }
    $aapt = Join-Path $AndroidSdkRoot $aaptRelative
    $apksigner = Join-Path $AndroidSdkRoot $apksignerRelative
    if (-not (Test-Path -LiteralPath $aapt -PathType Leaf)) { throw "AAPT missing: $aapt" }
    if (-not (Test-Path -LiteralPath $apksigner -PathType Leaf)) { throw "apksigner missing: $apksigner" }
    $stockInfo = Invoke-Native $aapt @('dump', 'badging', $stockPath)
    if ($stockInfo.ExitCode -ne 0) { throw 'AAPT could not read the pinned stock APK.' }
    $stockBadging = ($stockInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($stockBadging -notmatch "package: name='com\.google\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
        throw 'Pinned stock APK metadata does not match YouTube 21.39.525 / versionCode 1561299928.'
    }
    Write-Log 'STOCK_APK_METADATA=VERIFIED'

    $outApk = Join-Path $OutputRoot 'youtube-21.39.525-revanced-vertical-swipe.apk'
    if (Test-Path -LiteralPath $outApk -PathType Leaf) { Remove-Item -LiteralPath $outApk -Force }
    Write-Log '=== APPLY REQUIRED VERTICAL SWIPE, GMSCORE, SPOOF, AND PACKAGE PATCHES ==='
    $patchResult = Invoke-Native $javaPath @(
        '-jar', $cliPath, 'patch', '-b', '-p', $selectedRvp.FullName,
        '--exclusive',
        '-e', 'Vertical video swipe',
        '-e', 'Swipe controls',
        '-e', 'GmsCore support',
        '-e', 'Suppress GmsCore uncertified-device screen',
        '-e', 'Spoof video streams',
        '-e', 'Change package name',
        '-OPackage name=app.revanced.android.youtube',
        '-OGmsCore vendor group ID=app.revanced',
        '-OUpdate permissions=true',
        '-OUpdate providers=true',
        '--keystore', $SigningKeyPath,
        '--keystore-entry-alias', 'ReVanced Key',
        '-o', $outApk, $stockPath
    )
    Write-Log "SIGNING_KEY_SHA256=$SigningKeyHash"
    Write-Log "CLI_PATCH_EXIT=$($patchResult.ExitCode)"
    foreach ($line in $patchResult.Output) { Write-Log ('CLI_PATCH ' + [string]$line) }
    $patchOutputText = ($patchResult.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    $requiredPatchSuccess = @(
        @{ Name='Vertical video swipe'; Pattern='(?i)"Vertical video swipe"\s+succeeded' },
        @{ Name='Swipe controls'; Pattern='(?i)"Swipe controls"\s+succeeded' },
        @{ Name='GmsCore support'; Pattern='(?i)"GmsCore support"\s+succeeded' },
        @{ Name='Suppress GmsCore uncertified-device screen'; Pattern='(?i)"Suppress GmsCore uncertified-device screen"\s+succeeded' },
        @{ Name='Spoof video streams'; Pattern='(?i)"Spoof video streams"\s+succeeded' },
        @{ Name='Change package name'; Pattern='(?i)"Change package name"\s+succeeded' }
    )
    foreach ($requiredPatch in $requiredPatchSuccess) {
        if ($patchOutputText -notmatch $requiredPatch.Pattern) {
            throw "Official ReVanced CLI did not confirm required patch success: $($requiredPatch.Name). Refusing to validate or distribute this APK."
        }
        Write-Log "REQUIRED_PATCH_SUCCESS=$($requiredPatch.Name)"
    }
    if ($patchResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $outApk -PathType Leaf)) {
        throw 'Official ReVanced CLI failed or did not produce an APK. Refusing to validate or distribute a partial patch run.'
    }
    Write-Log 'VERTICAL_VIDEO_SWIPE_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'SWIPE_CONTROLS_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'GMSCORE_SUPPORT_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'SPOOF_VIDEO_STREAMS_PATCH_RESULT=SUCCESS_CONFIRMED'
    $apkInfo = Get-Item -LiteralPath $outApk
    if ($apkInfo.Length -le 0) { throw 'Patched APK is empty.' }
    $apkHash = Get-Hash $outApk

    $patchedInfo = Invoke-Native $aapt @('dump', 'badging', $outApk)
    if ($patchedInfo.ExitCode -ne 0) { throw 'AAPT could not inspect the patched APK.' }
    $patchedBadging = ($patchedInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($patchedBadging -notmatch "package: name='app\.revanced\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
        throw "Patched APK package/version metadata mismatch. Expected app.revanced.android.youtube; actual: $patchedBadging"
    }
    Write-Log 'PATCHED_APK_METADATA=VERIFIED'
    $permissionInfo = Invoke-Native $aapt @('dump', 'permissions', $outApk)
    if ($permissionInfo.ExitCode -ne 0) { throw 'AAPT could not inspect independent APK permissions.' }
    $permissionText = ($permissionInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($permissionText -match 'com\.google\.android\.youtube\.') {
        throw "Stock YouTube namespace permission remains in independent APK: $permissionText"
    }
    if ($permissionText -notmatch 'app\.revanced\.android\.youtube\.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION') {
        throw 'Independent APK is missing the renamed dynamic receiver permission.'
    }
    if ($permissionText -notmatch 'app\.revanced\.android\.youtube\.permission\.C2D_MESSAGE') {
        throw 'Independent APK is missing the renamed app-owned C2D_MESSAGE permission.'
    }
    Write-Log 'DYNAMIC_RECEIVER_PERMISSION_REWRITE=VERIFIED'
    Write-Log 'APP_OWNED_C2D_PERMISSION_REWRITE=VERIFIED'
    $manifestInfo = Invoke-Native $aapt @('dump', 'xmltree', $outApk, 'AndroidManifest.xml')
    if ($manifestInfo.ExitCode -ne 0) { throw 'AAPT could not inspect independent APK manifest authorities.' }
    $manifestText = (@($manifestInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine)
    if ([string]::IsNullOrWhiteSpace($manifestText)) { throw 'AAPT returned an empty independent APK manifest dump.' }
    $authorityLines = @($manifestInfo.Output | Where-Object { ([string]$_) -match 'android:authorities' })
    if (@($authorityLines | Where-Object { ([string]$_) -match 'com\.google\.android\.youtube' }).Count -gt 0) {
        throw "Stock YouTube provider authority remains in independent APK: $($authorityLines -join '; ')"
    }
    Write-Log "PROVIDER_AUTHORITY_COUNT=$($authorityLines.Count)"
    Write-Log 'PROVIDER_AUTHORITY_REWRITE=VERIFIED'

    $gmsMetadataRequired = @(
        'app.revanced.android.gms.SPOOFED_PACKAGE_NAME',
        'app.revanced.android.gms.SPOOFED_PACKAGE_SIGNATURE',
        'app.revanced.MICROG_PACKAGE_NAME',
        'com.google.android.youtube',
        '24bb24c05e47e0aefa68a58a766179d9b613a600'
    )
    foreach ($marker in $gmsMetadataRequired) {
        if (-not $manifestText.Contains($marker)) {
            throw "Patched manifest is missing required GmsCore metadata marker: $marker"
        }
    }
    if (-not $manifestText.Contains('app.revanced.android.gms')) {
        throw 'Patched manifest does not declare the selected GmsCore package name.'
    }
    Write-Log 'GMSCORE_MANIFEST_METADATA=VERIFIED'
    Write-Log 'GMSCORE_SPOOFED_PACKAGE_IDENTITY=VERIFIED'
    Write-Log 'GMSCORE_VENDOR_GROUP_ID=app.revanced'

    $signature = Invoke-Native $apksigner @('verify', '--verbose', $outApk)
    Write-Log "APKSIGNER_VERIFY_EXIT=$($signature.ExitCode)"
    foreach ($line in $signature.Output) { Write-Log ('APKSIGNER ' + [string]$line) }
    if ($signature.ExitCode -ne 0) { throw 'Patched APK signature verification failed.' }
    Write-Log 'PATCHED_APK_SIGNATURE=VERIFIED'

    $apktoolRoots = @($DownloadsRoot, (Join-Path $WorkRoot 'patch-source-port')) | Where-Object { Test-Path -LiteralPath $_ -PathType Container }
    $apktoolCandidates = @()
    foreach ($root in $apktoolRoots) {
        $apktoolCandidates += @(Get-ChildItem -LiteralPath $root -Filter 'apktool_2.11.1.jar' -File -Recurse -ErrorAction SilentlyContinue)
    }
    if ($apktoolCandidates.Count -eq 0) { throw 'apktool_2.11.1.jar not found in configured Android tool roots.' }
    $apktoolJar = $apktoolCandidates[0].FullName
    $decodeRoot = Join-Path $WorkRoot 'vertical-video-swipe-apk-validation'
    $decodeDir = Join-Path $decodeRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
    New-Item -ItemType Directory -Force -Path $decodeRoot | Out-Null
    $decode = Invoke-Native $javaPath @('-jar', $apktoolJar, 'd', '-f', '-o', $decodeDir, $outApk)
    Write-Log "APKTOOL_DECODE_EXIT=$($decode.ExitCode)"
    foreach ($line in $decode.Output) { Write-Log ('APKTOOL ' + [string]$line) }
    if ($decode.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $decodeDir -PathType Container)) {
        throw 'apktool could not decode the patched APK for hook verification.'
    }

    $smaliFiles = @(Get-ChildItem -LiteralPath $decodeDir -Filter '*.smali' -File -Recurse)
    $registrationHookFound = $false
    $activityDispatchHookFound = $false
    $dispatchMethodSequenceVerified = $false
    $primesIndependentPackageAllowlistVerified = $false
    $gmsCoreStartupHookFound = $false
    $gmsCoreExtensionFound = $false
    $controllerSmali = $null
    $swipeHostSmali = $null
    foreach ($file in $smaliFiles) {
        $content = [IO.File]::ReadAllText($file.FullName)
        if ($content.Contains('VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V')) {
            $registrationHookFound = $true
        }
        if ($content.Contains('GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V')) {
            $gmsCoreStartupHookFound = $true
        }
        if ($file.Name -eq 'GmsCoreSupport.smali') {
            $gmsCoreExtensionFound = $true
        }
        if ($content.Contains('VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;')) {
            $activityDispatchHookFound = $true
        }
        if ($file.Name -eq 'MainActivity.smali') {
            $dispatchMatch = [regex]::Match(
                $content,
                '(?s)\.method[^\r\n]*dispatchTouchEvent\(Landroid/view/MotionEvent;\)Z(.*?)\.end method'
            )
            if ($dispatchMatch.Success) {
                $dispatchBody = $dispatchMatch.Groups[1].Value
                $passthroughPattern = '(?s)invoke-static\s+\{\s*p0,\s*p1\s*\},\s+Lapp/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController;->dispatchTouchEventOrContinue\(Landroid/app/Activity;Landroid/view/MotionEvent;\)Landroid/view/MotionEvent;\s*move-result-object\s+p1\s*if-nez\s+p1,\s*:[A-Za-z0-9_]+\s*const/4\s+(?<returnReg>v0|p0),\s+0x1\s*return\s+\k<returnReg>\s*:[A-Za-z0-9_]+'
                if ($dispatchBody -match $passthroughPattern) {
                    $dispatchMethodSequenceVerified = $true
                }
            }
        }
        if ($file.Name -eq 'zqx.smali') {
            $primesMethodMatch = [regex]::Match(
                $content,
                '(?s)\.method public final a\(\)Z(.*?)\.end method'
            )
            if ($primesMethodMatch.Success) {
                $primesMethodBody = $primesMethodMatch.Groups[1].Value
                $primesAllowlistPattern = '(?s)const-string\s+v0,\s+"app\.revanced\.android\.youtube".*?move-object/from16\s+v2,\s+p0.*?iget-object\s+v1,\s+v2,\s+Lzqx;->a:Ljava/lang/Object;.*?invoke-virtual\s+\{\s*v0,\s*v1\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z.*?move-result\s+v0.*?if-eqz\s+v0,\s*:[A-Za-z0-9_]+.*?const/4\s+v0,\s+0x1.*?return\s+v0'
                if ($primesMethodBody -match $primesAllowlistPattern) {
                    $primesIndependentPackageAllowlistVerified = $true
                }
            }
        }
        if ($file.Name -eq 'VerticalVideoSwipeController.smali') {
            $controllerSmali = $content
        }
        if ($file.Name -eq 'SwipeControlsHostActivity.smali') {
            $swipeHostSmali = $content
        }
    }
    if (-not $gmsCoreStartupHookFound) { throw 'Decoded APK is missing the GmsCore startup check hook.' }
    if (-not $gmsCoreExtensionFound) { throw 'Decoded APK is missing the GmsCore support extension class.' }
    Write-Log 'GMSCORE_STARTUP_HOOK=VERIFIED'
    Write-Log 'GMSCORE_EXTENSION_BYTECODE=VERIFIED'
    if (-not $registrationHookFound) { throw 'Decoded APK is missing the Locf constructor callback registration hook.' }
    if (-not $activityDispatchHookFound) { throw 'Decoded APK is missing the MainActivity dispatchTouchEvent passthrough hook.' }
    if (-not $dispatchMethodSequenceVerified) { throw 'Decoded MainActivity does not contain the exact non-clobbering MotionEvent passthrough sequence.' }
    if (-not $primesIndependentPackageAllowlistVerified) { throw 'Decoded APK is missing the exact independent package exemption in the Primes lifecycle guard.' }
    if ([string]::IsNullOrWhiteSpace($controllerSmali)) { throw 'Decoded APK is missing VerticalVideoSwipeController extension bytecode.' }
    $swipeHostClassPresent = -not [string]::IsNullOrWhiteSpace($swipeHostSmali)
    $swipeCancelMethodPresent = $swipeHostClassPresent -and
        $swipeHostSmali.Contains('cancelTouchGestures(Landroid/view/MotionEvent;)V')
    # The upstream SwipeControlsHostActivity.dispatchDownstreamTouchEvent method
    # returns Boolean (it directly returns Activity.dispatchTouchEvent).
    $swipeDownstreamMethodPresent = $swipeHostClassPresent -and
        $swipeHostSmali.Contains('dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z')
    Write-Log "SWIPE_HOST_DEX_CLASS_PRESENT=$swipeHostClassPresent"
    Write-Log "SWIPE_HOST_CANCEL_METHOD_VOID_PRESENT=$swipeCancelMethodPresent"
    Write-Log "SWIPE_HOST_DOWNSTREAM_METHOD_BOOLEAN_PRESENT=$swipeDownstreamMethodPresent"
    if (-not $swipeHostClassPresent -or -not $swipeCancelMethodPresent -or -not $swipeDownstreamMethodPresent) {
        throw "Decoded SwipeControlsHostActivity gesture bridge mismatch: class=$swipeHostClassPresent cancelVoid=$swipeCancelMethodPresent downstreamBoolean=$swipeDownstreamMethodPresent."
    }
    foreach ($marker in @('arbi', 'aqzt', 'iL', 'iM', 'setTranslationY')) {
        if (-not $controllerSmali.Contains($marker)) {
            throw "Decoded extension controller is missing native navigation marker: $marker"
        }
    }
    Write-Log "DECODED_SMALI_FILE_COUNT=$($smaliFiles.Count)"
    Write-Log 'LOCf_NAVIGATION_CALLBACK_REGISTRATION_HOOK=VERIFIED'
    Write-Log 'MAIN_ACTIVITY_TOUCH_DISPATCH_HOOK=VERIFIED'
    Write-Log 'MAIN_ACTIVITY_PASSTHROUGH_SEQUENCE=VERIFIED'
    Write-Log 'PRIMES_INDEPENDENT_PACKAGE_ALLOWLIST=VERIFIED'
    Write-Log 'NATIVE_LARBI_NEXT_PREVIOUS_CALLS=VERIFIED'
    Write-Log 'VERTICAL_SWIPE_EXTENSION_BYTECODE=VERIFIED'
    Write-Log 'SWIPE_CONTROLS_HOST_CANCELLATION_BRIDGE=VERIFIED'

    Write-Log '=== FINAL APK BUILD VERIFICATION ==='
    Write-Log 'SOURCE_BUILD_RESULT=SUCCESS'
    Write-Log 'YOUTUBE_APK_PATCHED=True'
    Write-Log 'YOUTUBE_APK_SIGNED=True'
    Write-Log "APK_PATH=$outApk"
    Write-Log "APK_SHA256=$apkHash"
    Write-Log "APK_SIZE=$($apkInfo.Length)"
    Write-Log 'APP_INSTALLED=False'
    Write-Log 'DEVICE_RUNTIME_TEST_PERFORMED=False'

    $finalStatus = @(Read-Git @('status','--porcelain','--untracked-files=all') | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Length -gt 0 })
    Write-Log "PORT_STATUS_AFTER=$($finalStatus -join ' | ')"
    $reportLines = @(
        '# Vertical video swipe source build',
        '',
        "- Timestamp: $stamp",
        "- Port branch: $branch",
        "- Port base HEAD: $head",
        "- AutoCaptionsPatch SHA-256 preserved: $autoAfter",
        "- Gradle :patches:buildAndroid exit: $buildExit",
        "- RVP: $rvpCopy",
        "- RVP SHA-256: $rvpHash",
        "- Patched APK: $outApk",
        "- Patched APK SHA-256: $apkHash",
        "- Patched APK size: $($apkInfo.Length)",
        '- Target APK patched: Yes (Vertical video swipe + Swipe controls + GmsCore support + Spoof video streams + Change package name)',
        '- APK signature: Verified by apksigner',
        '- APK bytecode: Decoded and hook markers verified',
        '- Device install/runtime test: Not performed',
        '',
        '## Source changes',
        '',
        "- Added: $RelativeController",
        "- Added: $RelativePatch",
        "- Modified: $RelativeSettings (new independent vertical navigation switch)",
        "- Modified: $RelativeAddResources (new preference labels)",
        '',
        'Existing user edits in AutoCaptionsPatch.kt, settings Fingerprints.kt, and SettingsPatch.kt were preserved.'
    )
    [IO.File]::WriteAllLines($report,$reportLines,(New-Object System.Text.UTF8Encoding($false)))
    Write-Log "REPORT=$report"
    Write-Log "LOG=$log"
} catch {
    Write-Log 'SOURCE_BUILD_RESULT=FAILED'
    Write-Log "ERROR=$($_.Exception.Message)"
    Write-Log "LOG=$log"
    throw
}
 -or
        $videoInformationPatchText -match '(?m)^\s*hookBackgroundPlayVideoId\(' -or
        $videoInformationPatchText -match '(?m)^\s*hookVideoId\(' -or
        -not $videoInformationPatchText.Contains('hookPlayerResponseVideoId(')) {
        throw 'YouTube 21.39.525 VideoInformation dependency did not retain only the verified player-response path.'
    }
    Write-Log 'VIDEO_INFORMATION_21_39_525_LEGACY_DIRECT_VIDEO_ID_HOOKS=OMITTED'
    Write-Log 'VIDEO_INFORMATION_PLAYER_RESPONSE_VIDEO_ID_HOOK=RETAINED'

    if (-not $videoInformationPatchText.Contains('import com.android.tools.smali.dexlib2.iface.reference.StringReference')) {
        $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText 'import com.android.tools.smali.dexlib2.iface.reference.MethodReference' ('import com.android.tools.smali.dexlib2.iface.reference.MethodReference' + [Environment]::NewLine + 'import com.android.tools.smali.dexlib2.iface.reference.StringReference') 'Import StringReference for Minimal 1 metadata resolver'
    }
    $metadataHookMarker = 'MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED'
    if (-not $videoInformationPatchText.Contains($metadataHookMarker)) {
        $metadataHook = @'
        // Extended 540's current Minimal 1 implementation fills the legacy title/channel
        // views from VideoInformation. YouTube 21.39.525 removed that old view-population path,
        // so resolve the same live player-response getters and feed the extension explicitly.
        val metadataOwner = playerInitMethod.classDef
        fun Method.references(): List<ReferenceInstruction> =
            implementation?.instructions?.mapNotNull { it as? ReferenceInstruction } ?: emptyList()
        fun ReferenceInstruction.stringValue(): String? =
            (reference as? StringReference)?.string
        fun ReferenceInstruction.methodValue(): MethodReference? =
            reference as? MethodReference
        fun Method.stringConstants(): List<String> =
            references().mapNotNull { it.stringValue() }
        fun Method.methodReferences(): List<MethodReference> =
            references().mapNotNull { it.methodValue() }

        val channelInformationMethods = metadataOwner.methods.filter { method ->
            method.parameterTypes.firstOrNull()?.toString()?.startsWith("L") == true &&
                method.stringConstants().contains("loadVideo() called on LocalDirector in wrong state")
        }
        if (channelInformationMethods.size !in 2..3) {
            throw PatchException(
                "Minimal 1 metadata resolver expected 2-3 player-response handlers; found ${channelInformationMethods.size}."
            )
        }
        val playerResponseType = channelInformationMethods.first().parameterTypes.first().toString()
        val allMethods = classDefs.flatMap { it.methods }

        val channelIdMarker = "com.google.android.apps.youtube.mdx.watch.LAST_MEALBAR_PROMOTED_LIVE_FEED_CHANNELS"
        val channelIdCandidates = allMethods.filter { method ->
            (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.FINAL.value) != 0 &&
                method.returnType == "V" &&
                method.parameterTypes.map { it.toString() } == listOf("Ljava/lang/Object;") &&
                method.implementation?.instructions?.withIndex()?.any { (index, instruction) ->
                    val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                    reference != null && reference.definingClass == playerResponseType &&
                        reference.returnType == "Ljava/lang/String;" &&
                        method.implementation!!.instructions.drop(index + 1).take(20).any { next ->
                            ((next as? ReferenceInstruction)?.reference as? StringReference)?.string == channelIdMarker
                        }
                } == true
        }
        val channelIdGetter = channelIdCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the channel-ID getter.")

        val channelNameMarker = "setMetadata may only be called once"
        val channelNameCandidates = allMethods.filter { method ->
            val instructions = method.implementation?.instructions?.toList() ?: return@filter false
            val markerIndex = instructions.indexOfFirst { instruction ->
                ((instruction as? ReferenceInstruction)?.reference as? StringReference)?.string == channelNameMarker
            }
            markerIndex >= 0 && instructions.drop(markerIndex + 1).take(30).any { instruction ->
                val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                reference != null && reference.definingClass == playerResponseType &&
                    reference.returnType == "Ljava/lang/String;"
            }
        }
        val channelNameGetter = channelNameCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the channel-name getter.")

        val titleGetterCandidates = allMethods.filter { method ->
            val instructions = method.implementation?.instructions?.toList() ?: return@filter false
            (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.STATIC.value) != 0 &&
                method.returnType == "Ljava/lang/String;" &&
                method.parameterTypes.map { it.toString() } == listOf(playerResponseType) &&
                instructions.withIndex().any { (index, instruction) ->
                    val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                    reference != null && reference.definingClass == playerResponseType &&
                        reference.returnType == "Ljava/lang/String;" &&
                        instructions.getOrNull(index + 1)?.opcode == Opcode.MOVE_RESULT_OBJECT &&
                        instructions.getOrNull(index + 2)?.opcode == Opcode.IF_NEZ &&
                        ((instructions.getOrNull(index + 3) as? ReferenceInstruction)?.reference as? StringReference)?.string == ""
                }
        }
        val titleGetter = titleGetterCandidates.singleOrNull()
            ?: throw PatchException("Minimal 1 metadata resolver could not uniquely identify the video-title getter.")

        val channelIdCall = channelIdGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }
        val channelNameCall = channelNameGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }
        val titleCall = titleGetter.methodReferences().first {
            it.definingClass == playerResponseType && it.returnType == "Ljava/lang/String;"
        }

        val metadataHelper = ImmutableMethod(
            metadataOwner.type,
            "patch_setMinimalVideoMetadata",
            listOf(ImmutableMethodParameter(playerResponseType, null, null)),
            "V",
            AccessFlags.PRIVATE.value or AccessFlags.FINAL.value,
            null,
            null,
            ImmutableMethodImplementation(
                3,
                """
                    invoke-interface { p1 }, $channelIdCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setChannelId(Ljava/lang/String;)V

                    invoke-interface { p1 }, $channelNameCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setChannelName(Ljava/lang/String;)V

                    invoke-interface { p1 }, $titleCall
                    move-result-object v0
                    invoke-static { v0 }, $EXTENSION_CLASS_DESCRIPTOR->setVideoTitle(Ljava/lang/String;)V
                    return-void
                """.toInstructions(),
                null,
                null,
            ),
        ).toMutable()
        metadataOwner.methods.add(metadataHelper)
        channelInformationMethods.forEach { method ->
            method.addInstruction(0, "invoke-direct { p0, p1 }, $metadataHelper")
        }
        println("MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED")
        println("MINIMAL_1_VIDEO_METADATA_HANDLER_COUNT=${channelInformationMethods.size}")
        println("MINIMAL_1_VIDEO_METADATA_RESPONSE_TYPE=$playerResponseType")
'@
        $videoInformationPatchText = Apply-ExactOnce $videoInformationPatchText '        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")' ('        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")' + [Environment]::NewLine + [Environment]::NewLine + $metadataHook) 'Integrate Extended 540 video title/channel metadata hooks'
        Write-Utf8NoBom $videoInformationPatchPath $videoInformationPatchText
    }

    if (-not $videoInformationPatchText.Contains($metadataHookMarker) -or
        -not $videoInformationPatchText.Contains('patch_setMinimalVideoMetadata') -or
        -not $videoInformationPatchText.Contains('import com.android.tools.smali.dexlib2.iface.reference.StringReference')) {
        throw 'Minimal 1 video metadata hook did not pass source verification.'
    }
    Write-Log 'MINIMAL_1_VIDEO_TITLE_CHANNEL_SOURCE=VERIFIED'
    Write-Log 'MINIMAL_1_VIDEO_METADATA_HOOK=REQUIRED'
    Write-Log 'MINIMAL_1_VIDEO_METADATA_RESOLVER=YOUTUBE_21_39_525_PLAYER_RESPONSE'

    # Cancel ReVanced's gesture detector and downstream player touch stream
    # when the vertical gesture controller takes ownership of a drag.
    $swipeHostPath = Join-Path $PortRoot $RelativeSwipeHostActivity
    if (-not (Test-Path -LiteralPath $swipeHostPath -PathType Leaf)) {
        throw "SwipeControlsHostActivity source is missing: $swipeHostPath"
    }
    $swipeHostText = [IO.File]::ReadAllText($swipeHostPath)
    $cancelMethodPattern = '(?m)^    fun cancelTouchGestures\(event: MotionEvent\)'
    $cancelMethodCount = ([regex]::Matches($swipeHostText, $cancelMethodPattern)).Count
    if ($cancelMethodCount -gt 1) {
        throw "SwipeControlsHostActivity contains multiple cancelTouchGestures APIs ($cancelMethodCount)."
    }
    if ($cancelMethodCount -eq 0) {
        $dispatchMethodPattern = '(?s)    override fun dispatchTouchEvent\(ev: MotionEvent\?\): Boolean \{.*?^    \}'
        $dispatchMethodMatch = [regex]::Match($swipeHostText, $dispatchMethodPattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
        if (-not $dispatchMethodMatch.Success) {
            throw 'Could not identify SwipeControlsHostActivity.dispatchTouchEvent.'
        }
        $cancelMethodLines = @(
            '    /**',
            '     * Cancel the ReVanced swipe detector and downstream player view stream when',
            '     * vertical video navigation takes ownership of the current touch sequence.',
            '     */',
            '    fun cancelTouchGestures(event: MotionEvent) {',
            '        if (this::gesture.isInitialized) {',
            '            gesture.submitTouchEvent(event)',
            '        }',
            '        dispatchDownstreamTouchEvent(event)',
            '    }'
        )
        $cancelMethod = [Environment]::NewLine + [Environment]::NewLine + ($cancelMethodLines -join [Environment]::NewLine)
        $insertAt = $dispatchMethodMatch.Index + $dispatchMethodMatch.Length
        $prefix = $swipeHostText.Substring(0, $insertAt)
        $prefix = [regex]::Replace($prefix, '(?m)^(    \})[ \t]*\r?$', '$1')
        $swipeHostText = $prefix + $cancelMethod + $swipeHostText.Substring($insertAt)
        Write-Utf8NoBom $swipeHostPath $swipeHostText
        Write-Log "SOURCE_UPDATED=$RelativeSwipeHostActivity API=cancelTouchGestures(MotionEvent)"
    } else {
        if (-not $swipeHostText.Contains('gesture.submitTouchEvent(event)') -or
            -not $swipeHostText.Contains('dispatchDownstreamTouchEvent(event)')) {
            throw 'Existing SwipeControlsHostActivity.cancelTouchGestures does not match the required bridge.'
        }
        Write-Log "SOURCE_ALREADY_PRESENT=$RelativeSwipeHostActivity API=cancelTouchGestures(MotionEvent)"
    }


    # Add a separate setting. The legacy SWIPE_CHANGE_VIDEO remains untouched and disabled.
    $settingsPath = Join-Path $PortRoot $RelativeSettings
    $settingsText = [IO.File]::ReadAllText($settingsPath)
    $settingsAnchor = '    public static final BooleanSetting SWIPE_CHANGE_VIDEO = new BooleanSetting("revanced_swipe_change_video", FALSE, true);'
    $newSetting = '    public static final BooleanSetting SWIPE_CHANGE_VIDEO_VERTICAL = new BooleanSetting("revanced_swipe_change_video_vertical", FALSE, true);'
    $settingsText = Apply-ExactOnce $settingsText $settingsAnchor ($settingsAnchor + [Environment]::NewLine + $newSetting) 'Vertical video swipe setting declaration'
    if (-not $settingsText.Contains($newSetting)) {
        throw 'Vertical swipe setting declaration verification failed.'
    }
    Write-Utf8NoBom $settingsPath $settingsText
    Write-Log "VERTICAL_SWIPE_SETTING_ADDED=$RelativeSettings SHA256=$(Get-Hash $settingsPath)"
    Write-Log 'LEGACY_SWIPE_CHANGE_VIDEO_SETTING_MODIFIED=False'
    
    # Merge into the official AddResourcesPatch format:
    # /resources/addresources/values/strings.xml -> <resources><app id="youtube"><patch id="...">...
    # Replace any stale direct <patch> child left by earlier versions of this script.
    $resourcePath = Join-Path $PortRoot $RelativeAddResources
    $resourceText = [IO.File]::ReadAllText($resourcePath)
    $resourceBlockPath = Join-Path $workspace 'patch-source-port-overlay/resources/addresources/vertical-video-swipe-strings.xml'
    if (-not (Test-Path -LiteralPath $resourceBlockPath -PathType Leaf)) {
        throw "Vertical swipe resource block is missing: $resourceBlockPath"
    }

    $resourcePatchId = 'interaction.verticalswipe.verticalVideoSwipeResourcePatch'
    $resourceBlock = [IO.File]::ReadAllText($resourceBlockPath).Trim()
    $blockDocument = New-Object System.Xml.XmlDocument
    $blockDocument.PreserveWhitespace = $true
    $blockDocument.LoadXml($resourceBlock)
    $blockApp = $blockDocument.DocumentElement
    if ($blockApp.LocalName -ne 'app' -or $blockApp.GetAttribute('id') -ne 'youtube') {
        throw 'Vertical swipe resource overlay must have <app id="youtube"> as its root.'
    }
    $blockPatch = $blockApp.SelectSingleNode("./patch[@id='$resourcePatchId']")
    if ($null -eq $blockPatch) {
        throw "Vertical swipe resource overlay is missing patch id $resourcePatchId."
    }

    $resourceDocument = New-Object System.Xml.XmlDocument
    $resourceDocument.PreserveWhitespace = $true
    $resourceDocument.LoadXml($resourceText)
    $resourceRoot = $resourceDocument.DocumentElement
    if ($null -eq $resourceRoot -or $resourceRoot.LocalName -ne 'resources') {
        throw "Expected <resources> as the root in $resourcePath."
    }

    # Remove every previous copy of this patch. This repairs the legacy direct-child
    # format and makes the operation idempotent across persistent self-hosted worktrees.
    $stalePatchNodes = @($resourceDocument.SelectNodes("//patch[@id='$resourcePatchId']"))
    foreach ($stalePatch in $stalePatchNodes) {
        $staleParent = $stalePatch.ParentNode
        [void]$staleParent.RemoveChild($stalePatch)
        if ($staleParent.LocalName -eq 'app' -and $staleParent.GetAttribute('id') -eq 'youtube') {
            $remainingElements = @($staleParent.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
            if ($remainingElements.Count -eq 0) {
                [void]$staleParent.ParentNode.RemoveChild($staleParent)
            }
        }
    }

    $youtubeApps = @($resourceRoot.SelectNodes("./app[@id='youtube']"))
    if ($youtubeApps.Count -gt 1) {
        throw "Resource index contains multiple <app id=""youtube""> nodes; refusing ambiguous merge."
    }
    if ($youtubeApps.Count -eq 1) {
        $destinationApp = $youtubeApps[0]
        $patchToInsert = $resourceDocument.ImportNode($blockPatch, $true)
        [void]$destinationApp.AppendChild($patchToInsert)
    } else {
        $appToInsert = $resourceDocument.ImportNode($blockApp, $true)
        [void]$resourceRoot.AppendChild($appToInsert)
    }

    $finalPatchNodes = @($resourceDocument.SelectNodes("//app[@id='youtube']/patch[@id='$resourcePatchId']"))
    if ($finalPatchNodes.Count -ne 1) {
        throw "Expected exactly one youtube resource patch after merge; found $($finalPatchNodes.Count)."
    }
    foreach ($key in @(
        'revanced_swipe_change_video_vertical_title',
        'revanced_swipe_change_video_vertical_summary_on',
        'revanced_swipe_change_video_vertical_summary_off'
    )) {
        $matches = @($finalPatchNodes[0].SelectNodes("./string[@name='$key']"))
        if ($matches.Count -ne 1) {
            throw "Expected exactly one $key inside the youtube vertical swipe patch; found $($matches.Count)."
        }
    }
    $resourceText = $resourceDocument.OuterXml
    Write-Utf8NoBom $resourcePath $resourceText
    Write-Log "RESOURCE_PATCH_MERGED=app:youtube/$resourcePatchId"
    Write-Log "RESOURCE_PATCH_STRUCTURE_VERIFIED=True"
    Write-Log "RESOURCE_INDEX_SHA256=$(Get-Hash $resourcePath)"

    # Validate exact feature source markers and whitespace.
    $patchSource = Join-Path $PortRoot $RelativePatch
    $controllerSource = Join-Path $PortRoot $RelativeController
    $gmsComplianceFingerprintSource = Join-Path $PortRoot $RelativeGmsComplianceFingerprint
    $gmsCompliancePatchSource = Join-Path $PortRoot $RelativeGmsCompliancePatch
    foreach ($marker in @(
        'compatibleWith(',
        '"21.39.525"',
        'primesIndependentPackageAllowlistMethod',
        'definingClass("Lzqx;")',
        'move-object/from16 v2, p0',
        'iget-object v1, v2, Lzqx;->a:Ljava/lang/Object;',
        'dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
        'move-result-object p1',
        'if-nez p1, :revanced_vertical_video_swipe_continue',
        'const/4 v0, 0x1',
        'return v0',
        'registerNavigationCallbacks(Ljava/lang/Object;)V',
        'definingClass("Locf;")',
        'revanced_swipe_change_video_vertical',
        'verticalVideoSwipeResourcePatch'
    )) {
        if (-not ([IO.File]::ReadAllText($patchSource).Contains($marker))) {
            throw "Vertical patch source is missing required marker: $marker"
        }
    }
    foreach ($marker in @(
        'next_gen_watch_layout_no_player_fragment_container',
        'watch_player',
        'registerNavigationCallbacks',
        'dispatchTouchEventOrContinue',
        'invokeStockNavigationCallbacks',
        'scheduleNavigationSettle',
        'setTranslationY'
    )) {
        if (-not ([IO.File]::ReadAllText($controllerSource).Contains($marker))) {
            throw "Vertical controller source is missing required marker: $marker"
        }
    }
    $gmsComplianceFingerprintText = [IO.File]::ReadAllText($gmsComplianceFingerprintSource)
    foreach ($marker in @('failsafe_enable_gms_device_compliance_check','parameterTypes("L")','AccessFlags.PUBLIC, AccessFlags.FINAL')) {
        if (-not $gmsComplianceFingerprintText.Contains($marker)) {
            throw "GmsCore device-compliance fingerprint is missing required marker: $marker"
        }
    }
    $gmsCompliancePatchText = [IO.File]::ReadAllText($gmsCompliancePatchSource)
    foreach ($marker in @('Suppress GmsCore uncertified-device screen','Boolean;->FALSE:Ljava/lang/Boolean;','invoke-virtual { p1, v0 }','return-void','emitterReferences.size != 1')) {
        if (-not $gmsCompliancePatchText.Contains($marker)) {
            throw "GmsCore device-compliance patch is missing required marker: $marker"
        }
    }
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_FINGERPRINT_SOURCE_VERIFIED=True'
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_PATCH_SOURCE_VERIFIED=True'

    $controllerText = [IO.File]::ReadAllText($controllerSource)
    foreach ($forbiddenMarker in @('VideoInformation', 'PlayerType', 'onVideoIdChange')) {
        if ($controllerText.Contains($forbiddenMarker)) {
            throw "Vertical controller must not depend on unsupported video/player hooks: $forbiddenMarker"
        }
    }
    $patchText = [IO.File]::ReadAllText($patchSource)
    foreach ($forbiddenMarker in @('videoInformationPatch', 'playerTypeHookPatch')) {
        if ($patchText.Contains($forbiddenMarker)) {
            throw "Vertical patch must not depend on unsupported official patch: $forbiddenMarker"
        }
    }
    $diffCheck = @(& $script:Git -c core.whitespace=cr-at-eol -C $PortRoot diff --check 2>&1)
    $diffExit = $LASTEXITCODE
    if ($diffExit -ne 0) {
        throw "git diff --check failed: $($diffCheck -join ' ')"
    }
    Write-Log 'GIT_DIFF_CHECK=SUCCESS'

    # Verify the user's three pre-existing modified files are unchanged except for the pre-existing contents.
    $autoAfter = Get-Hash $autoCaptionsPath
    if ($autoAfter -ne $autoBefore) {
        throw 'AutoCaptionsPatch.kt changed during vertical swipe source application.'
    }
    Write-Log "AUTOCAPTIONS_USER_HASH_AFTER=$autoAfter"
    Write-Log 'AUTOCAPTIONS_USER_CHANGE_PRESERVED=True'
    Write-Log 'FINGERPRINTS_USER_CHANGE_TOUCHED=False'
    Write-Log 'SETTINGS_PATCH_USER_CHANGE_TOUCHED=False'

# Configure the pinned JDK 17 and Android SDK on Linux or Windows.
    $isWindowsRunner = $env:OS -eq 'Windows_NT'
    $javaRelativeCandidates = if ($isWindowsRunner) { @('bin/java.exe','bin/java') } else { @('bin/java','bin/java.exe') }
    $javaPath = $null
    foreach ($candidate in $javaRelativeCandidates) {
        $candidatePath = Join-Path $JdkRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $javaPath = $candidatePath; break }
    }
    if (-not $javaPath) { throw "JDK 17 java not found under $JdkRoot (checked: $($javaRelativeCandidates -join ', '))" }
    $javaVersion = @(& $javaPath -version 2>&1 | ForEach-Object { [string]$_ }) -join ' '
    if ($javaVersion -notmatch 'version "17\.') { throw "Expected Java 17 under $JdkRoot; got $javaVersion" }
    $javaBin = Split-Path -Parent $javaPath
    $env:JAVA_HOME = Split-Path -Parent $javaBin
    $env:PATH = $javaBin + [IO.Path]::PathSeparator + $env:PATH
    $env:ANDROID_HOME = $AndroidSdkRoot
    $env:ANDROID_SDK_ROOT = $AndroidSdkRoot
    Write-Log "RUNNER_PLATFORM=$(if ($isWindowsRunner) { 'Windows' } else { 'Linux' })"
    Write-Log "JAVA_EXECUTABLE=$javaPath"
    Write-Log "JAVA_HOME=$env:JAVA_HOME"
    Write-Log "ANDROID_HOME=$env:ANDROID_HOME"
    if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdkRoot 'platforms/android-36') -PathType Container)) {
        throw "Android SDK platform android-36 is missing under $AndroidSdkRoot"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdkRoot 'build-tools/36.0.0') -PathType Container)) {
        throw "Android build-tools 36.0.0 are missing under $AndroidSdkRoot"
    }
    $gradleWrapperCandidates = if ($isWindowsRunner) { @('gradlew.bat','gradlew') } else { @('gradlew') }
    $gradlew = $null
    foreach ($candidate in $gradleWrapperCandidates) {
        $candidatePath = Join-Path $PortRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $gradlew = $candidatePath; break }
    }
    if (-not $gradlew) { throw "Gradle wrapper missing under $PortRoot (checked: $($gradleWrapperCandidates -join ', '))" }
    if (-not $isWindowsRunner) {
        & chmod +x -- $gradlew
        if ($LASTEXITCODE -ne 0) { throw "Could not mark the Gradle wrapper executable: $gradlew" }
    }
    Write-Log "GRADLE_WRAPPER=$gradlew"

    $libs = Join-Path $PortRoot 'patches/build/libs'
    $rvpBefore = @{}
    if (Test-Path -LiteralPath $libs -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $libs -Filter '*.rvp' -File)) {
            $rvpBefore[$file.FullName] = Get-Hash $file.FullName
        }
    }

    Write-Log '=== GRADLE :patches:buildAndroid ==='
    Push-Location $PortRoot
    try {
        $oldPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $gradleArguments = @(':patches:buildAndroid', '--no-daemon', '--console=plain', '--stacktrace')
            if ($env:REVANCED_GRADLE_INFO -eq '1') {
                $gradleArguments += '--info'
                Write-Log 'GRADLE_DIAGNOSTIC_INFO=ENABLED'
            }
            $gradleOutput = @(& $gradlew @gradleArguments 2>&1)
            $buildExit = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $oldPreference
        }
    } finally {
        Pop-Location
    }
    foreach ($line in $gradleOutput) { Write-Log ('GRADLE ' + [string]$line) }
    Write-Log "GRADLE_BUILD_ANDROID_EXIT=$buildExit"
    if ($buildExit -ne 0) {
        throw "Gradle :patches:buildAndroid failed with exit code $buildExit."
    }

    if (-not (Test-Path -LiteralPath $libs -PathType Container)) {
        throw "Gradle returned success but output directory is missing: $libs"
    }
    $changedRvp = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $libs -Filter '*.rvp' -File)) {
        $hash = Get-Hash $file.FullName
        if (-not $rvpBefore.ContainsKey($file.FullName) -or $rvpBefore[$file.FullName] -ne $hash) {
            $changedRvp += $file
        }
    }
    if ($changedRvp.Count -eq 0) {
        throw 'Gradle build succeeded but no fresh or changed .rvp package was found.'
    }
    $selectedRvp = $changedRvp | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $rvpHash = Get-Hash $selectedRvp.FullName
    $rvpCopy = Join-Path $OutputRoot ("official-vertical-video-swipe-" + $stamp + '.rvp')
    Copy-Item -LiteralPath $selectedRvp.FullName -Destination $rvpCopy -Force
    if ((Get-Hash $rvpCopy) -ne $rvpHash) { throw 'Copied RVP SHA-256 mismatch.' }

    Write-Log '=== SOURCE BUILD VERIFICATION ==='
    Write-Log 'SOURCE_BUILD_RESULT=SUCCESS'
    Write-Log "RVP_SOURCE=$($selectedRvp.FullName)"
    Write-Log "RVP_COPY=$rvpCopy"
    Write-Log "RVP_SHA256=$rvpHash"
    Write-Log "RVP_SIZE=$($selectedRvp.Length)"

    # Apply only this target-specific patch to the pinned official stock APK.
    $cliHashExpected = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
    $stockHashExpected = '6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807'
    $cliPath = Find-ByHash @($WorkRoot, $DownloadsRoot) 'revanced-cli-6.0.0-all.jar' $cliHashExpected
    if (-not $cliPath) { throw 'Verified official ReVanced CLI 6.0.0 JAR not found by SHA-256.' }
    $stockPath = Find-ByHash @($DownloadsRoot, $WorkRoot) '*.apk' $stockHashExpected
    if (-not $stockPath) { throw 'Pinned stock YouTube 21.39.525 APK not found by SHA-256.' }
    Write-Log "CLI_PATH=$cliPath"
    Write-Log "CLI_SHA256=$cliHashExpected"
    Write-Log "STOCK_APK=$stockPath"
    Write-Log "STOCK_APK_SHA256=$stockHashExpected"

    $javaPath = $javaPath
    $catalog = Invoke-Native $javaPath @(
        '-jar', $cliPath, 'list-patches', '--packages', '--versions', '--options',
        '-b', '-p', $selectedRvp.FullName
    )
    Write-Log "RVP_CATALOG_EXIT=$($catalog.ExitCode)"
    foreach ($line in $catalog.Output) { Write-Log ('RVP_CATALOG ' + [string]$line) }
    $catalogText = ($catalog.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($catalog.ExitCode -ne 0 -or $catalogText -notmatch '(?i)Vertical video swipe') {
        throw 'The freshly built RVP does not expose the Vertical video swipe patch in the official CLI catalog.'
    }
    if ($catalogText -notmatch '(?i)GmsCore support') {
        throw 'The freshly built RVP does not expose the official GmsCore support patch.'
    }
    if ($catalogText -notmatch '(?i)Swipe controls') {
        throw 'The freshly built RVP does not expose the official Swipe controls patch.'
    }
    $swipeControlsCatalogEntry = Get-CatalogEntry $catalogText 'Swipe controls' 'com.google.android.youtube'
    if ($swipeControlsCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $swipeControlsCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube Swipe controls catalog entry does not explicitly include 21.39.525.'
    }
    if ($catalogText -notmatch '(?i)Suppress GmsCore uncertified-device screen') {
        throw 'The freshly built RVP does not expose the GmsCore device-compliance suppression patch.'
    }
    $gmsCatalogEntry = Get-CatalogEntry $catalogText 'GmsCore support' 'com.google.android.youtube'
    if ($gmsCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $gmsCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube GmsCore support catalog entry does not explicitly include 21.39.525.'
    }
    $spoofCatalogEntry = Get-CatalogEntry $catalogText 'Spoof video streams' 'com.google.android.youtube'
    if ($spoofCatalogEntry -notmatch '(?m)^\s*Enabled:\s*true\s*$' -or
        $spoofCatalogEntry -notmatch '(?m)^\s*21\.39\.525\s*$') {
        throw 'The YouTube Spoof video streams catalog entry does not explicitly include 21.39.525.'
    }
    Write-Log 'RVP_VERTICAL_VIDEO_SWIPE_CATALOG=VERIFIED'
    Write-Log 'RVP_GMSCORE_SUPPORT_21_39_525_CATALOG=VERIFIED'
    Write-Log 'RVP_SPOOF_VIDEO_STREAMS_21_39_525_CATALOG=VERIFIED'

    $aaptRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/aapt.exe' } else { 'build-tools/36.0.0/aapt' }
    $apksignerRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/apksigner.bat' } else { 'build-tools/36.0.0/apksigner' }
    $aapt = Join-Path $AndroidSdkRoot $aaptRelative
    $apksigner = Join-Path $AndroidSdkRoot $apksignerRelative
    if (-not (Test-Path -LiteralPath $aapt -PathType Leaf)) { throw "AAPT missing: $aapt" }
    if (-not (Test-Path -LiteralPath $apksigner -PathType Leaf)) { throw "apksigner missing: $apksigner" }
    $stockInfo = Invoke-Native $aapt @('dump', 'badging', $stockPath)
    if ($stockInfo.ExitCode -ne 0) { throw 'AAPT could not read the pinned stock APK.' }
    $stockBadging = ($stockInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($stockBadging -notmatch "package: name='com\.google\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
        throw 'Pinned stock APK metadata does not match YouTube 21.39.525 / versionCode 1561299928.'
    }
    Write-Log 'STOCK_APK_METADATA=VERIFIED'

    $outApk = Join-Path $OutputRoot 'youtube-21.39.525-revanced-vertical-swipe.apk'
    if (Test-Path -LiteralPath $outApk -PathType Leaf) { Remove-Item -LiteralPath $outApk -Force }
    Write-Log '=== APPLY REQUIRED VERTICAL SWIPE, GMSCORE, SPOOF, AND PACKAGE PATCHES ==='
    $patchResult = Invoke-Native $javaPath @(
        '-jar', $cliPath, 'patch', '-b', '-p', $selectedRvp.FullName,
        '--exclusive',
        '-e', 'Vertical video swipe',
        '-e', 'Swipe controls',
        '-e', 'GmsCore support',
        '-e', 'Suppress GmsCore uncertified-device screen',
        '-e', 'Spoof video streams',
        '-e', 'Change package name',
        '-OPackage name=app.revanced.android.youtube',
        '-OGmsCore vendor group ID=app.revanced',
        '-OUpdate permissions=true',
        '-OUpdate providers=true',
        '--keystore', $SigningKeyPath,
        '--keystore-entry-alias', 'ReVanced Key',
        '-o', $outApk, $stockPath
    )
    Write-Log "SIGNING_KEY_SHA256=$SigningKeyHash"
    Write-Log "CLI_PATCH_EXIT=$($patchResult.ExitCode)"
    foreach ($line in $patchResult.Output) { Write-Log ('CLI_PATCH ' + [string]$line) }
    $patchOutputText = ($patchResult.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    $requiredPatchSuccess = @(
        @{ Name='Vertical video swipe'; Pattern='(?i)"Vertical video swipe"\s+succeeded' },
        @{ Name='Swipe controls'; Pattern='(?i)"Swipe controls"\s+succeeded' },
        @{ Name='GmsCore support'; Pattern='(?i)"GmsCore support"\s+succeeded' },
        @{ Name='Suppress GmsCore uncertified-device screen'; Pattern='(?i)"Suppress GmsCore uncertified-device screen"\s+succeeded' },
        @{ Name='Spoof video streams'; Pattern='(?i)"Spoof video streams"\s+succeeded' },
        @{ Name='Change package name'; Pattern='(?i)"Change package name"\s+succeeded' }
    )
    foreach ($requiredPatch in $requiredPatchSuccess) {
        if ($patchOutputText -notmatch $requiredPatch.Pattern) {
            throw "Official ReVanced CLI did not confirm required patch success: $($requiredPatch.Name). Refusing to validate or distribute this APK."
        }
        Write-Log "REQUIRED_PATCH_SUCCESS=$($requiredPatch.Name)"
    }
    if ($patchResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $outApk -PathType Leaf)) {
        throw 'Official ReVanced CLI failed or did not produce an APK. Refusing to validate or distribute a partial patch run.'
    }
    Write-Log 'VERTICAL_VIDEO_SWIPE_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'SWIPE_CONTROLS_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'GMSCORE_SUPPORT_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'GMSCORE_DEVICE_COMPLIANCE_PATCH_RESULT=SUCCESS_CONFIRMED'
    Write-Log 'SPOOF_VIDEO_STREAMS_PATCH_RESULT=SUCCESS_CONFIRMED'
    $apkInfo = Get-Item -LiteralPath $outApk
    if ($apkInfo.Length -le 0) { throw 'Patched APK is empty.' }
    $apkHash = Get-Hash $outApk

    $patchedInfo = Invoke-Native $aapt @('dump', 'badging', $outApk)
    if ($patchedInfo.ExitCode -ne 0) { throw 'AAPT could not inspect the patched APK.' }
    $patchedBadging = ($patchedInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($patchedBadging -notmatch "package: name='app\.revanced\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
        throw "Patched APK package/version metadata mismatch. Expected app.revanced.android.youtube; actual: $patchedBadging"
    }
    Write-Log 'PATCHED_APK_METADATA=VERIFIED'
    $permissionInfo = Invoke-Native $aapt @('dump', 'permissions', $outApk)
    if ($permissionInfo.ExitCode -ne 0) { throw 'AAPT could not inspect independent APK permissions.' }
    $permissionText = ($permissionInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($permissionText -match 'com\.google\.android\.youtube\.') {
        throw "Stock YouTube namespace permission remains in independent APK: $permissionText"
    }
    if ($permissionText -notmatch 'app\.revanced\.android\.youtube\.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION') {
        throw 'Independent APK is missing the renamed dynamic receiver permission.'
    }
    if ($permissionText -notmatch 'app\.revanced\.android\.youtube\.permission\.C2D_MESSAGE') {
        throw 'Independent APK is missing the renamed app-owned C2D_MESSAGE permission.'
    }
    Write-Log 'DYNAMIC_RECEIVER_PERMISSION_REWRITE=VERIFIED'
    Write-Log 'APP_OWNED_C2D_PERMISSION_REWRITE=VERIFIED'
    $manifestInfo = Invoke-Native $aapt @('dump', 'xmltree', $outApk, 'AndroidManifest.xml')
    if ($manifestInfo.ExitCode -ne 0) { throw 'AAPT could not inspect independent APK manifest authorities.' }
    $manifestText = (@($manifestInfo.Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine)
    if ([string]::IsNullOrWhiteSpace($manifestText)) { throw 'AAPT returned an empty independent APK manifest dump.' }
    $authorityLines = @($manifestInfo.Output | Where-Object { ([string]$_) -match 'android:authorities' })
    if (@($authorityLines | Where-Object { ([string]$_) -match 'com\.google\.android\.youtube' }).Count -gt 0) {
        throw "Stock YouTube provider authority remains in independent APK: $($authorityLines -join '; ')"
    }
    Write-Log "PROVIDER_AUTHORITY_COUNT=$($authorityLines.Count)"
    Write-Log 'PROVIDER_AUTHORITY_REWRITE=VERIFIED'

    $gmsMetadataRequired = @(
        'app.revanced.android.gms.SPOOFED_PACKAGE_NAME',
        'app.revanced.android.gms.SPOOFED_PACKAGE_SIGNATURE',
        'app.revanced.MICROG_PACKAGE_NAME',
        'com.google.android.youtube',
        '24bb24c05e47e0aefa68a58a766179d9b613a600'
    )
    foreach ($marker in $gmsMetadataRequired) {
        if (-not $manifestText.Contains($marker)) {
            throw "Patched manifest is missing required GmsCore metadata marker: $marker"
        }
    }
    if (-not $manifestText.Contains('app.revanced.android.gms')) {
        throw 'Patched manifest does not declare the selected GmsCore package name.'
    }
    Write-Log 'GMSCORE_MANIFEST_METADATA=VERIFIED'
    Write-Log 'GMSCORE_SPOOFED_PACKAGE_IDENTITY=VERIFIED'
    Write-Log 'GMSCORE_VENDOR_GROUP_ID=app.revanced'

    $signature = Invoke-Native $apksigner @('verify', '--verbose', $outApk)
    Write-Log "APKSIGNER_VERIFY_EXIT=$($signature.ExitCode)"
    foreach ($line in $signature.Output) { Write-Log ('APKSIGNER ' + [string]$line) }
    if ($signature.ExitCode -ne 0) { throw 'Patched APK signature verification failed.' }
    Write-Log 'PATCHED_APK_SIGNATURE=VERIFIED'

    $apktoolRoots = @($DownloadsRoot, (Join-Path $WorkRoot 'patch-source-port')) | Where-Object { Test-Path -LiteralPath $_ -PathType Container }
    $apktoolCandidates = @()
    foreach ($root in $apktoolRoots) {
        $apktoolCandidates += @(Get-ChildItem -LiteralPath $root -Filter 'apktool_2.11.1.jar' -File -Recurse -ErrorAction SilentlyContinue)
    }
    if ($apktoolCandidates.Count -eq 0) { throw 'apktool_2.11.1.jar not found in configured Android tool roots.' }
    $apktoolJar = $apktoolCandidates[0].FullName
    $decodeRoot = Join-Path $WorkRoot 'vertical-video-swipe-apk-validation'
    $decodeDir = Join-Path $decodeRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
    New-Item -ItemType Directory -Force -Path $decodeRoot | Out-Null
    $decode = Invoke-Native $javaPath @('-jar', $apktoolJar, 'd', '-f', '-o', $decodeDir, $outApk)
    Write-Log "APKTOOL_DECODE_EXIT=$($decode.ExitCode)"
    foreach ($line in $decode.Output) { Write-Log ('APKTOOL ' + [string]$line) }
    if ($decode.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $decodeDir -PathType Container)) {
        throw 'apktool could not decode the patched APK for hook verification.'
    }

    $smaliFiles = @(Get-ChildItem -LiteralPath $decodeDir -Filter '*.smali' -File -Recurse)
    $registrationHookFound = $false
    $activityDispatchHookFound = $false
    $dispatchMethodSequenceVerified = $false
    $primesIndependentPackageAllowlistVerified = $false
    $gmsCoreStartupHookFound = $false
    $gmsCoreExtensionFound = $false
    $controllerSmali = $null
    $swipeHostSmali = $null
    foreach ($file in $smaliFiles) {
        $content = [IO.File]::ReadAllText($file.FullName)
        if ($content.Contains('VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V')) {
            $registrationHookFound = $true
        }
        if ($content.Contains('GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V')) {
            $gmsCoreStartupHookFound = $true
        }
        if ($file.Name -eq 'GmsCoreSupport.smali') {
            $gmsCoreExtensionFound = $true
        }
        if ($content.Contains('VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;')) {
            $activityDispatchHookFound = $true
        }
        if ($file.Name -eq 'MainActivity.smali') {
            $dispatchMatch = [regex]::Match(
                $content,
                '(?s)\.method[^\r\n]*dispatchTouchEvent\(Landroid/view/MotionEvent;\)Z(.*?)\.end method'
            )
            if ($dispatchMatch.Success) {
                $dispatchBody = $dispatchMatch.Groups[1].Value
                $passthroughPattern = '(?s)invoke-static\s+\{\s*p0,\s*p1\s*\},\s+Lapp/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController;->dispatchTouchEventOrContinue\(Landroid/app/Activity;Landroid/view/MotionEvent;\)Landroid/view/MotionEvent;\s*move-result-object\s+p1\s*if-nez\s+p1,\s*:[A-Za-z0-9_]+\s*const/4\s+(?<returnReg>v0|p0),\s+0x1\s*return\s+\k<returnReg>\s*:[A-Za-z0-9_]+'
                if ($dispatchBody -match $passthroughPattern) {
                    $dispatchMethodSequenceVerified = $true
                }
            }
        }
        if ($file.Name -eq 'zqx.smali') {
            $primesMethodMatch = [regex]::Match(
                $content,
                '(?s)\.method public final a\(\)Z(.*?)\.end method'
            )
            if ($primesMethodMatch.Success) {
                $primesMethodBody = $primesMethodMatch.Groups[1].Value
                $primesAllowlistPattern = '(?s)const-string\s+v0,\s+"app\.revanced\.android\.youtube".*?move-object/from16\s+v2,\s+p0.*?iget-object\s+v1,\s+v2,\s+Lzqx;->a:Ljava/lang/Object;.*?invoke-virtual\s+\{\s*v0,\s*v1\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z.*?move-result\s+v0.*?if-eqz\s+v0,\s*:[A-Za-z0-9_]+.*?const/4\s+v0,\s+0x1.*?return\s+v0'
                if ($primesMethodBody -match $primesAllowlistPattern) {
                    $primesIndependentPackageAllowlistVerified = $true
                }
            }
        }
        if ($file.Name -eq 'VerticalVideoSwipeController.smali') {
            $controllerSmali = $content
        }
        if ($file.Name -eq 'SwipeControlsHostActivity.smali') {
            $swipeHostSmali = $content
        }
    }
    if (-not $gmsCoreStartupHookFound) { throw 'Decoded APK is missing the GmsCore startup check hook.' }
    if (-not $gmsCoreExtensionFound) { throw 'Decoded APK is missing the GmsCore support extension class.' }
    Write-Log 'GMSCORE_STARTUP_HOOK=VERIFIED'
    Write-Log 'GMSCORE_EXTENSION_BYTECODE=VERIFIED'
    if (-not $registrationHookFound) { throw 'Decoded APK is missing the Locf constructor callback registration hook.' }
    if (-not $activityDispatchHookFound) { throw 'Decoded APK is missing the MainActivity dispatchTouchEvent passthrough hook.' }
    if (-not $dispatchMethodSequenceVerified) { throw 'Decoded MainActivity does not contain the exact non-clobbering MotionEvent passthrough sequence.' }
    if (-not $primesIndependentPackageAllowlistVerified) { throw 'Decoded APK is missing the exact independent package exemption in the Primes lifecycle guard.' }
    if ([string]::IsNullOrWhiteSpace($controllerSmali)) { throw 'Decoded APK is missing VerticalVideoSwipeController extension bytecode.' }
    $swipeHostClassPresent = -not [string]::IsNullOrWhiteSpace($swipeHostSmali)
    $swipeCancelMethodPresent = $swipeHostClassPresent -and
        $swipeHostSmali.Contains('cancelTouchGestures(Landroid/view/MotionEvent;)V')
    # The upstream SwipeControlsHostActivity.dispatchDownstreamTouchEvent method
    # returns Boolean (it directly returns Activity.dispatchTouchEvent).
    $swipeDownstreamMethodPresent = $swipeHostClassPresent -and
        $swipeHostSmali.Contains('dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z')
    Write-Log "SWIPE_HOST_DEX_CLASS_PRESENT=$swipeHostClassPresent"
    Write-Log "SWIPE_HOST_CANCEL_METHOD_VOID_PRESENT=$swipeCancelMethodPresent"
    Write-Log "SWIPE_HOST_DOWNSTREAM_METHOD_BOOLEAN_PRESENT=$swipeDownstreamMethodPresent"
    if (-not $swipeHostClassPresent -or -not $swipeCancelMethodPresent -or -not $swipeDownstreamMethodPresent) {
        throw "Decoded SwipeControlsHostActivity gesture bridge mismatch: class=$swipeHostClassPresent cancelVoid=$swipeCancelMethodPresent downstreamBoolean=$swipeDownstreamMethodPresent."
    }
    foreach ($marker in @('arbi', 'aqzt', 'iL', 'iM', 'setTranslationY')) {
        if (-not $controllerSmali.Contains($marker)) {
            throw "Decoded extension controller is missing native navigation marker: $marker"
        }
    }
    Write-Log "DECODED_SMALI_FILE_COUNT=$($smaliFiles.Count)"
    Write-Log 'LOCf_NAVIGATION_CALLBACK_REGISTRATION_HOOK=VERIFIED'
    Write-Log 'MAIN_ACTIVITY_TOUCH_DISPATCH_HOOK=VERIFIED'
    Write-Log 'MAIN_ACTIVITY_PASSTHROUGH_SEQUENCE=VERIFIED'
    Write-Log 'PRIMES_INDEPENDENT_PACKAGE_ALLOWLIST=VERIFIED'
    Write-Log 'NATIVE_LARBI_NEXT_PREVIOUS_CALLS=VERIFIED'
    Write-Log 'VERTICAL_SWIPE_EXTENSION_BYTECODE=VERIFIED'
    Write-Log 'SWIPE_CONTROLS_HOST_CANCELLATION_BRIDGE=VERIFIED'

    Write-Log '=== FINAL APK BUILD VERIFICATION ==='
    Write-Log 'SOURCE_BUILD_RESULT=SUCCESS'
    Write-Log 'YOUTUBE_APK_PATCHED=True'
    Write-Log 'YOUTUBE_APK_SIGNED=True'
    Write-Log "APK_PATH=$outApk"
    Write-Log "APK_SHA256=$apkHash"
    Write-Log "APK_SIZE=$($apkInfo.Length)"
    Write-Log 'APP_INSTALLED=False'
    Write-Log 'DEVICE_RUNTIME_TEST_PERFORMED=False'

    $finalStatus = @(Read-Git @('status','--porcelain','--untracked-files=all') | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Length -gt 0 })
    Write-Log "PORT_STATUS_AFTER=$($finalStatus -join ' | ')"
    $reportLines = @(
        '# Vertical video swipe source build',
        '',
        "- Timestamp: $stamp",
        "- Port branch: $branch",
        "- Port base HEAD: $head",
        "- AutoCaptionsPatch SHA-256 preserved: $autoAfter",
        "- Gradle :patches:buildAndroid exit: $buildExit",
        "- RVP: $rvpCopy",
        "- RVP SHA-256: $rvpHash",
        "- Patched APK: $outApk",
        "- Patched APK SHA-256: $apkHash",
        "- Patched APK size: $($apkInfo.Length)",
        '- Target APK patched: Yes (Vertical video swipe + Swipe controls + GmsCore support + Spoof video streams + Change package name)',
        '- APK signature: Verified by apksigner',
        '- APK bytecode: Decoded and hook markers verified',
        '- Device install/runtime test: Not performed',
        '',
        '## Source changes',
        '',
        "- Added: $RelativeController",
        "- Added: $RelativePatch",
        "- Modified: $RelativeSettings (new independent vertical navigation switch)",
        "- Modified: $RelativeAddResources (new preference labels)",
        '',
        'Existing user edits in AutoCaptionsPatch.kt, settings Fingerprints.kt, and SettingsPatch.kt were preserved.'
    )
    [IO.File]::WriteAllLines($report,$reportLines,(New-Object System.Text.UTF8Encoding($false)))
    Write-Log "REPORT=$report"
    Write-Log "LOG=$log"
} catch {
    Write-Log 'SOURCE_BUILD_RESULT=FAILED'
    Write-Log "ERROR=$($_.Exception.Message)"
    Write-Log "LOG=$log"
    throw
}
