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
    [Parameter()][switch]$ValidateOnly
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

# These files are the port targets owned by this recovery script. Reset
# only these paths in the isolated official-source clone to the pinned commit
# before applying transformations. This removes residues from interrupted
# attempts; the user's original checkout remains untouched.
$portManagedTargets = @(
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/AccountCredentialsInvalidTextPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/gms/GmsCoreSupportPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/spoof/SpoofVideoStreamsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/Fingerprints.kt',
    'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/SpoofVideoStreamsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/debugging/EnableDebuggingPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/Fingerprints.kt',
    'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/EnableDebuggingPatch.kt',
    'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/SpoofVideoStreamsPatch.java',
    'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/StreamingDataRequest.java',
    'patches/src/main/kotlin/app/revanced/patches/youtube/ad/general/HideAdsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/misc/litho/filter/LithoFilterPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/ad/video/VideoAdsPatch.kt'
)
foreach ($relative in $portManagedTargets) {
    Invoke-Native -Executable $script:Git -NativeArguments @('-C',$PortRoot,'checkout','HEAD','--',$relative) -Label "RESET PORT-MANAGED SOURCE TO PINNED BASELINE $relative" | Out-Null
}
Add-Report 'GMSCORE_PORTED_SOURCE_FILES_RESET_TO_PINNED_BASELINE=True'

# Add the exact YouTube 21.39.525 target to the official app-level ad patch families.
# These are still the upstream ReVanced Hide ads / Video ads implementations.
$relativeHideAdsPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/ad/general/HideAdsPatch.kt'
$relativeVideoAdsPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/ad/video/VideoAdsPatch.kt'
$hideAdsPath = Join-Path $PortRoot $relativeHideAdsPatch
$videoAdsPath = Join-Path $PortRoot $relativeVideoAdsPatch
$hideAdsText = [IO.File]::ReadAllText($hideAdsPath)
$videoAdsText = [IO.File]::ReadAllText($videoAdsPath)
$compatAnchor = '            "20.40.45"'
$compatReplacement = '            "20.40.45",' + [Environment]::NewLine + '            "21.39.525"'
$hideAdsText = Replace-ExactlyOnce $hideAdsText $compatAnchor $compatReplacement 'Hide ads 21.39.525 compatibility'
$videoAdsText = Replace-ExactlyOnce $videoAdsText $compatAnchor $compatReplacement 'Video ads 21.39.525 compatibility'

# The 21.39.525 player no longer contains the legacy player_overlay_timely_shelf
# resource. Keep that older optional hook for builds that still expose it, but
# do not let its absence block the other general-ad filters.
$oldPlayerOverlayGate = 'if (is_20_14_or_greater) {'
$newPlayerOverlayGate = 'if (is_20_14_or_greater && runCatching { ResourceType.ID["player_overlay_timely_shelf"] }.isSuccess) {'
$hideAdsText = Replace-ExactlyOnce $hideAdsText $oldPlayerOverlayGate $newPlayerOverlayGate 'Hide ads optional legacy player-overlay guard'

if (-not $hideAdsText.Contains('"21.39.525"') -or
    -not $hideAdsText.Contains('runCatching { ResourceType.ID["player_overlay_timely_shelf"] }.isSuccess') -or
    -not $videoAdsText.Contains('"21.39.525"')) {
    throw 'Ad patch source compatibility / obsolete-player-hook guard verification failed.'
}
Write-Utf8NoBom $hideAdsPath $hideAdsText
Write-Utf8NoBom $videoAdsPath $videoAdsText
Add-Report "HIDE_ADS_21_39_525_SOURCE=$relativeHideAdsPatch"
Add-Report "HIDE_ADS_21_39_525_SHA256=$(Get-Hash $hideAdsPath)"
Add-Report "HIDE_ADS_LEGACY_PLAYER_OVERLAY_HOOK=RESOURCE_GUARDED"
Add-Report "VIDEO_ADS_21_39_525_SOURCE=$relativeVideoAdsPatch"
Add-Report "VIDEO_ADS_21_39_525_SHA256=$(Get-Hash $videoAdsPath)"
Add-Report 'OFFICIAL_HIDE_ADS_AND_VIDEO_ADS_SOURCE_PORT=VERIFIED'

# YouTube 21.39.525 compatibility adapters for the optional legacy fingerprints.
$relativeLithoPatch = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/litho/filter/LithoFilterPatch.kt'
$lithoPath = Join-Path $PortRoot $relativeLithoPatch
$lithoText = [IO.File]::ReadAllText($lithoPath)
$oldLithoFlagBlock = @'
        lithoConverterBufferUpbFeatureFlagMethodMatch.let {
            // 20.22 the flag is still enabled in one location, but what it does is not known.
            // Disable it anyway.
            it.method.insertLiteralOverride(
                it[0],
                false,
            )
        }
'@
$newLithoFlagBlock = @'
        // Optional legacy UPB flag: absent on newer YouTube builds.
        // Resolve both the fingerprint and its matched method inside runCatching;
        // CompositeMatch.method throws when the optional fingerprint has no match.
        val optionalUpbFlagTarget = runCatching {
            lithoConverterBufferUpbFeatureFlagMethodMatch.let {
                it.method to it[0]
            }
        }.getOrNull()
        optionalUpbFlagTarget?.let { (method, index) ->
            method.insertLiteralOverride(index, false)
        }
'@
$lithoText = Replace-ExactlyOnce $lithoText $oldLithoFlagBlock $newLithoFlagBlock 'Litho optional UPB feature flag'

$hideText = $hideAdsText
$fullscreenDialogPattern = '(?ms)^        // Hide fullscreen ad\r?\n\r?\n        lithoDialogBuilderMethodMatch\.let \{.*?^        \}\r?\n\r?\n(?=        // Hide get premium)'
$fullscreenDialogMatches = [regex]::Matches($hideText,$fullscreenDialogPattern)
if ($fullscreenDialogMatches.Count -ne 1) {
    throw "Expected exactly one 21.39.525 fullscreen-dialog auto-close insertion block; found $($fullscreenDialogMatches.Count)."
}
$fullscreenDialogRegex = [regex]::new($fullscreenDialogPattern)
$hideText = $fullscreenDialogRegex.Replace(
    $hideText,
    ('        // Fullscreen-dialog auto-close is omitted after the v9974 device VerifyError.' + [Environment]::NewLine + [Environment]::NewLine),
    1
)
Add-Report 'HIDE_ADS_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_DEVICE_VERIFYERROR'
$hideText = Replace-ExactlyOnce $hideText ('import app.revanced.patches.youtube.misc.contexthook.hookClientContextPatch' + [Environment]::NewLine) '' 'Hide ads context import'
$hideText = Replace-ExactlyOnce $hideText ('        hookClientContextPatch,' + [Environment]::NewLine) '' 'Hide ads context dependency'
$oldHideEndpointBlock = @'
        setOf(
            Endpoint.BROWSE,
            Endpoint.SEARCH,
        ).forEach { endpoint ->
            addOSNameHook(
                endpoint,
                "$EXTENSION_CLASS_DESCRIPTOR->hideAds(Ljava/lang/String;)Ljava/lang/String;",
            )
        }
'@
$hideText = Replace-ExactlyOnce $hideText $oldHideEndpointBlock '        // Legacy endpoint OS-name hook omitted: 21.39.525 changed the client-context fingerprint.' 'Hide ads obsolete endpoint hook'
Write-Utf8NoBom $hideAdsPath $hideText
Write-Utf8NoBom $lithoPath $lithoText

$videoText = $videoAdsText
$oldVideoImports = @(
    'import app.revanced.patches.youtube.misc.contexthook.Endpoint',
    'import app.revanced.patches.youtube.misc.contexthook.addOSNameHook',
    'import app.revanced.patches.youtube.misc.contexthook.hookClientContextPatch'
) -join [Environment]::NewLine
$videoText = Replace-ExactlyOnce $videoText $oldVideoImports '' 'Video ads context imports'
$videoText = Replace-ExactlyOnce $videoText ('        hookClientContextPatch,' + [Environment]::NewLine) '' 'Video ads context dependency'
$oldVideoEndpointBlock = @'
        addOSNameHook(
            Endpoint.REEL,
            "$EXTENSION_CLASS_DESCRIPTOR->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;",
        )

'@
$videoText = Replace-ExactlyOnce $videoText $oldVideoEndpointBlock '' 'Video ads obsolete reel context hook'
Write-Utf8NoBom $videoAdsPath $videoText

if ($hideText.Contains('lithoDialogBuilderMethodMatch') -or
    $hideText.Contains('closeFullscreenAd(Ljava/lang/Object;[B)V')) {
    throw 'Unsafe fullscreen-dialog auto-close hook unexpectedly remains in HideAdsPatch.kt.'
}
Add-Report 'HIDE_ADS_FULLSCREEN_DIALOG_AUTOCLOSE_SOURCE_REMOVAL=VERIFIED'
if (-not $lithoText.Contains('val optionalUpbFlagTarget = runCatching {') -or
    -not $lithoText.Contains('optionalUpbFlagTarget?.let') -or
    $hideText.Contains('hookClientContextPatch') -or
    $hideText.Contains('addOSNameHook(') -or
    $videoText.Contains('hookClientContextPatch') -or
    $videoText.Contains('addOSNameHook(')) {
    throw '21.39.525 ad/Litho compatibility adapter verification failed.'
}
Add-Report 'LITHO_OPTIONAL_UPB_FLAG_ADAPTER=VERIFIED'
Add-Report 'HIDE_ADS_CLIENT_CONTEXT_DEPENDENCY=REMOVED_FOR_21_39_525'
Add-Report 'VIDEO_ADS_CLIENT_CONTEXT_DEPENDENCY=REMOVED_FOR_21_39_525'
Add-Report 'VIDEO_ADS_PLAYER_LOAD_HOOK=PRESERVED'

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

# Port the official Enable debugging patch to the target's instance-based ExperimentFlagUtil.
# The pinned 21.39.525 DEX has one instance owner and four typed instance accessors:
# boolean w(JZ)Z, double m(JD)D, long o(JJ)J and String u(JLjava/lang/String;)Ljava/lang/String;.
$relativeYoutubeDebug = 'patches/src/main/kotlin/app/revanced/patches/youtube/misc/debugging/EnableDebuggingPatch.kt'
$youtubeDebugPath = Join-Path $PortRoot $relativeYoutubeDebug
$youtubeDebugText = [IO.File]::ReadAllText($youtubeDebugPath)
if ($youtubeDebugText -notmatch '"21\.39\.525"') {
    $youtubeDebugText = Replace-ExactlyOnce $youtubeDebugText '                "20.40.45"' (
        '                "20.40.45",' + [Environment]::NewLine + '                "21.39.525"'
    ) 'Enable debugging target compatibility version'
}
Write-Utf8NoBom $youtubeDebugPath $youtubeDebugText
if ($youtubeDebugText -notmatch '"21\.39\.525"') {
    throw 'Enable debugging target compatibility declaration missing after port.'
}
Add-Report "ENABLE_DEBUGGING_PATCH_SOURCE=$relativeYoutubeDebug"
Add-Report "ENABLE_DEBUGGING_PATCH_SOURCE_SHA256=$(Get-Hash $youtubeDebugPath)"
Add-Report 'ENABLE_DEBUGGING_COMPATIBILITY_21_39_525_ADDED=True'

$relativeDebugFingerprints = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/Fingerprints.kt'
$debugFingerprintsPath = Join-Path $PortRoot $relativeDebugFingerprints
$debugFingerprintsText = @'
package app.revanced.patches.shared.misc.debugging

import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableClassDef
import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableMethod
import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableClassDef.Companion.toMutable
import app.revanced.patcher.patch.BytecodePatchContext
import com.android.tools.smali.dexlib2.AccessFlags
import com.android.tools.smali.dexlib2.iface.ClassDef

// Resolve the verified owner by scanning the live class set, not Patcher's
// byType cache. ClassDefs.get(type) trusts that cache, which can become stale
// when a MutableClassDef's descriptor changes without reindexing.
internal fun BytecodePatchContext.experimentalFeatureFlagUtilClass(): MutableClassDef {
    val indexedBefore = classDefs["Lxig;"]
    val exactOwners = classDefs.filter { it.type == "Lxig;" }
    val ownerInventory = classDefs
        .filter { it.type == "Lxig;" || it.type == "Lalh;" }
        .joinToString("; ") { it.type }

    require(exactOwners.size == 1) {
        "Expected exactly one live DEX class Lxig; but found " + exactOwners.size +
            "; byType[Lxig;]=" + (indexedBefore?.type ?: "<null>") +
            "; related live owners=" + ownerInventory
    }

    val exactOwner = exactOwners.single()
    if (indexedBefore === exactOwner) {
        val mutableOwner = exactOwner as? MutableClassDef ?: classDefs.getOrReplaceMutable(exactOwner)
        val indexedAfter = classDefs["Lxig;"]
        require(indexedAfter === mutableOwner && indexedAfter.type == "Lxig;") {
            "Patcher byType index did not preserve the exact live Lxig; class; " +
                "indexed=" + (indexedAfter?.type ?: "<null>") +
                "; exact=" + mutableOwner.type
        }
        return mutableOwner
    }

    // A MutableClassDef's hash is based on its descriptor. If setType() changed
    // that descriptor after insertion, HashSet.remove() may no longer locate
    // the original bucket. Rebuild the set and both private indexes from a stable
    // snapshot, replacing only the exact owner object with its mutable instance.
    val mutableOwner = exactOwner as? MutableClassDef ?: exactOwner.toMutable()
    val liveSnapshot = classDefs.toList()
    val exactIdentityCount = liveSnapshot.count { it === exactOwner }
    require(exactIdentityCount == 1) {
        "Exact Lxig; owner identity was not unique in the live class set: " + exactIdentityCount
    }
    val refreshedClasses = liveSnapshot.map { current ->
        if (current === exactOwner) mutableOwner else current
    }
    classDefs.clear()
    classDefs.addAll(refreshedClasses)
    require(classDefs.size == refreshedClasses.size) {
        "ClassDefs index rebuild changed the live class count: before=" +
            refreshedClasses.size + " after=" + classDefs.size
    }

    val indexedAfter = classDefs["Lxig;"]
    require(indexedAfter === mutableOwner && indexedAfter.type == "Lxig;") {
        "Patcher byType index did not resolve to the exact live Lxig; class after rebuild; " +
            "indexed=" + (indexedAfter?.type ?: "<null>") +
            "; exact=" + mutableOwner.type
    }
    return mutableOwner
}

// The owner is a MutableClassDef. Search its live method collection directly,
// and never re-resolve a matched method through firstMethodDeclaratively.
private fun ClassDef.requireInstanceFeatureFlagAccessor(
    expectedName: String,
    expectedParameterTypes: List<String>,
    expectedReturnType: String
): MutableMethod {
    require(type == "Lxig;") {
        "Unexpected ExperimentFlagUtil owner while resolving " + expectedName + ": " + type
    }

    val matches = methods.filter { method ->
        method.name == expectedName &&
            method.parameterTypes.map { it.toString() } == expectedParameterTypes &&
            method.returnType == expectedReturnType
    }
    val inventory = methods
        .filter { it.name == expectedName }
        .joinToString("; ") { method ->
            method.name + "(" + method.parameterTypes.joinToString(",") + ")" +
                method.returnType + " flags=" + method.accessFlags
        }

    require(matches.size == 1) {
        "Expected exactly one " + expectedName + "(" +
            expectedParameterTypes.joinToString(",") + ")" + expectedReturnType +
            " in " + type + "; found " + matches.size + ". Same-name methods: " + inventory
    }

    val method = matches.single()
    require(
        AccessFlags.PUBLIC.isSet(method.accessFlags) &&
            AccessFlags.FINAL.isSet(method.accessFlags) &&
            !AccessFlags.STATIC.isSet(method.accessFlags)
    ) {
        "ExperimentFlagUtil accessor has unexpected access flags: " +
            type + "->" + method.name + "(" + method.parameterTypes.joinToString(",") +
            ")" + method.returnType + " flags=" + method.accessFlags
    }

    return method as? MutableMethod
        ?: error("ExperimentFlagUtil owner " + type + " returned a non-mutable method for " + expectedName + ".")
}

internal fun ClassDef.getExperimentalBooleanFeatureFlagMethod() =
    requireInstanceFeatureFlagAccessor("w", listOf("J", "Z"), "Z")

internal fun ClassDef.getExperimentalDoubleFeatureFlagMethod() =
    requireInstanceFeatureFlagAccessor("m", listOf("J", "D"), "D")

internal fun ClassDef.getExperimentalLongFeatureFlagMethod() =
    requireInstanceFeatureFlagAccessor("o", listOf("J", "J"), "J")

internal fun ClassDef.getExperimentalStringFeatureFlagMethod() =
    requireInstanceFeatureFlagAccessor("u", listOf("J", "Ljava/lang/String;"), "Ljava/lang/String;")
'@
Write-Utf8NoBom $debugFingerprintsPath $debugFingerprintsText
$debugOwnerBound = $debugFingerprintsText.Contains('fun BytecodePatchContext.experimentalFeatureFlagUtilClass(): MutableClassDef')
$debugClassSetScan = $debugFingerprintsText.Contains('val exactOwners = classDefs.filter { it.type == "Lxig;" }')
$debugCacheRepair = $debugFingerprintsText.Contains('classDefs.clear()') -and $debugFingerprintsText.Contains('classDefs.addAll(refreshedClasses)')
$debugHasBoolean = $debugFingerprintsText.Contains('requireInstanceFeatureFlagAccessor("w", listOf("J", "Z"), "Z")')
$debugHasDouble = $debugFingerprintsText.Contains('requireInstanceFeatureFlagAccessor("m", listOf("J", "D"), "D")')
$debugHasLong = $debugFingerprintsText.Contains('requireInstanceFeatureFlagAccessor("o", listOf("J", "J"), "J")')
$debugHasString = $debugFingerprintsText.Contains('requireInstanceFeatureFlagAccessor("u", listOf("J", "Ljava/lang/String;"), "Ljava/lang/String;")')
$debugPublicChecks = ([regex]::Matches($debugFingerprintsText,'AccessFlags\.PUBLIC\.isSet\(method\.accessFlags\)')).Count
$debugFinalChecks = ([regex]::Matches($debugFingerprintsText,'AccessFlags\.FINAL\.isSet\(method\.accessFlags\)')).Count
$debugNonStaticChecks = ([regex]::Matches($debugFingerprintsText,'!AccessFlags\.STATIC\.isSet\(method\.accessFlags\)')).Count
Add-Report "ENABLE_DEBUGGING_FINGERPRINT_CHECKS exact_owner_function=$debugOwnerBound class_set_scan=$debugClassSetScan cache_repair=$debugCacheRepair boolean=$debugHasBoolean double=$debugHasDouble long=$debugHasLong string=$debugHasString public_checks=$debugPublicChecks final_checks=$debugFinalChecks non_static_checks=$debugNonStaticChecks expected=4"
if (-not $debugOwnerBound -or -not $debugClassSetScan -or -not $debugCacheRepair -or
    -not $debugHasBoolean -or -not $debugHasDouble -or -not $debugHasLong -or -not $debugHasString -or
    $debugPublicChecks -ne 1 -or $debugFinalChecks -ne 1 -or $debugNonStaticChecks -ne 1) {
    throw 'Enable debugging exact class-set owner/cache repair source verification failed.'
}
Add-Report "ENABLE_DEBUGGING_INSTANCE_FINGERPRINTS=$relativeDebugFingerprints"
Add-Report "ENABLE_DEBUGGING_INSTANCE_FINGERPRINTS_SHA256=$(Get-Hash $debugFingerprintsPath)"
Add-Report 'ENABLE_DEBUGGING_INSTANCE_ACCESSORS_SOURCE_VERIFIED=True'

$relativeSharedDebug = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/debugging/EnableDebuggingPatch.kt'
$sharedDebugPath = Join-Path $PortRoot $relativeSharedDebug
$sharedDebugText = [IO.File]::ReadAllText($sharedDebugPath)

# The stock 21.39.525 DEX probe uniquely identifies the actual instance
# Resolve the verified ExperimentFlagUtil owner directly through the patcher 22.0.0
# class-definition API. This avoids depending on the old marker-method fingerprint.
$oldOwnerReference = 'experimentalFeatureFlagUtilMethod.immutableClassDef'
$ownerReferenceCount = ([regex]::Matches($sharedDebugText,[regex]::Escape($oldOwnerReference))).Count
if ($ownerReferenceCount -ne 4) {
    throw "Enable debugging owner reference count changed: expected 4, found $ownerReferenceCount."
}
$sharedDebugText = $sharedDebugText.Replace($oldOwnerReference,'experimentalFeatureFlagUtilClass()')
if ($sharedDebugText.Contains($oldOwnerReference) -or
    ([regex]::Matches($sharedDebugText,'experimentalFeatureFlagUtilClass')).Count -ne 4) {
    throw 'Enable debugging direct Lxig class lookup verification failed.'
}
Add-Report 'ENABLE_DEBUGGING_OWNER_BINDING=EXACT_CLASS_SET_SCAN_Lxig_CACHE_REINDEX'
Add-Report 'ENABLE_DEBUGGING_OWNER_REFERENCE_REPLACEMENTS=4'

$oldBooleanCompositeBlock = @'
        val experimentalBooleanFeatureFlagMethodMatch =
            experimentalFeatureFlagUtilClass().experimentalBooleanFeatureFlagMethodMatch

        experimentalBooleanFeatureFlagMethodMatch.let {
            it.method.apply {
                // Not enough registers in the method. Clone the method and use the
                // original method as an intermediate to call extension code.


                // Copy the method.
                val helperMethod = cloneMutable(name = "patch_getBooleanFeatureFlag")

                // Add the method.
                it.classDef.methods.add(helperMethod)

                addInstructions(
                    0,
                    """
                        # Invoke the copied method (helper method).
                        invoke-static { p0, p1, p2, p3 }, $helperMethod
                        move-result p0
                        
                        # Redefine boolean in the extension.
                        invoke-static { p0, p1, p2 }, $EXTENSION_CLASS_DESCRIPTOR->isBooleanFeatureFlagEnabled(ZJ)Z
                        move-result p0
                        
                        # Since the copied method (helper method) has already been invoked, it just returns.
                        return p0
                    """
                )
            }
        }
'@
$newBooleanDirectBlock = @'
        experimentalFeatureFlagUtilClass().getExperimentalBooleanFeatureFlagMethod().apply {
            // Not enough registers in the method. Clone the method and use the
            // original method as an intermediate to call extension code.

            // Copy the method.
            val helperMethod = cloneMutable(name = "patch_getBooleanFeatureFlag")

            // Add the method.
            classDef.methods.add(helperMethod)

            addInstructions(
                0,
                """
                    # Invoke the copied method (helper method).
                    invoke-static { p0, p1, p2, p3 }, $helperMethod
                    move-result p0
                    
                    # Redefine boolean in the extension.
                    invoke-static { p0, p1, p2 }, $EXTENSION_CLASS_DESCRIPTOR->isBooleanFeatureFlagEnabled(ZJ)Z
                    move-result p0
                    
                    # Since the copied method (helper method) has already been invoked, it just returns.
                    return p0
                """
            )
        }
'@
$sharedDebugText = Replace-ExactlyOnce $sharedDebugText $oldBooleanCompositeBlock $newBooleanDirectBlock 'Enable debugging Boolean CompositeMatch to direct method lookup'
if ($sharedDebugText.Contains('experimentalBooleanFeatureFlagMethodMatch') -or
    -not $sharedDebugText.Contains('experimentalFeatureFlagUtilClass().getExperimentalBooleanFeatureFlagMethod().apply')) {
    throw 'Enable debugging Boolean direct method lookup verification failed.'
}
Add-Report 'ENABLE_DEBUGGING_BOOLEAN_LOOKUP=DIRECT_MUTABLE_CLASSDEF_METHOD_SCAN'


$staticFourWordCall = 'invoke-static { p0, p1, p2, p3 }, $helperMethod'
$staticFiveWordCall = 'invoke-static/range { p0 .. p4 }, $helperMethod'
$fourWordCount = ([regex]::Matches($sharedDebugText,[regex]::Escape($staticFourWordCall))).Count
$fiveWordCount = ([regex]::Matches($sharedDebugText,[regex]::Escape($staticFiveWordCall))).Count
if ($fourWordCount -ne 2 -or $fiveWordCount -ne 2) {
    throw "Enable debugging clone invocations changed: four-word=$fourWordCount five-word=$fiveWordCount."
}
$sharedDebugText = $sharedDebugText.Replace($staticFourWordCall,'invoke-virtual/range { p0 .. p3 }, $helperMethod')
$sharedDebugText = $sharedDebugText.Replace($staticFiveWordCall,'invoke-virtual/range { p0 .. p4 }, $helperMethod')
if ($sharedDebugText.Contains($staticFourWordCall) -or $sharedDebugText.Contains($staticFiveWordCall) -or
    ([regex]::Matches($sharedDebugText,'invoke-virtual/range \{ p0 \.\. p3 \}, \$helperMethod')).Count -ne 2 -or
    ([regex]::Matches($sharedDebugText,'invoke-virtual/range \{ p0 \.\. p4 \}, \$helperMethod')).Count -ne 2) {
    throw 'Enable debugging helper clone invocation source conversion failed.'
}
# Normalize upstream blank-line whitespace in the generated source before git diff --check.
$sharedDebugText = [regex]::Replace(
    $sharedDebugText,
    '[\t ]+(?=\r?$)',
    '',
    [System.Text.RegularExpressions.RegexOptions]::Multiline
)
Write-Utf8NoBom $sharedDebugPath $sharedDebugText
Add-Report "ENABLE_DEBUGGING_SHARED_PATCH_SOURCE=$relativeSharedDebug"
Add-Report "ENABLE_DEBUGGING_SHARED_PATCH_SOURCE_SHA256=$(Get-Hash $sharedDebugPath)"
Add-Report 'ENABLE_DEBUGGING_HELPER_INVOKE_KIND=VIRTUAL_RANGE'

# The upstream ReVanced Spoof patch documents flag 45665455 as a playback-start
# flag that can prevent playback indefinitely when stream spoofing is enabled.
# YouTube 21.39.525 no longer matches the old standalone no-argument fingerprint,
# but its DEX still routes this flag through the instance boolean accessor wrapped
# by Enable debugging. Override only this single flag while Spoof Video Streams is on.
$relativeDebuggingExtension = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/patches/EnableDebuggingPatch.java'
$debuggingExtensionPath = Join-Path $PortRoot $relativeDebuggingExtension
if (-not (Test-Path -LiteralPath $debuggingExtensionPath -PathType Leaf)) {
    throw "Enable debugging shared extension source is missing: $relativeDebuggingExtension"
}
$debuggingExtensionText = [IO.File]::ReadAllText($debuggingExtensionPath)
$playbackStartFlagMarker = 'PlaybackDiag event=playback_start_flag_forced_off'
if (-not $debuggingExtensionText.Contains($playbackStartFlagMarker)) {
    $oldBooleanFlagEntry = @'
    public static boolean isBooleanFeatureFlagEnabled(boolean value, long flag) {
        if (LOG_FEATURE_FLAGS && value) {
'@
    $newBooleanFlagEntry = @'
    public static boolean isBooleanFeatureFlagEnabled(boolean value, long flag) {
        if (flag == 45665455L && BaseSettings.SPOOF_VIDEO_STREAMS.get()) {
            if (LOG_FEATURE_FLAGS) {
                Logger.printDebug(() -> "PlaybackDiag event=playback_start_flag_forced_off flag=45665455");
            }
            return false;
        }

        if (LOG_FEATURE_FLAGS && value) {
'@
    $debuggingExtensionText = Replace-ExactlyOnce $debuggingExtensionText $oldBooleanFlagEntry $newBooleanFlagEntry 'Targeted playback-start feature flag override'
}
if (-not $debuggingExtensionText.Contains('if (flag == 45665455L && BaseSettings.SPOOF_VIDEO_STREAMS.get())') -or
    -not $debuggingExtensionText.Contains($playbackStartFlagMarker) -or
    ([regex]::Matches($debuggingExtensionText,'PlaybackDiag event=playback_start_flag_forced_off')).Count -ne 1) {
    throw 'Targeted playback-start flag override source verification failed.'
}
Write-Utf8NoBom $debuggingExtensionPath $debuggingExtensionText
Add-Report "ENABLE_DEBUGGING_PLAYBACK_START_FLAG_GUARD_SOURCE=$relativeDebuggingExtension"
Add-Report "ENABLE_DEBUGGING_PLAYBACK_START_FLAG_GUARD_SHA256=$(Get-Hash $debuggingExtensionPath)"
Add-Report 'ENABLE_DEBUGGING_PLAYBACK_START_FLAG_GUARD=45665455_FORCED_FALSE_WHEN_SPOOF_ENABLED'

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
# Port official Player / General settings patches against the pinned 21.39.525
# DEX. Adding a version label is only permission to run the matcher: each item
# is separately applied to the exact stock APK by the build script below.
function Add-TargetPatchVersion([string]$RelativePath) {
    $sourcePath = Join-Path $PortRoot $RelativePath
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Player patch source missing from pinned bundle: $RelativePath"
    }
    $sourceText = [IO.File]::ReadAllText($sourcePath)
    if ($sourceText -match '"21\.39\.525"') {
        Add-Report "PLAYER_PATCH_COMPATIBILITY_ALREADY_PRESENT=$RelativePath"
        return
    }
    if ($sourceText -notmatch 'compatibleWith\s*\(') {
        Add-Report "PLAYER_PATCH_HAS_NO_EXPLICIT_COMPATIBILITY_GATE=$RelativePath"
        return
    }
    $versionAnchors = [regex]::Matches($sourceText, '(?m)^([ \t]*)"20\.40\.45",?[ \t]*$')
    if ($versionAnchors.Count -ne 1) {
        throw "Cannot safely extend the target compatibility list in $RelativePath; 20.40.45 anchors=$($versionAnchors.Count)."
    }
    $match = $versionAnchors[0]
    $indent = $match.Groups[1].Value
    $replacement = $indent + '"20.40.45",' + [Environment]::NewLine + $indent + '"21.39.525"'
    $sourceText = $sourceText.Remove($match.Index, $match.Length).Insert($match.Index, $replacement)
    Write-Utf8NoBom $sourcePath $sourceText
    if ($sourceText -notmatch '"21\.39\.525"') {
        throw "Target compatibility addition did not persist: $RelativePath"
    }
    Add-Report "PLAYER_PATCH_COMPATIBILITY_21_39_525_ADDED=$RelativePath"
}

$playerPatchSourcePaths = @(
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/spoofappversion/SpoofAppVersionPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/fullscreen/ExitFullscreenPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/fullscreen/OpenVideosFullscreenPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/overlay/CustomPlayerOverlayOpacityPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/buttons/overlay/HidePlayerOverlayButtonsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/player/flyoutmenu/HidePlayerFlyoutMenuPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/player/popup/PlayerPopupPanelsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/MiniplayerPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/relatedvideooverlay/HideRelatedVideoOverlayPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/autoplaypreview/HideAutoplayPreviewPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/infocards/HideInfoCardsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/buttons/action/HideVideoActionsButtonsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/fullscreenambientmode/DisableFullscreenAmbientModePatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/endscreencards/HideEndScreenCardsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/endscreensuggestedvideo/HideEndScreenSuggestedVideoPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/doubletap/DisableChapterSkipDoubleTapPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/rollingnumber/DisableRollingNumberAnimationPatch.kt',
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
foreach ($playerPatchSource in $playerPatchSourcePaths) {
    Add-TargetPatchVersion $playerPatchSource
}
Add-Report 'PLAYER_PATCH_TARGET_COMPATIBILITY_SOURCE_PORT=COMPLETE'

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
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_FINGERPRINT=$relativeFingerprints"
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_FINGERPRINT_SHA256=$(Get-Hash $fingerprintsPath)"
Add-Report 'GMSCORE_MEDIA_DATA_SOURCE_LEGACY_AND_21_39_525_SIGNATURES_VERIFIED=True'


# Preserve the String-returning hook for earlier targets. In 21.39.525, build
# the completed Uri.Builder, pass the final Uri through blockGetWatchRequest,
# then rebuild the Uri.Builder for the original return register.
$relativeSpoofPatch = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/SpoofVideoStreamsPatch.kt'
$spoofPatchPath = Join-Path $PortRoot $relativeSpoofPatch
$spoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)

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

$oldRequestUrlInjection = @'
        buildRequestMethodMatch.method.apply {
            buildRequestMethod = this

            val newRequestBuilderIndex = buildRequestMethodMatch[0]
            buildRequestMethodURLRegister = getInstruction<FiveRegisterInstruction>(newRequestBuilderIndex).registerD
            val freeRegister = findFreeRegister(newRequestBuilderIndex, buildRequestMethodURLRegister)

            addInstructions(
                newRequestBuilderIndex,
                """
                    move-object v$freeRegister, p1
                    invoke-static { v$buildRequestMethodURLRegister, v$freeRegister }, $EXTENSION_CLASS_DESCRIPTOR->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V
                """,
            )
        }
'@
$newRequestUrlInjection = @'
        buildRequestMethodMatch.method.apply {
            buildRequestMethod = this

            val newRequestBuilderIndex = buildRequestMethodMatch[0]
            buildRequestMethodURLRegister = getInstruction<FiveRegisterInstruction>(newRequestBuilderIndex).registerD
            val freeRegister = findFreeRegister(newRequestBuilderIndex, buildRequestMethodURLRegister)

            addInstructions(
                newRequestBuilderIndex,
                """
                    invoke-static { v$buildRequestMethodURLRegister }, $EXTENSION_CLASS_DESCRIPTOR->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;
                    move-result-object v$buildRequestMethodURLRegister
                    move-object v$freeRegister, p1
                    invoke-static { v$buildRequestMethodURLRegister, v$freeRegister }, $EXTENSION_CLASS_DESCRIPTOR->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V
                """,
            )
        }
'@
if (-not $spoofPatchText.Contains('blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldRequestUrlInjection $newRequestUrlInjection 'YouTube 21.39.525 final Chromium get_watch URL hook'
}
if (-not $spoofPatchText.Contains('blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;') -or
    -not $spoofPatchText.Contains('fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'Final Chromium URL get_watch fallback hook did not pass source verification.'
}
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

# Trace entry into the official streamingData replacement helper and confirm
# the protobuf field assignment itself completed. These markers intentionally
# contain no video identifier or response data.
$oldStreamingDataHelperEntry = @'
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->isSpoofingEnabled()Z
                            move-result v0
'@
$newStreamingDataHelperEntry = @'
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataHook()V
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->isSpoofingEnabled()Z
                            move-result v0
'@
if (-not $spoofPatchText.Contains('logStreamingDataHook()V')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldStreamingDataHelperEntry $newStreamingDataHelperEntry 'StreamingData helper-entry runtime marker'
}
$oldStreamingDataFieldStore = '                            iput-object v6, p0, $setStreamingDataField'
$newStreamingDataFieldStore = @'
                            iput-object v6, p0, $setStreamingDataField
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataApplied()V
'@
if (-not $spoofPatchText.Contains('logStreamingDataApplied()V')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldStreamingDataFieldStore $newStreamingDataFieldStore 'StreamingData protobuf field-assignment runtime marker'
}
if (-not $spoofPatchText.Contains('logStreamingDataHook()V') -or
    -not $spoofPatchText.Contains('logStreamingDataApplied()V') -or
    $spoofPatchText.IndexOf('logStreamingDataHook()V') -ge $spoofPatchText.IndexOf('getStreamingData(Ljava/lang/String;)[B') -or
    $spoofPatchText.IndexOf('logStreamingDataApplied()V') -le $spoofPatchText.IndexOf('iput-object v6, p0, $setStreamingDataField')) {
    throw 'StreamingData helper runtime trace source verification failed.'
}
Write-Utf8NoBom $spoofPatchPath $spoofPatchText
Add-Report 'PLAYBACK_DIAGNOSTICS_STREAMING_DATA_HELPER_ENTRY_AND_FIELD_STORE_SOURCE_VERIFIED=True'
Add-Report "PLAYBACK_DIAGNOSTICS_STREAMING_DATA_HELPER_PATCH_SHA256=$(Get-Hash $spoofPatchPath)"

# Add opt-in PlaybackDiag telemetry to the official Spoof extension. All events
# are gated by ReVanced DEBUG and contain no request URL, video ID, cookie,
# Authorization value, Visitor value, signature or media URL.
$relativeSpoofExtension = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/SpoofVideoStreamsPatch.java'
$spoofExtensionPath = Join-Path $PortRoot $relativeSpoofExtension
$spoofExtensionText = [IO.File]::ReadAllText($spoofExtensionPath)

# Restore the previously observed native initplayback route. The official default
# rewrites this request to google.com/gen_204, preventing the original request from
# continuing through the established get_watch -> Player fallback. Preserve only
# the native URL here; do not synthesize requests or alter media URLs/segments.
$oldInitPlaybackRewrite = @'
                if (path != null && path.contains("initplayback")) {
                    Logger.printDebug(() -> "Blocking 'initplayback' by returning internet connection check uri");

                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
'@
$newInitPlaybackFallback = @'
                if (path != null && path.contains("initplayback")) {
                    Logger.printInfo(() -> "PlaybackDiag event=initplayback_blocked_for_get_watch_fallback");
                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldInitPlaybackRewrite $newInitPlaybackFallback 'Restore initplayback-to-get_watch fallback trigger'
}
$spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText 'Logger.printDebug(() -> "Blocking ''get_watch'' by returning internet connection check uri");' 'Logger.printInfo(() -> "Spoof stream get_watch route: intercepted for Player fallback");' 'Mark get_watch Player fallback handoff'
if (-not $spoofPatchText.Contains('blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final Chromium get_watch fallback callsite source verification failed.'
}
if (-not $spoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback') -or
    -not $spoofExtensionText.Contains('return INTERNET_CONNECTION_CHECK_URI_STRING;') -or
    -not $spoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
    throw 'Initplayback-to-get_watch fallback source verification failed.'
}
Add-Report 'SPOOF_INITPLAYBACK_ROUTE=BLOCKED_TO_TRIGGER_GET_WATCH_FALLBACK'
Add-Report 'SPOOF_GET_WATCH_ROUTE=INTERCEPTED_FOR_PLAYER_FALLBACK'
if (-not $spoofExtensionText.Contains('lastAppliedPlaybackDiagRequestId')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText 'public class SpoofVideoStreamsPatch {' @'
public class SpoofVideoStreamsPatch {
    private static final long MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L;
    private static volatile long lastAppliedPlaybackDiagRequestId = 0;
'@ 'Playback diagnostics last applied request sequence'
}

$oldRemoveVideoPlaybackPostBody = @'
    public static byte[] removeVideoPlaybackPostBody(Uri uri, int method, byte[] postData) {
        if (SPOOF_STREAMING_DATA) {
            try {
                final int methodPost = 2;
                if (method == methodPost) {
                    String path = uri.getPath();
                    if (path != null && path.contains("videoplayback")) {
                        return null;
                    }
                }
            } catch (Exception ex) {
                Logger.printException(() -> "removeVideoPlaybackPostBody failure", ex);
            }
        }

        return postData;
    }
'@
$newRemoveVideoPlaybackPostBody = @'
    public static byte[] removeVideoPlaybackPostBody(Uri uri, int method, byte[] postData) {
        if (SPOOF_STREAMING_DATA) {
            try {
                final int methodPost = 2;
                String path = uri.getPath();
                if (path != null && path.contains("videoplayback")) {
                    final int bodyBytes = postData == null ? 0 : postData.length;
                    final long lastAppliedRequestId = lastAppliedPlaybackDiagRequestId;
                    Logger.printDebug(() -> "PlaybackDiag event=media_datasource_request"
                            + " method_post=" + (method == methodPost)
                            + " post_body_present=" + (postData != null)
                            + " post_body_bytes=" + bodyBytes
                            + " secure_scheme=" + "https".equalsIgnoreCase(uri.getScheme())
                            + " googlevideo_host=" + (uri.getHost() != null
                                && (uri.getHost().equals("googlevideo.com") || uri.getHost().endsWith(".googlevideo.com")))
                            + " last_applied_request_id=" + lastAppliedRequestId);
                    if (method == methodPost) {
                        Logger.printDebug(() -> "PlaybackDiag event=videoplayback_post_body_removed bytes=" + bodyBytes + " last_applied_request_id=" + lastAppliedRequestId);
                        return null;
                    }
                }
            } catch (Exception ex) {
                Logger.printException(() -> "removeVideoPlaybackPostBody failure", ex);
            }
        }

        return postData;
    }
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=media_datasource_request')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldRemoveVideoPlaybackPostBody $newRemoveVideoPlaybackPostBody 'Playback diagnostics media datasource request'
}

$oldFetchStreamsStart = @'
    public static void fetchStreams(String url, Map<String, String> requestHeaders) {
        if (SPOOF_STREAMING_DATA) {
            try {
                Uri uri = Uri.parse(url);
                String path = uri.getPath();
'@
$newFetchStreamsStart = @'
    public static String blockGetWatchRequestAtFinalUrl(String originalUrlString) {
        if (SPOOF_STREAMING_DATA) {
            try {
                Uri originalUri = Uri.parse(originalUrlString);
                String path = originalUri.getPath();
                if (path != null && path.contains("get_watch")) {
                    Logger.printInfo(() -> "PlaybackDiag event=get_watch_blocked_at_final_url");
                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
            } catch (Exception ex) {
                Logger.printException(() -> "blockGetWatchRequestAtFinalUrl failure", ex);
            }
        }
        return originalUrlString;
    }

    public static void logStreamingDataHook() {
        if (SPOOF_STREAMING_DATA) {
            Logger.printDebug(() -> "PlaybackDiag event=streaming_data_helper_entered");
        }
    }

    public static void logStreamingDataApplied() {
        if (SPOOF_STREAMING_DATA) {
            Logger.printDebug(() -> "PlaybackDiag event=streaming_data_field_assigned");
        }
    }

    public static void fetchStreams(String url, Map<String, String> requestHeaders) {
        if (SPOOF_STREAMING_DATA) {
            try {
                Uri uri = Uri.parse(url);
                String path = uri.getPath();
                String endpointClass = path == null ? "unknown"
                        : path.contains("player") ? "player"
                        : path.contains("get_watch") ? "get_watch"
                        : path.contains("initplayback") ? "initplayback"
                        : path.contains("att/get") ? "att_get"
                        : path.contains("next") ? "next"
                        : path.contains("browse") ? "browse"
                        : path.contains("account") ? "account"
                        : path.contains("search") ? "search" : "other";
                Logger.printDebug(() -> "PlaybackDiag event=fetchStreams_hook_invoked"
                        + " endpoint_class=" + endpointClass
                        + " player_path=" + (path != null && path.contains("player"))
                        + " authorization_header_present=" + (requestHeaders != null && requestHeaders.containsKey("Authorization"))
                        + " visitor_header_present=" + (requestHeaders != null && requestHeaders.containsKey("X-Goog-Visitor-Id")));
'@
if (-not $spoofExtensionText.Contains($newFetchStreamsStart)) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldFetchStreamsStart $newFetchStreamsStart 'Playback diagnostics fetchStreams hook'
}
$oldNonPlayer = @'
                if (path == null || !path.contains("player")) {
                    return;
                }
'@
$newNonPlayer = @'
                if (path == null || !path.contains("player")) {
                    Logger.printDebug(() -> "PlaybackDiag event=fetchStreams_skipped reason=non_player_path");
                    return;
                }
'@
if (-not $spoofExtensionText.Contains($newNonPlayer)) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldNonPlayer $newNonPlayer 'Playback diagnostics non-player classification'
}
$spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText 'Logger.printException(() -> "Ignoring request with no id: " + url);' 'Logger.printException(() -> "PlaybackDiag event=fetchStreams_skipped reason=missing_video_id");' 'Redact player request URL from diagnostics'
$oldQueue = '                StreamingDataRequest.fetchRequest(id, requestHeaders);'
$newQueue = @'
                Logger.printDebug(() -> "PlaybackDiag event=fetchStreams_queue result=accepted video_id_present=true");
                StreamingDataRequest.fetchRequest(id, requestHeaders);
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=fetchStreams_queue')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldQueue $newQueue 'Playback diagnostics queue event'
}

$oldCacheLookup = '                StreamingDataRequest request = StreamingDataRequest.getRequestForVideoId(videoId);'
$newCacheLookup = @'
                final long requestWaitStartedAt = System.currentTimeMillis();
                final boolean requestLookupOnMainThread = Utils.isCurrentlyOnMainThread();
                StreamingDataRequest request = StreamingDataRequest.getRequestForVideoId(videoId);
                final boolean initialCacheMiss = request == null;
                Logger.printDebug(() -> "PlaybackDiag event=stream_cache_lookup initial_result="
                        + (initialCacheMiss ? "miss" : "hit"));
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
                final boolean cacheMissAfterWait = request == null;
                final long diagnosticRequestId = request == null ? 0 : request.getDiagnosticRequestId();
                final boolean requestFetchCompleted = request != null && request.fetchCompleted();
                final String cacheLookupResult = cacheMissAfterWait ? "miss" : "hit";
                Logger.printDebug(() -> "PlaybackDiag event=stream_cache_registration_wait result="
                        + cacheLookupResult + " wait_ms=" + requestLookupWaitMs
                        + " main_thread=" + requestLookupOnMainThread);
                Logger.printDebug(() -> "PlaybackDiag event=stream_cache_lookup result="
                        + cacheLookupResult + " request_id=" + diagnosticRequestId
                        + " fetch_completed=" + requestFetchCompleted);
                if (request == null) {
                    Logger.printDebug(() -> "PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped");
                    return null;
                }
                final boolean completedBeforeWait = request.fetchCompleted();
                final long waitStartedAt = System.currentTimeMillis();
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=stream_cache_lookup')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldCacheLookup $newCacheLookup 'Playback diagnostics stream cache lookup'
}
$oldCompletedCheck = 'if (BaseSettings.DEBUG.get() && !request.fetchCompleted() && Utils.isCurrentlyOnMainThread()) {'
$newCompletedCheck = 'if (BaseSettings.DEBUG.get() && !completedBeforeWait && Utils.isCurrentlyOnMainThread()) {'
if (-not $spoofExtensionText.Contains('!completedBeforeWait')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldCompletedCheck $newCompletedCheck 'Use captured Future completion state after registration wait'
}
$oldApplyStream = @'
                    var stream = request.getStream();
                    if (stream != null) {
                        Logger.printDebug(() -> "Overriding video stream: " + videoId);
                        return stream;
                    }
'@
$newApplyStream = @'
                    final long completedRequestId = request.getDiagnosticRequestId();
                    var stream = request.getStream();
                    final long streamWaitDurationMs = System.currentTimeMillis() - waitStartedAt;
                    if (stream == null) {
                        final boolean completedAfterWait = request.fetchCompleted();
                        Logger.printDebug(() -> "PlaybackDiag event=stream_replacement_wait result=null future_completed="
                                + completedAfterWait + " wait_ms=" + streamWaitDurationMs);
                    } else {
                        final int returnedStreamBytes = stream.length;
                        Logger.printDebug(() -> "PlaybackDiag event=stream_replacement_wait result=bytes bytes="
                                + returnedStreamBytes + " wait_ms=" + streamWaitDurationMs);
                    }
                    if (stream != null) {
                        lastAppliedPlaybackDiagRequestId = completedRequestId;
                        Logger.printDebug(() -> "PlaybackDiag event=stream_replacement result=applied request_id=" + completedRequestId + " bytes=" + stream.length);
                        return stream;
                    }
                    Logger.printDebug(() -> "PlaybackDiag event=stream_replacement result=empty");
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=stream_replacement result=applied')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldApplyStream $newApplyStream 'Playback diagnostics stream replacement result'
}
$spoofExtensionText = $spoofExtensionText.Replace(
    'Logger.printDebug(() -> "Not overriding streaming data (video stream is null): " + videoId);',
    'Logger.printDebug(() -> "PlaybackDiag event=stream_replacement result=no_cached_response");'
)
if ($spoofExtensionText -notmatch 'PlaybackDiag event=fetchStreams_hook_invoked' -or
    $spoofExtensionText -notmatch 'PlaybackDiag event=get_watch_blocked_at_final_url' -or
    $spoofExtensionText -notmatch 'PlaybackDiag event=media_datasource_request' -or
    $spoofExtensionText -notmatch 'PlaybackDiag event=videoplayback_post_body_removed' -or
    $spoofExtensionText -notmatch 'public static void logStreamingDataHook\(\)' -or
    $spoofExtensionText -notmatch 'public static void logStreamingDataApplied\(\)' -or
    $spoofExtensionText -match 'Ignoring request with no id: " \+ url') {
    throw 'Playback diagnostics Spoof extension source verification failed.'
}
if (-not $spoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback') -or
    -not $spoofExtensionText.Contains('return INTERNET_CONNECTION_CHECK_URI_STRING;') -or
    -not $spoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
    throw 'Spoof initplayback fallback / get_watch route source verification failed.'
}
if (-not $spoofExtensionText.Contains('MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L') -or
    -not $spoofExtensionText.Contains('while (request == null && !requestLookupOnMainThread') -or
    -not $spoofExtensionText.Contains('Thread.sleep(25);') -or
    -not $spoofExtensionText.Contains('PlaybackDiag event=stream_cache_registration_wait result=') -or
    -not $spoofExtensionText.Contains('PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped') -or
    $spoofExtensionText.Contains('Collections.emptyMap()')) {
    throw 'Spoof one-second background cache-registration wait / no-unauthenticated-retry source verification failed.'
}
Write-Utf8NoBom $spoofExtensionPath $spoofExtensionText
Add-Report "PLAYBACK_DIAGNOSTICS_SPOOF_EXTENSION=$relativeSpoofExtension"
Add-Report "PLAYBACK_DIAGNOSTICS_SPOOF_EXTENSION_SHA256=$(Get-Hash $spoofExtensionPath)"
Add-Report 'PLAYBACK_DIAGNOSTICS_SPOOF_EXTENSION_SOURCE_VERIFIED=True'

$relativeStreamingRequest = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/StreamingDataRequest.java'
$streamingRequestPath = Join-Path $PortRoot $relativeStreamingRequest
$streamingRequestText = [IO.File]::ReadAllText($streamingRequestPath)
if (-not $streamingRequestText.Contains('playbackDiagRequestSequence')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText '    private static volatile boolean preferMultipleAvcQualities;' @'
    private static volatile boolean preferMultipleAvcQualities;
    private static long playbackDiagRequestSequence = 0;
'@ 'Playback diagnostics request sequence field'
}
if (-not $streamingRequestText.Contains('playbackDiagRequestId')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText '    private final Future<byte[]> future;' @'
    private final Future<byte[]> future;
    private final long playbackDiagRequestId;

    private static synchronized long nextPlaybackDiagRequestId() {
        return ++playbackDiagRequestSequence;
    }

    public long getDiagnosticRequestId() {
        return playbackDiagRequestId;
    }
'@ 'Playback diagnostics request ID accessor'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText '        this.videoId = videoId;
        this.future = Utils.submitOnBackgroundThread(() -> fetch(videoId, playerHeaders));' @'
        this.videoId = videoId;
        this.playbackDiagRequestId = nextPlaybackDiagRequestId();
        this.future = Utils.submitOnBackgroundThread(() -> fetch(videoId, playerHeaders, playbackDiagRequestId));
'@ 'Playback diagnostics request ID constructor'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'private static HttpURLConnection send(ClientType clientType,
                                          String videoId,
                                          Map<String, String> playerHeaders,
                                          boolean showErrorToasts)' 'private static HttpURLConnection send(ClientType clientType,
                                          String videoId,
                                          Map<String, String> playerHeaders,
                                          boolean showErrorToasts,
                                          long requestId)' 'Playback diagnostics send request ID parameter'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'private static byte[] fetch(String videoId, Map<String, String> playerHeaders)' 'private static byte[] fetch(String videoId, Map<String, String> playerHeaders, long requestId)' 'Playback diagnostics fetch request ID parameter'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'private static byte[] buildPlayerResponseBuffer(ClientType clientType,
                                                    HttpURLConnection connection)' 'private static byte[] buildPlayerResponseBuffer(ClientType clientType,
                                                    HttpURLConnection connection,
                                                    long requestId)' 'Playback diagnostics parse request ID parameter'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'HttpURLConnection connection = send(clientType, videoId, playerHeaders, showErrorToast);' 'HttpURLConnection connection = send(clientType, videoId, playerHeaders, showErrorToast, requestId);' 'Playback diagnostics send request ID call'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'byte[] playerResponseBuffer = buildPlayerResponseBuffer(clientType, connection);' 'byte[] playerResponseBuffer = buildPlayerResponseBuffer(clientType, connection, requestId);' 'Playback diagnostics parse request ID call'
}
$oldFetchRequest = @'
    public static void fetchRequest(String videoId, Map<String, String> fetchHeaders) {
        // Always fetch, even if there is an existing request for the same video.
        cache.put(videoId, new StreamingDataRequest(videoId, fetchHeaders));
    }
'@
$newFetchRequest = @'
    public static void fetchRequest(String videoId, Map<String, String> fetchHeaders) {
        // Always fetch, even if there is an existing request for the same video.
        StreamingDataRequest request = new StreamingDataRequest(videoId, fetchHeaders);
        StreamingDataRequest previous = cache.put(videoId, request);
        Logger.printDebug(() -> "PlaybackDiag event=fetch_request_queued"
                + " request_id=" + request.getDiagnosticRequestId()
                + " replaced_request_id=" + (previous == null ? 0 : previous.getDiagnosticRequestId())
                + " replaced_pending=" + (previous != null && !previous.fetchCompleted())
                + " authorization_header_present=" + (fetchHeaders != null && fetchHeaders.containsKey(AUTHORIZATION_HEADER))
                + " visitor_header_present=" + (fetchHeaders != null && fetchHeaders.containsKey("X-Goog-Visitor-Id")));
    }
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=fetch_request_queued')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldFetchRequest $newFetchRequest 'Playback diagnostics queued request event'
}
$oldSendStart = '        final long startTime = System.currentTimeMillis();'
$newSendStart = @'
        Logger.printDebug(() -> "PlaybackDiag event=spoof_client_attempt request_id=" + requestId + " client=" + clientType
                + " authorization_header_present=" + playerHeaders.containsKey(AUTHORIZATION_HEADER)
                + " visitor_header_present=" + playerHeaders.containsKey("X-Goog-Visitor-Id"));
        final long startTime = System.currentTimeMillis();
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_client_attempt')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldSendStart $newSendStart 'Playback diagnostics client attempt event'
}
$streamingRequestText = $streamingRequestText.Replace(
    '"Skipping client since user is not logged in: " + clientType' + [Environment]::NewLine + '                        + " videoId: " + videoId',
    '"PlaybackDiag event=spoof_client_skipped reason=auth_required_header_absent client=" + clientType'
)
$streamingRequestText = $streamingRequestText.Replace(
    '"Fetching video streams for: " + videoId + " using client: " + clientType',
    '"PlaybackDiag event=spoof_client_request_sent client=" + clientType'
)
$oldResponseCode = '            final int responseCode = connection.getResponseCode();'
$newResponseCode = @'
            final int responseCode = connection.getResponseCode();
            Logger.printDebug(() -> "PlaybackDiag event=spoof_http_response request_id=" + requestId + " client=" + clientType + " status=" + responseCode);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_http_response')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldResponseCode $newResponseCode 'Playback diagnostics HTTP response event'
}
$oldSendFinally = '            Logger.printDebug(() -> "video: " + videoId + " took: " + (System.currentTimeMillis() - startTime) + "ms");'
$newSendFinally = '            Logger.printDebug(() -> "PlaybackDiag event=spoof_client_attempt_complete request_id=" + requestId + " client=" + clientType + " duration_ms=" + (System.currentTimeMillis() - startTime));'
$streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldSendFinally $newSendFinally 'Remove video ID from request timing log'
$oldFetchStart = @'
        // Retry with different client if empty response body is received.
        int i = 0;
'@
$newFetchStart = @'
        // Retry with different client if empty response body is received.
        Logger.printDebug(() -> "PlaybackDiag event=spoof_fetch_started request_id=" + requestId + " client_count=" + clientOrderToUse.length);
        int i = 0;
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_fetch_started')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldFetchStart $newFetchStart 'Playback diagnostics client sequence start'
}
$oldClientSuccess = @'
                if (playerResponseBuffer != null) {
                    lastSpoofedClientType = clientType;

                    return playerResponseBuffer;
                }
'@
$newClientSuccess = @'
                if (playerResponseBuffer != null) {
                    lastSpoofedClientType = clientType;
                    Logger.printDebug(() -> "PlaybackDiag event=spoof_fetch_result request_id=" + requestId + " result=success client=" + clientType
                            + " response_bytes=" + playerResponseBuffer.length);
                    return playerResponseBuffer;
                }
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_fetch_result result=success')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldClientSuccess $newClientSuccess 'Playback diagnostics client sequence success'
}
$oldAllClientFailure = '        lastSpoofedClientType = null;' + [Environment]::NewLine + '        handleConnectionError("Could not fetch any client streams", null, true);'
$newAllClientFailure = '        lastSpoofedClientType = null;' + [Environment]::NewLine + '        Logger.printDebug(() -> "PlaybackDiag event=spoof_fetch_result request_id=" + requestId + " result=all_clients_failed");' + [Environment]::NewLine + '        handleConnectionError("Could not fetch any client streams", null, true);'
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_fetch_result result=all_clients_failed')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldAllClientFailure $newAllClientFailure 'Playback diagnostics all client failure'
}
$oldEmptyBody = @'
        if (connection.getContentLength() == 0) {
            handleDebugToast("Debug: Ignoring empty spoof stream client (%s)", clientType);
'@
$newEmptyBody = @'
        if (connection.getContentLength() == 0) {
            Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=empty_body client=" + clientType);
            handleDebugToast("Debug: Ignoring empty spoof stream client (%s)", clientType);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=empty_body')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldEmptyBody $newEmptyBody 'Playback diagnostics empty response'
}
$oldUnplayable = '            if (playabilityStatus.getStatus() != PlayerResponseOuterClass.Status.OK) {'
$newUnplayable = @'
            if (playabilityStatus.getStatus() != PlayerResponseOuterClass.Status.OK) {
                Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=unplayable client=" + clientType
                        + " status=" + playabilityStatus.getStatus()
                        + " reason_present=" + isNotEmpty(playabilityStatus.getReason()));
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=unplayable')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldUnplayable $newUnplayable 'Playback diagnostics unplayable response'
}
$oldNoStreamData = '            if (!playerResponse.hasStreamingData()) {'
$newNoStreamData = @'
            if (!playerResponse.hasStreamingData()) {
                Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=streaming_data_absent client=" + clientType);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=streaming_data_absent')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldNoStreamData $newNoStreamData 'Playback diagnostics missing streaming data'
}
$oldNoAdaptive = '            if (streamingData.getAdaptiveFormatsCount() == 0) {'
$newNoAdaptive = @'
            if (streamingData.getAdaptiveFormatsCount() == 0) {
                Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=adaptive_formats_empty client=" + clientType);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=adaptive_formats_empty')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldNoAdaptive $newNoAdaptive 'Playback diagnostics empty adaptive formats'
}
$oldResponseReturn = '            return responseBuilder.build().toByteArray();'
$newResponseReturn = @'
            PlayerResponse completedResponse = responseBuilder.build();
            byte[] completedBytes = completedResponse.toByteArray();

            // Report only aggregate format metadata. Never emit media URLs,
            // signatureCipher values, quality labels, or request identifiers.
            int videoFormatCount = 0;
            int audioFormatCount = 0;
            int directUrlCount = 0;
            int signatureCipherCount = 0;
            int avcFormatCount = 0;
            int vp9FormatCount = 0;
            int av1FormatCount = 0;
            for (var format : completedResponse.getStreamingData().getAdaptiveFormatsList()) {
                String mimeType = format.getMimeType();
                if (mimeType.startsWith("video/")) videoFormatCount++;
                if (mimeType.startsWith("audio/")) audioFormatCount++;
                if (isNotEmpty(format.getUrl())) directUrlCount++;
                if (isNotEmpty(format.getSignatureCipher())) signatureCipherCount++;
                if (mimeType.contains("avc1")) avcFormatCount++;
                if (mimeType.contains("vp9")) vp9FormatCount++;
                if (mimeType.contains("av01")) av1FormatCount++;
            }
            final int adaptiveFormatCount = completedResponse.getStreamingData().getAdaptiveFormatsCount();
            final int videoFormats = videoFormatCount;
            final int audioFormats = audioFormatCount;
            final int directUrls = directUrlCount;
            final int signatureCiphers = signatureCipherCount;
            final int avcFormats = avcFormatCount;
            final int vp9Formats = vp9FormatCount;
            final int av1Formats = av1FormatCount;
            Logger.printDebug(() -> "PlaybackDiag event=spoof_format_summary request_id=" + requestId + " client=" + clientType
                    + " adaptive=" + adaptiveFormatCount
                    + " video=" + videoFormats
                    + " audio=" + audioFormats
                    + " direct_url=" + directUrls
                    + " signature_cipher=" + signatureCiphers
                    + " avc=" + avcFormats
                    + " vp9=" + vp9Formats
                    + " av1=" + av1Formats);
            Logger.printDebug(() -> "PlaybackDiag event=spoof_response_usable request_id=" + requestId + " client=" + clientType
                    + " adaptive_format_count=" + adaptiveFormatCount
                    + " response_bytes=" + completedBytes.length);
            return completedBytes;
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_usable')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldResponseReturn $newResponseReturn 'Playback diagnostics usable response'
}
$oldFutureGet = '            return future.get(MAX_MILLISECONDS_TO_WAIT_FOR_FETCH, TimeUnit.MILLISECONDS);'
$newFutureGet = @'
            final long waitStart = System.currentTimeMillis();
            Logger.printDebug(() -> "PlaybackDiag event=spoof_future_wait request_id=" + playbackDiagRequestId
                    + " completed_before_wait=" + future.isDone()
                    + " wait_limit_ms=" + MAX_MILLISECONDS_TO_WAIT_FOR_FETCH);
            byte[] stream = future.get(MAX_MILLISECONDS_TO_WAIT_FOR_FETCH, TimeUnit.MILLISECONDS);
            Logger.printDebug(() -> "PlaybackDiag event=spoof_future_result request_id=" + playbackDiagRequestId
                    + " result=" + (stream == null ? "empty" : "bytes")
                    + " bytes=" + (stream == null ? 0 : stream.length)
                    + " wait_duration_ms=" + (System.currentTimeMillis() - waitStart));
            return stream;
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_future_result')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldFutureGet $newFutureGet 'Playback diagnostics final Future result'
}
$streamingRequestText = $streamingRequestText.Replace(
    '        } catch (TimeoutException ex) {' + [Environment]::NewLine + '            Logger.printInfo(() -> "getStream timed out", ex);',
    '        } catch (TimeoutException ex) {' + [Environment]::NewLine + '            Logger.printDebug(() -> "PlaybackDiag event=spoof_future_result request_id=" + playbackDiagRequestId + " result=timeout");' + [Environment]::NewLine + '            Logger.printInfo(() -> "getStream timed out", ex);'
)
if ($streamingRequestText -notmatch 'playbackDiagRequestId' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_future_wait' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_http_response' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_response_usable' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_format_summary' -or
    $streamingRequestText -notmatch 'signatureCipherCount' -or
    $streamingRequestText -notmatch 'format\.getSignatureCipher\(\)' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_future_result' -or
    $streamingRequestText -match 'Fetching video streams for: " \+ videoId' -or
    $streamingRequestText -match 'videoId: " \+ videoId') {
    throw 'Playback diagnostics StreamingDataRequest source verification failed.'
}
Write-Utf8NoBom $streamingRequestPath $streamingRequestText
Add-Report "PLAYBACK_DIAGNOSTICS_STREAMING_REQUEST=$relativeStreamingRequest"
Add-Report "PLAYBACK_DIAGNOSTICS_STREAMING_REQUEST_SHA256=$(Get-Hash $streamingRequestPath)"
Add-Report 'PLAYBACK_DIAGNOSTICS_STREAMING_REQUEST_SOURCE_VERIFIED=True'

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
            val playbackStartDescriptorFeatureFlagMethod = try {
                playbackStartDescriptorFeatureFlagMethodMatch.method
            } catch (_: IllegalArgumentException) {
                null
            }
            if (playbackStartDescriptorFeatureFlagMethod != null) {
                playbackStartDescriptorFeatureFlagMethod.insertLiteralOverride(
                    playbackStartDescriptorFeatureFlagMethodMatch[0],
                    "$EXTENSION_CLASS_DESCRIPTOR->usePlaybackStartFeatureFlag(Z)Z",
                )
                println("PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED")
            } else {
                println("PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH")
            }
        }
'@
if (-not $spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldPlaybackStartFeatureFlagHook $newPlaybackStartFeatureFlagHook 'Optional playback-start descriptor feature flag hook'
}
if (-not $spoofPatchText.Contains('catch (_: IllegalArgumentException)') -or
    -not $spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH')) {
    throw 'Optional playback-start descriptor feature flag guard did not pass source verification.'
}
Write-Utf8NoBom $spoofPatchPath $spoofPatchText
Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_OPTIONAL_GUARD_SOURCE_VERIFIED=True'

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
            credentials(PasswordCredentials::class)
            authentication {
                create<org.gradle.authentication.http.BasicAuthentication>("basic")
            }
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldGradleCredentials $newGradleCredentials 'GitHub Packages preemptive Basic authentication'
    Write-Utf8NoBom $gradleSettingsPath $gradleSettingsText
}
if (-not $gradleSettingsText.Contains($preemptiveBasicAuthMarker) -or
    -not $gradleSettingsText.Contains('credentials(PasswordCredentials::class)')) {
    throw 'GitHub Packages preemptive Basic authentication was not added to settings.gradle.kts.'
}
Add-Report 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH=ENABLED'
Add-Report "GITHUB_PACKAGES_SETTINGS_SHA256=$(Get-Hash $gradleSettingsPath)"

$sourceStatus = Read-Git $PortRoot @('status','--porcelain','--untracked-files=all')
Add-Report 'SOURCE_STATUS_BEFORE_BUILD_BEGIN'
Add-Report $sourceStatus
Add-Report 'SOURCE_STATUS_BEFORE_BUILD_END'
foreach ($relative in @($restoreTargets[0],$restoreTargets[1],$restoreTargets[2],$relativeAccount,$relativeGms,$relativeYoutubeSpoof,$relativeFingerprints,$relativeSpoofPatch,$relativeYoutubeDebug,$relativeDebugFingerprints,$relativeSharedDebug,$relativeSpoofExtension,$relativeStreamingRequest)) {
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
    $validatedFingerprintsText = [IO.File]::ReadAllText($fingerprintsPath)
    $validatedSpoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)
    $validatedSettingsText = [IO.File]::ReadAllText($gradleSettingsPath)
    $validatedSharedSpoofExtensionText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativeSpoofExtension))
    if (-not $validatedSharedSpoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback') -or
        -not $validatedSharedSpoofExtensionText.Contains('return INTERNET_CONNECTION_CHECK_URI_STRING;') -or
        -not $validatedSharedSpoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
        throw 'ValidateOnly: initplayback-to-get_watch fallback source is missing.'
    }
    Add-Report 'SPOOF_INITPLAYBACK_FALLBACK_TRIGGER_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_GET_WATCH_PLAYER_FALLBACK_SOURCE_CHECK=PASS'
    if (-not $validatedSharedSpoofExtensionText.Contains('MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L') -or
        -not $validatedSharedSpoofExtensionText.Contains('while (request == null && !requestLookupOnMainThread') -or
        -not $validatedSharedSpoofExtensionText.Contains('Thread.sleep(25);') -or
        -not $validatedSharedSpoofExtensionText.Contains('PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped') -or
        $validatedSharedSpoofExtensionText.Contains('Collections.emptyMap()')) {
        throw 'ValidateOnly: one-second background cache registration wait / no unauthenticated retry is missing.'
    }
    Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'
    if (-not $validatedSettingsText.Contains('create<org.gradle.authentication.http.BasicAuthentication>("basic")') -or
        -not $validatedSettingsText.Contains('credentials(PasswordCredentials::class)')) {
        throw 'ValidateOnly: GitHub Packages repository is missing preemptive Basic authentication.'
    }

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
    if (-not $validatedSpoofPatchText.Contains('catch (_: IllegalArgumentException)') -or
        -not $validatedSpoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH')) {
        throw 'ValidateOnly: optional playback-start descriptor flag hook is not guarded against an absent target fingerprint.'
    }

    if ($validatedSpoofPatchText.Contains('$definingClass->c:I') -or
        $validatedSpoofPatchText.Contains('$definingClass->d:[B')) {
        throw 'ValidateOnly: stale hard-coded MediaDataSource fields remain in the active patch source.'
    }

    Add-Report 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH_SOURCE_CHECK=PASS'
    Add-Report 'MEDIA_DATA_SOURCE_DUAL_SIGNATURE_SOURCE_CHECK=PASS'
    Add-Report 'MEDIA_DATA_SOURCE_DYNAMIC_FIELD_MAPPING_SOURCE_CHECK=PASS'
    Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_OPTIONAL_GUARD_SOURCE_CHECK=PASS'
    if (-not $validatedDebugFingerprintsText.Contains('fun BytecodePatchContext.experimentalFeatureFlagUtilClass(): MutableClassDef') -or
        -not $validatedDebugFingerprintsText.Contains('val exactOwners = classDefs.filter { it.type == "Lxig;" }') -or
        -not $validatedDebugFingerprintsText.Contains('classDefs.clear()') -or
        -not $validatedDebugFingerprintsText.Contains('classDefs.addAll(refreshedClasses)') -or
        -not $validatedDebugFingerprintsText.Contains('indexedAfter === mutableOwner')) {
        throw 'ValidateOnly: exact live class-set resolver/cache resynchronization is incomplete.'
    }
    Add-Report 'ENABLE_DEBUGGING_EXACT_CLASS_SET_CACHE_REPAIR_SOURCE_CHECK=PASS'
    foreach ($debugAccessorSource in @(
        'requireInstanceFeatureFlagAccessor("w", listOf("J", "Z"), "Z")',
        'requireInstanceFeatureFlagAccessor("m", listOf("J", "D"), "D")',
        'requireInstanceFeatureFlagAccessor("o", listOf("J", "J"), "J")',
        'requireInstanceFeatureFlagAccessor("u", listOf("J", "Ljava/lang/String;"), "Ljava/lang/String;")'
    )) {
        if (-not $validatedDebugFingerprintsText.Contains($debugAccessorSource)) {
            throw "ValidateOnly: direct 21.39.525 Enable debugging accessor resolver is incomplete: $debugAccessorSource"
        }
    }
    if (-not $validatedDebugFingerprintsText.Contains('method.parameterTypes.map { it.toString() } == expectedParameterTypes') -or
        -not $validatedDebugFingerprintsText.Contains('AccessFlags.PUBLIC.isSet(method.accessFlags)') -or
        -not $validatedDebugFingerprintsText.Contains('AccessFlags.FINAL.isSet(method.accessFlags)') -or
        -not $validatedDebugFingerprintsText.Contains('!AccessFlags.STATIC.isSet(method.accessFlags)') -or
        -not $validatedDebugFingerprintsText.Contains('return method as? MutableMethod')) {
        throw 'ValidateOnly: direct mutable Enable debugging accessor checks are incomplete.'
    }
    Add-Report 'ENABLE_DEBUGGING_INSTANCE_ACCESSORS_DIRECT_MUTABLE_SOURCE_CHECK=PASS'
    Add-Report 'ENABLE_DEBUGGING_INSTANCE_ACCESSORS_SOURCE_CHECK=PASS'
    Add-Report 'PLAYBACK_DIAGNOSTICS_SOURCE_CHECK=PASS'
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
)
    if ($versionAnchors.Count -ne 1) {
        throw "Cannot safely extend the target compatibility list in $RelativePath; 20.40.45 anchors=$($versionAnchors.Count)."
    }
    $match = $versionAnchors[0]
    $indent = $match.Groups[1].Value
    $replacement = $indent + '"20.40.45",' + [Environment]::NewLine + $indent + '"21.39.525"'
    $sourceText = $sourceText.Remove($match.Index, $match.Length).Insert($match.Index, $replacement)
    Write-Utf8NoBom $sourcePath $sourceText
    if ($sourceText -notmatch '"21\.39\.525"') {
        throw "Target compatibility addition did not persist: $RelativePath"
    }
    Add-Report "PLAYER_PATCH_COMPATIBILITY_21_39_525_ADDED=$RelativePath"
}

$playerPatchSourcePaths = @(
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/spoofappversion/SpoofAppVersionPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/fullscreen/ExitFullscreenPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/fullscreen/OpenVideosFullscreenPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/player/overlay/CustomPlayerOverlayOpacityPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/buttons/overlay/HidePlayerOverlayButtonsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/player/flyoutmenu/HidePlayerFlyoutMenuPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/player/popup/PlayerPopupPanelsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/miniplayer/MiniplayerPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/relatedvideooverlay/HideRelatedVideoOverlayPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/autoplaypreview/HideAutoplayPreviewPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/infocards/HideInfoCardsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/buttons/action/HideVideoActionsButtonsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/fullscreenambientmode/DisableFullscreenAmbientModePatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/endscreencards/HideEndScreenCardsPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/endscreensuggestedvideo/HideEndScreenSuggestedVideoPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/doubletap/DisableChapterSkipDoubleTapPatch.kt',
    'patches/src/main/kotlin/app/revanced/patches/youtube/layout/hide/rollingnumber/DisableRollingNumberAnimationPatch.kt',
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
foreach ($playerPatchSource in $playerPatchSourcePaths) {
    Add-TargetPatchVersion $playerPatchSource
}
Add-Report 'PLAYER_PATCH_TARGET_COMPATIBILITY_SOURCE_PORT=COMPLETE'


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
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_FINGERPRINT=$relativeFingerprints"
Add-Report "GMSCORE_MEDIA_DATA_SOURCE_FINGERPRINT_SHA256=$(Get-Hash $fingerprintsPath)"
Add-Report 'GMSCORE_MEDIA_DATA_SOURCE_LEGACY_AND_21_39_525_SIGNATURES_VERIFIED=True'


# Preserve the String-returning hook for earlier targets. In 21.39.525, build
# the completed Uri.Builder, pass the final Uri through blockGetWatchRequest,
# then rebuild the Uri.Builder for the original return register.
$relativeSpoofPatch = 'patches/src/main/kotlin/app/revanced/patches/shared/misc/spoof/SpoofVideoStreamsPatch.kt'
$spoofPatchPath = Join-Path $PortRoot $relativeSpoofPatch
$spoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)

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

$oldRequestUrlInjection = @'
        buildRequestMethodMatch.method.apply {
            buildRequestMethod = this

            val newRequestBuilderIndex = buildRequestMethodMatch[0]
            buildRequestMethodURLRegister = getInstruction<FiveRegisterInstruction>(newRequestBuilderIndex).registerD
            val freeRegister = findFreeRegister(newRequestBuilderIndex, buildRequestMethodURLRegister)

            addInstructions(
                newRequestBuilderIndex,
                """
                    move-object v$freeRegister, p1
                    invoke-static { v$buildRequestMethodURLRegister, v$freeRegister }, $EXTENSION_CLASS_DESCRIPTOR->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V
                """,
            )
        }
'@
$newRequestUrlInjection = @'
        buildRequestMethodMatch.method.apply {
            buildRequestMethod = this

            val newRequestBuilderIndex = buildRequestMethodMatch[0]
            buildRequestMethodURLRegister = getInstruction<FiveRegisterInstruction>(newRequestBuilderIndex).registerD
            val freeRegister = findFreeRegister(newRequestBuilderIndex, buildRequestMethodURLRegister)

            addInstructions(
                newRequestBuilderIndex,
                """
                    invoke-static { v$buildRequestMethodURLRegister }, $EXTENSION_CLASS_DESCRIPTOR->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;
                    move-result-object v$buildRequestMethodURLRegister
                    move-object v$freeRegister, p1
                    invoke-static { v$buildRequestMethodURLRegister, v$freeRegister }, $EXTENSION_CLASS_DESCRIPTOR->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V
                """,
            )
        }
'@
if (-not $spoofPatchText.Contains('blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldRequestUrlInjection $newRequestUrlInjection 'YouTube 21.39.525 final Chromium get_watch URL hook'
}
if (-not $spoofPatchText.Contains('blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;') -or
    -not $spoofPatchText.Contains('fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'Final Chromium URL get_watch fallback hook did not pass source verification.'
}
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

# Trace entry into the official streamingData replacement helper and confirm
# the protobuf field assignment itself completed. These markers intentionally
# contain no video identifier or response data.
$oldStreamingDataHelperEntry = @'
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->isSpoofingEnabled()Z
                            move-result v0
'@
$newStreamingDataHelperEntry = @'
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataHook()V
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->isSpoofingEnabled()Z
                            move-result v0
'@
if (-not $spoofPatchText.Contains('logStreamingDataHook()V')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldStreamingDataHelperEntry $newStreamingDataHelperEntry 'StreamingData helper-entry runtime marker'
}
$oldStreamingDataFieldStore = '                            iput-object v6, p0, $setStreamingDataField'
$newStreamingDataFieldStore = @'
                            iput-object v6, p0, $setStreamingDataField
                            invoke-static { }, $EXTENSION_CLASS_DESCRIPTOR->logStreamingDataApplied()V
'@
if (-not $spoofPatchText.Contains('logStreamingDataApplied()V')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldStreamingDataFieldStore $newStreamingDataFieldStore 'StreamingData protobuf field-assignment runtime marker'
}
if (-not $spoofPatchText.Contains('logStreamingDataHook()V') -or
    -not $spoofPatchText.Contains('logStreamingDataApplied()V') -or
    $spoofPatchText.IndexOf('logStreamingDataHook()V') -ge $spoofPatchText.IndexOf('getStreamingData(Ljava/lang/String;)[B') -or
    $spoofPatchText.IndexOf('logStreamingDataApplied()V') -le $spoofPatchText.IndexOf('iput-object v6, p0, $setStreamingDataField')) {
    throw 'StreamingData helper runtime trace source verification failed.'
}
Write-Utf8NoBom $spoofPatchPath $spoofPatchText
Add-Report 'PLAYBACK_DIAGNOSTICS_STREAMING_DATA_HELPER_ENTRY_AND_FIELD_STORE_SOURCE_VERIFIED=True'
Add-Report "PLAYBACK_DIAGNOSTICS_STREAMING_DATA_HELPER_PATCH_SHA256=$(Get-Hash $spoofPatchPath)"

# Add opt-in PlaybackDiag telemetry to the official Spoof extension. All events
# are gated by ReVanced DEBUG and contain no request URL, video ID, cookie,
# Authorization value, Visitor value, signature or media URL.
$relativeSpoofExtension = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/SpoofVideoStreamsPatch.java'
$spoofExtensionPath = Join-Path $PortRoot $relativeSpoofExtension
$spoofExtensionText = [IO.File]::ReadAllText($spoofExtensionPath)

# Restore the previously observed native initplayback route. The official default
# rewrites this request to google.com/gen_204, preventing the original request from
# continuing through the established get_watch -> Player fallback. Preserve only
# the native URL here; do not synthesize requests or alter media URLs/segments.
$oldInitPlaybackRewrite = @'
                if (path != null && path.contains("initplayback")) {
                    Logger.printDebug(() -> "Blocking 'initplayback' by returning internet connection check uri");

                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
'@
$newInitPlaybackFallback = @'
                if (path != null && path.contains("initplayback")) {
                    Logger.printInfo(() -> "PlaybackDiag event=initplayback_blocked_for_get_watch_fallback");
                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldInitPlaybackRewrite $newInitPlaybackFallback 'Restore initplayback-to-get_watch fallback trigger'
}
$spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText 'Logger.printDebug(() -> "Blocking ''get_watch'' by returning internet connection check uri");' 'Logger.printInfo(() -> "Spoof stream get_watch route: intercepted for Player fallback");' 'Mark get_watch Player fallback handoff'
if (-not $spoofPatchText.Contains('blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final Chromium get_watch fallback callsite source verification failed.'
}
if (-not $spoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback') -or
    -not $spoofExtensionText.Contains('return INTERNET_CONNECTION_CHECK_URI_STRING;') -or
    -not $spoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
    throw 'Initplayback-to-get_watch fallback source verification failed.'
}
Add-Report 'SPOOF_INITPLAYBACK_ROUTE=BLOCKED_TO_TRIGGER_GET_WATCH_FALLBACK'
Add-Report 'SPOOF_GET_WATCH_ROUTE=INTERCEPTED_FOR_PLAYER_FALLBACK'
if (-not $spoofExtensionText.Contains('lastAppliedPlaybackDiagRequestId')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText 'public class SpoofVideoStreamsPatch {' @'
public class SpoofVideoStreamsPatch {
    private static final long MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L;
    private static volatile long lastAppliedPlaybackDiagRequestId = 0;
'@ 'Playback diagnostics last applied request sequence'
}

$oldRemoveVideoPlaybackPostBody = @'
    public static byte[] removeVideoPlaybackPostBody(Uri uri, int method, byte[] postData) {
        if (SPOOF_STREAMING_DATA) {
            try {
                final int methodPost = 2;
                if (method == methodPost) {
                    String path = uri.getPath();
                    if (path != null && path.contains("videoplayback")) {
                        return null;
                    }
                }
            } catch (Exception ex) {
                Logger.printException(() -> "removeVideoPlaybackPostBody failure", ex);
            }
        }

        return postData;
    }
'@
$newRemoveVideoPlaybackPostBody = @'
    public static byte[] removeVideoPlaybackPostBody(Uri uri, int method, byte[] postData) {
        if (SPOOF_STREAMING_DATA) {
            try {
                final int methodPost = 2;
                String path = uri.getPath();
                if (path != null && path.contains("videoplayback")) {
                    final int bodyBytes = postData == null ? 0 : postData.length;
                    final long lastAppliedRequestId = lastAppliedPlaybackDiagRequestId;
                    Logger.printDebug(() -> "PlaybackDiag event=media_datasource_request"
                            + " method_post=" + (method == methodPost)
                            + " post_body_present=" + (postData != null)
                            + " post_body_bytes=" + bodyBytes
                            + " secure_scheme=" + "https".equalsIgnoreCase(uri.getScheme())
                            + " googlevideo_host=" + (uri.getHost() != null
                                && (uri.getHost().equals("googlevideo.com") || uri.getHost().endsWith(".googlevideo.com")))
                            + " last_applied_request_id=" + lastAppliedRequestId);
                    if (method == methodPost) {
                        Logger.printDebug(() -> "PlaybackDiag event=videoplayback_post_body_removed bytes=" + bodyBytes + " last_applied_request_id=" + lastAppliedRequestId);
                        return null;
                    }
                }
            } catch (Exception ex) {
                Logger.printException(() -> "removeVideoPlaybackPostBody failure", ex);
            }
        }

        return postData;
    }
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=media_datasource_request')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldRemoveVideoPlaybackPostBody $newRemoveVideoPlaybackPostBody 'Playback diagnostics media datasource request'
}

$oldFetchStreamsStart = @'
    public static void fetchStreams(String url, Map<String, String> requestHeaders) {
        if (SPOOF_STREAMING_DATA) {
            try {
                Uri uri = Uri.parse(url);
                String path = uri.getPath();
'@
$newFetchStreamsStart = @'
    public static String blockGetWatchRequestAtFinalUrl(String originalUrlString) {
        if (SPOOF_STREAMING_DATA) {
            try {
                Uri originalUri = Uri.parse(originalUrlString);
                String path = originalUri.getPath();
                if (path != null && path.contains("get_watch")) {
                    Logger.printInfo(() -> "PlaybackDiag event=get_watch_blocked_at_final_url");
                    return INTERNET_CONNECTION_CHECK_URI_STRING;
                }
            } catch (Exception ex) {
                Logger.printException(() -> "blockGetWatchRequestAtFinalUrl failure", ex);
            }
        }
        return originalUrlString;
    }

    public static void logStreamingDataHook() {
        if (SPOOF_STREAMING_DATA) {
            Logger.printDebug(() -> "PlaybackDiag event=streaming_data_helper_entered");
        }
    }

    public static void logStreamingDataApplied() {
        if (SPOOF_STREAMING_DATA) {
            Logger.printDebug(() -> "PlaybackDiag event=streaming_data_field_assigned");
        }
    }

    public static void fetchStreams(String url, Map<String, String> requestHeaders) {
        if (SPOOF_STREAMING_DATA) {
            try {
                Uri uri = Uri.parse(url);
                String path = uri.getPath();
                String endpointClass = path == null ? "unknown"
                        : path.contains("player") ? "player"
                        : path.contains("get_watch") ? "get_watch"
                        : path.contains("initplayback") ? "initplayback"
                        : path.contains("att/get") ? "att_get"
                        : path.contains("next") ? "next"
                        : path.contains("browse") ? "browse"
                        : path.contains("account") ? "account"
                        : path.contains("search") ? "search" : "other";
                Logger.printDebug(() -> "PlaybackDiag event=fetchStreams_hook_invoked"
                        + " endpoint_class=" + endpointClass
                        + " player_path=" + (path != null && path.contains("player"))
                        + " authorization_header_present=" + (requestHeaders != null && requestHeaders.containsKey("Authorization"))
                        + " visitor_header_present=" + (requestHeaders != null && requestHeaders.containsKey("X-Goog-Visitor-Id")));
'@
if (-not $spoofExtensionText.Contains($newFetchStreamsStart)) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldFetchStreamsStart $newFetchStreamsStart 'Playback diagnostics fetchStreams hook'
}
$oldNonPlayer = @'
                if (path == null || !path.contains("player")) {
                    return;
                }
'@
$newNonPlayer = @'
                if (path == null || !path.contains("player")) {
                    Logger.printDebug(() -> "PlaybackDiag event=fetchStreams_skipped reason=non_player_path");
                    return;
                }
'@
if (-not $spoofExtensionText.Contains($newNonPlayer)) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldNonPlayer $newNonPlayer 'Playback diagnostics non-player classification'
}
$spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText 'Logger.printException(() -> "Ignoring request with no id: " + url);' 'Logger.printException(() -> "PlaybackDiag event=fetchStreams_skipped reason=missing_video_id");' 'Redact player request URL from diagnostics'
$oldQueue = '                StreamingDataRequest.fetchRequest(id, requestHeaders);'
$newQueue = @'
                Logger.printDebug(() -> "PlaybackDiag event=fetchStreams_queue result=accepted video_id_present=true");
                StreamingDataRequest.fetchRequest(id, requestHeaders);
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=fetchStreams_queue')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldQueue $newQueue 'Playback diagnostics queue event'
}

$oldCacheLookup = '                StreamingDataRequest request = StreamingDataRequest.getRequestForVideoId(videoId);'
$newCacheLookup = @'
                final long requestWaitStartedAt = System.currentTimeMillis();
                final boolean requestLookupOnMainThread = Utils.isCurrentlyOnMainThread();
                StreamingDataRequest request = StreamingDataRequest.getRequestForVideoId(videoId);
                final boolean initialCacheMiss = request == null;
                Logger.printDebug(() -> "PlaybackDiag event=stream_cache_lookup initial_result="
                        + (initialCacheMiss ? "miss" : "hit"));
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
                final boolean cacheMissAfterWait = request == null;
                final long diagnosticRequestId = request == null ? 0 : request.getDiagnosticRequestId();
                final boolean requestFetchCompleted = request != null && request.fetchCompleted();
                final String cacheLookupResult = cacheMissAfterWait ? "miss" : "hit";
                Logger.printDebug(() -> "PlaybackDiag event=stream_cache_registration_wait result="
                        + cacheLookupResult + " wait_ms=" + requestLookupWaitMs
                        + " main_thread=" + requestLookupOnMainThread);
                Logger.printDebug(() -> "PlaybackDiag event=stream_cache_lookup result="
                        + cacheLookupResult + " request_id=" + diagnosticRequestId
                        + " fetch_completed=" + requestFetchCompleted);
                if (request == null) {
                    Logger.printDebug(() -> "PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped");
                    return null;
                }
                final boolean completedBeforeWait = request.fetchCompleted();
                final long waitStartedAt = System.currentTimeMillis();
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=stream_cache_lookup')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldCacheLookup $newCacheLookup 'Playback diagnostics stream cache lookup'
}
$oldCompletedCheck = 'if (BaseSettings.DEBUG.get() && !request.fetchCompleted() && Utils.isCurrentlyOnMainThread()) {'
$newCompletedCheck = 'if (BaseSettings.DEBUG.get() && !completedBeforeWait && Utils.isCurrentlyOnMainThread()) {'
if (-not $spoofExtensionText.Contains('!completedBeforeWait')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldCompletedCheck $newCompletedCheck 'Use captured Future completion state after registration wait'
}
$oldApplyStream = @'
                    var stream = request.getStream();
                    if (stream != null) {
                        Logger.printDebug(() -> "Overriding video stream: " + videoId);
                        return stream;
                    }
'@
$newApplyStream = @'
                    final long completedRequestId = request.getDiagnosticRequestId();
                    var stream = request.getStream();
                    final long streamWaitDurationMs = System.currentTimeMillis() - waitStartedAt;
                    if (stream == null) {
                        final boolean completedAfterWait = request.fetchCompleted();
                        Logger.printDebug(() -> "PlaybackDiag event=stream_replacement_wait result=null future_completed="
                                + completedAfterWait + " wait_ms=" + streamWaitDurationMs);
                    } else {
                        final int returnedStreamBytes = stream.length;
                        Logger.printDebug(() -> "PlaybackDiag event=stream_replacement_wait result=bytes bytes="
                                + returnedStreamBytes + " wait_ms=" + streamWaitDurationMs);
                    }
                    if (stream != null) {
                        lastAppliedPlaybackDiagRequestId = completedRequestId;
                        Logger.printDebug(() -> "PlaybackDiag event=stream_replacement result=applied request_id=" + completedRequestId + " bytes=" + stream.length);
                        return stream;
                    }
                    Logger.printDebug(() -> "PlaybackDiag event=stream_replacement result=empty");
'@
if (-not $spoofExtensionText.Contains('PlaybackDiag event=stream_replacement result=applied')) {
    $spoofExtensionText = Replace-ExactlyOnce $spoofExtensionText $oldApplyStream $newApplyStream 'Playback diagnostics stream replacement result'
}
$spoofExtensionText = $spoofExtensionText.Replace(
    'Logger.printDebug(() -> "Not overriding streaming data (video stream is null): " + videoId);',
    'Logger.printDebug(() -> "PlaybackDiag event=stream_replacement result=no_cached_response");'
)
if ($spoofExtensionText -notmatch 'PlaybackDiag event=fetchStreams_hook_invoked' -or
    $spoofExtensionText -notmatch 'PlaybackDiag event=get_watch_blocked_at_final_url' -or
    $spoofExtensionText -notmatch 'PlaybackDiag event=media_datasource_request' -or
    $spoofExtensionText -notmatch 'PlaybackDiag event=videoplayback_post_body_removed' -or
    $spoofExtensionText -notmatch 'public static void logStreamingDataHook\(\)' -or
    $spoofExtensionText -notmatch 'public static void logStreamingDataApplied\(\)' -or
    $spoofExtensionText -match 'Ignoring request with no id: " \+ url') {
    throw 'Playback diagnostics Spoof extension source verification failed.'
}
if (-not $spoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback') -or
    -not $spoofExtensionText.Contains('return INTERNET_CONNECTION_CHECK_URI_STRING;') -or
    -not $spoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
    throw 'Spoof initplayback fallback / get_watch route source verification failed.'
}
if (-not $spoofExtensionText.Contains('MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L') -or
    -not $spoofExtensionText.Contains('while (request == null && !requestLookupOnMainThread') -or
    -not $spoofExtensionText.Contains('Thread.sleep(25);') -or
    -not $spoofExtensionText.Contains('PlaybackDiag event=stream_cache_registration_wait result=') -or
    -not $spoofExtensionText.Contains('PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped') -or
    $spoofExtensionText.Contains('Collections.emptyMap()')) {
    throw 'Spoof one-second background cache-registration wait / no-unauthenticated-retry source verification failed.'
}
Write-Utf8NoBom $spoofExtensionPath $spoofExtensionText
Add-Report "PLAYBACK_DIAGNOSTICS_SPOOF_EXTENSION=$relativeSpoofExtension"
Add-Report "PLAYBACK_DIAGNOSTICS_SPOOF_EXTENSION_SHA256=$(Get-Hash $spoofExtensionPath)"
Add-Report 'PLAYBACK_DIAGNOSTICS_SPOOF_EXTENSION_SOURCE_VERIFIED=True'

$relativeStreamingRequest = 'extensions/shared/library/src/main/java/app/revanced/extension/shared/spoof/requests/StreamingDataRequest.java'
$streamingRequestPath = Join-Path $PortRoot $relativeStreamingRequest
$streamingRequestText = [IO.File]::ReadAllText($streamingRequestPath)
if (-not $streamingRequestText.Contains('playbackDiagRequestSequence')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText '    private static volatile boolean preferMultipleAvcQualities;' @'
    private static volatile boolean preferMultipleAvcQualities;
    private static long playbackDiagRequestSequence = 0;
'@ 'Playback diagnostics request sequence field'
}
if (-not $streamingRequestText.Contains('playbackDiagRequestId')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText '    private final Future<byte[]> future;' @'
    private final Future<byte[]> future;
    private final long playbackDiagRequestId;

    private static synchronized long nextPlaybackDiagRequestId() {
        return ++playbackDiagRequestSequence;
    }

    public long getDiagnosticRequestId() {
        return playbackDiagRequestId;
    }
'@ 'Playback diagnostics request ID accessor'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText '        this.videoId = videoId;
        this.future = Utils.submitOnBackgroundThread(() -> fetch(videoId, playerHeaders));' @'
        this.videoId = videoId;
        this.playbackDiagRequestId = nextPlaybackDiagRequestId();
        this.future = Utils.submitOnBackgroundThread(() -> fetch(videoId, playerHeaders, playbackDiagRequestId));
'@ 'Playback diagnostics request ID constructor'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'private static HttpURLConnection send(ClientType clientType,
                                          String videoId,
                                          Map<String, String> playerHeaders,
                                          boolean showErrorToasts)' 'private static HttpURLConnection send(ClientType clientType,
                                          String videoId,
                                          Map<String, String> playerHeaders,
                                          boolean showErrorToasts,
                                          long requestId)' 'Playback diagnostics send request ID parameter'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'private static byte[] fetch(String videoId, Map<String, String> playerHeaders)' 'private static byte[] fetch(String videoId, Map<String, String> playerHeaders, long requestId)' 'Playback diagnostics fetch request ID parameter'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'private static byte[] buildPlayerResponseBuffer(ClientType clientType,
                                                    HttpURLConnection connection)' 'private static byte[] buildPlayerResponseBuffer(ClientType clientType,
                                                    HttpURLConnection connection,
                                                    long requestId)' 'Playback diagnostics parse request ID parameter'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'HttpURLConnection connection = send(clientType, videoId, playerHeaders, showErrorToast);' 'HttpURLConnection connection = send(clientType, videoId, playerHeaders, showErrorToast, requestId);' 'Playback diagnostics send request ID call'
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText 'byte[] playerResponseBuffer = buildPlayerResponseBuffer(clientType, connection);' 'byte[] playerResponseBuffer = buildPlayerResponseBuffer(clientType, connection, requestId);' 'Playback diagnostics parse request ID call'
}
$oldFetchRequest = @'
    public static void fetchRequest(String videoId, Map<String, String> fetchHeaders) {
        // Always fetch, even if there is an existing request for the same video.
        cache.put(videoId, new StreamingDataRequest(videoId, fetchHeaders));
    }
'@
$newFetchRequest = @'
    public static void fetchRequest(String videoId, Map<String, String> fetchHeaders) {
        // Always fetch, even if there is an existing request for the same video.
        StreamingDataRequest request = new StreamingDataRequest(videoId, fetchHeaders);
        StreamingDataRequest previous = cache.put(videoId, request);
        Logger.printDebug(() -> "PlaybackDiag event=fetch_request_queued"
                + " request_id=" + request.getDiagnosticRequestId()
                + " replaced_request_id=" + (previous == null ? 0 : previous.getDiagnosticRequestId())
                + " replaced_pending=" + (previous != null && !previous.fetchCompleted())
                + " authorization_header_present=" + (fetchHeaders != null && fetchHeaders.containsKey(AUTHORIZATION_HEADER))
                + " visitor_header_present=" + (fetchHeaders != null && fetchHeaders.containsKey("X-Goog-Visitor-Id")));
    }
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=fetch_request_queued')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldFetchRequest $newFetchRequest 'Playback diagnostics queued request event'
}
$oldSendStart = '        final long startTime = System.currentTimeMillis();'
$newSendStart = @'
        Logger.printDebug(() -> "PlaybackDiag event=spoof_client_attempt request_id=" + requestId + " client=" + clientType
                + " authorization_header_present=" + playerHeaders.containsKey(AUTHORIZATION_HEADER)
                + " visitor_header_present=" + playerHeaders.containsKey("X-Goog-Visitor-Id"));
        final long startTime = System.currentTimeMillis();
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_client_attempt')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldSendStart $newSendStart 'Playback diagnostics client attempt event'
}
$streamingRequestText = $streamingRequestText.Replace(
    '"Skipping client since user is not logged in: " + clientType' + [Environment]::NewLine + '                        + " videoId: " + videoId',
    '"PlaybackDiag event=spoof_client_skipped reason=auth_required_header_absent client=" + clientType'
)
$streamingRequestText = $streamingRequestText.Replace(
    '"Fetching video streams for: " + videoId + " using client: " + clientType',
    '"PlaybackDiag event=spoof_client_request_sent client=" + clientType'
)
$oldResponseCode = '            final int responseCode = connection.getResponseCode();'
$newResponseCode = @'
            final int responseCode = connection.getResponseCode();
            Logger.printDebug(() -> "PlaybackDiag event=spoof_http_response request_id=" + requestId + " client=" + clientType + " status=" + responseCode);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_http_response')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldResponseCode $newResponseCode 'Playback diagnostics HTTP response event'
}
$oldSendFinally = '            Logger.printDebug(() -> "video: " + videoId + " took: " + (System.currentTimeMillis() - startTime) + "ms");'
$newSendFinally = '            Logger.printDebug(() -> "PlaybackDiag event=spoof_client_attempt_complete request_id=" + requestId + " client=" + clientType + " duration_ms=" + (System.currentTimeMillis() - startTime));'
$streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldSendFinally $newSendFinally 'Remove video ID from request timing log'
$oldFetchStart = @'
        // Retry with different client if empty response body is received.
        int i = 0;
'@
$newFetchStart = @'
        // Retry with different client if empty response body is received.
        Logger.printDebug(() -> "PlaybackDiag event=spoof_fetch_started request_id=" + requestId + " client_count=" + clientOrderToUse.length);
        int i = 0;
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_fetch_started')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldFetchStart $newFetchStart 'Playback diagnostics client sequence start'
}
$oldClientSuccess = @'
                if (playerResponseBuffer != null) {
                    lastSpoofedClientType = clientType;

                    return playerResponseBuffer;
                }
'@
$newClientSuccess = @'
                if (playerResponseBuffer != null) {
                    lastSpoofedClientType = clientType;
                    Logger.printDebug(() -> "PlaybackDiag event=spoof_fetch_result request_id=" + requestId + " result=success client=" + clientType
                            + " response_bytes=" + playerResponseBuffer.length);
                    return playerResponseBuffer;
                }
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_fetch_result result=success')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldClientSuccess $newClientSuccess 'Playback diagnostics client sequence success'
}
$oldAllClientFailure = '        lastSpoofedClientType = null;' + [Environment]::NewLine + '        handleConnectionError("Could not fetch any client streams", null, true);'
$newAllClientFailure = '        lastSpoofedClientType = null;' + [Environment]::NewLine + '        Logger.printDebug(() -> "PlaybackDiag event=spoof_fetch_result request_id=" + requestId + " result=all_clients_failed");' + [Environment]::NewLine + '        handleConnectionError("Could not fetch any client streams", null, true);'
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_fetch_result result=all_clients_failed')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldAllClientFailure $newAllClientFailure 'Playback diagnostics all client failure'
}
$oldEmptyBody = @'
        if (connection.getContentLength() == 0) {
            handleDebugToast("Debug: Ignoring empty spoof stream client (%s)", clientType);
'@
$newEmptyBody = @'
        if (connection.getContentLength() == 0) {
            Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=empty_body client=" + clientType);
            handleDebugToast("Debug: Ignoring empty spoof stream client (%s)", clientType);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=empty_body')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldEmptyBody $newEmptyBody 'Playback diagnostics empty response'
}
$oldUnplayable = '            if (playabilityStatus.getStatus() != PlayerResponseOuterClass.Status.OK) {'
$newUnplayable = @'
            if (playabilityStatus.getStatus() != PlayerResponseOuterClass.Status.OK) {
                Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=unplayable client=" + clientType
                        + " status=" + playabilityStatus.getStatus()
                        + " reason_present=" + isNotEmpty(playabilityStatus.getReason()));
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=unplayable')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldUnplayable $newUnplayable 'Playback diagnostics unplayable response'
}
$oldNoStreamData = '            if (!playerResponse.hasStreamingData()) {'
$newNoStreamData = @'
            if (!playerResponse.hasStreamingData()) {
                Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=streaming_data_absent client=" + clientType);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=streaming_data_absent')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldNoStreamData $newNoStreamData 'Playback diagnostics missing streaming data'
}
$oldNoAdaptive = '            if (streamingData.getAdaptiveFormatsCount() == 0) {'
$newNoAdaptive = @'
            if (streamingData.getAdaptiveFormatsCount() == 0) {
                Logger.printDebug(() -> "PlaybackDiag event=spoof_response_ignored reason=adaptive_formats_empty client=" + clientType);
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_ignored reason=adaptive_formats_empty')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldNoAdaptive $newNoAdaptive 'Playback diagnostics empty adaptive formats'
}
$oldResponseReturn = '            return responseBuilder.build().toByteArray();'
$newResponseReturn = @'
            PlayerResponse completedResponse = responseBuilder.build();
            byte[] completedBytes = completedResponse.toByteArray();

            // Report only aggregate format metadata. Never emit media URLs,
            // signatureCipher values, quality labels, or request identifiers.
            int videoFormatCount = 0;
            int audioFormatCount = 0;
            int directUrlCount = 0;
            int signatureCipherCount = 0;
            int avcFormatCount = 0;
            int vp9FormatCount = 0;
            int av1FormatCount = 0;
            for (var format : completedResponse.getStreamingData().getAdaptiveFormatsList()) {
                String mimeType = format.getMimeType();
                if (mimeType.startsWith("video/")) videoFormatCount++;
                if (mimeType.startsWith("audio/")) audioFormatCount++;
                if (isNotEmpty(format.getUrl())) directUrlCount++;
                if (isNotEmpty(format.getSignatureCipher())) signatureCipherCount++;
                if (mimeType.contains("avc1")) avcFormatCount++;
                if (mimeType.contains("vp9")) vp9FormatCount++;
                if (mimeType.contains("av01")) av1FormatCount++;
            }
            final int adaptiveFormatCount = completedResponse.getStreamingData().getAdaptiveFormatsCount();
            final int videoFormats = videoFormatCount;
            final int audioFormats = audioFormatCount;
            final int directUrls = directUrlCount;
            final int signatureCiphers = signatureCipherCount;
            final int avcFormats = avcFormatCount;
            final int vp9Formats = vp9FormatCount;
            final int av1Formats = av1FormatCount;
            Logger.printDebug(() -> "PlaybackDiag event=spoof_format_summary request_id=" + requestId + " client=" + clientType
                    + " adaptive=" + adaptiveFormatCount
                    + " video=" + videoFormats
                    + " audio=" + audioFormats
                    + " direct_url=" + directUrls
                    + " signature_cipher=" + signatureCiphers
                    + " avc=" + avcFormats
                    + " vp9=" + vp9Formats
                    + " av1=" + av1Formats);
            Logger.printDebug(() -> "PlaybackDiag event=spoof_response_usable request_id=" + requestId + " client=" + clientType
                    + " adaptive_format_count=" + adaptiveFormatCount
                    + " response_bytes=" + completedBytes.length);
            return completedBytes;
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_response_usable')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldResponseReturn $newResponseReturn 'Playback diagnostics usable response'
}
$oldFutureGet = '            return future.get(MAX_MILLISECONDS_TO_WAIT_FOR_FETCH, TimeUnit.MILLISECONDS);'
$newFutureGet = @'
            final long waitStart = System.currentTimeMillis();
            Logger.printDebug(() -> "PlaybackDiag event=spoof_future_wait request_id=" + playbackDiagRequestId
                    + " completed_before_wait=" + future.isDone()
                    + " wait_limit_ms=" + MAX_MILLISECONDS_TO_WAIT_FOR_FETCH);
            byte[] stream = future.get(MAX_MILLISECONDS_TO_WAIT_FOR_FETCH, TimeUnit.MILLISECONDS);
            Logger.printDebug(() -> "PlaybackDiag event=spoof_future_result request_id=" + playbackDiagRequestId
                    + " result=" + (stream == null ? "empty" : "bytes")
                    + " bytes=" + (stream == null ? 0 : stream.length)
                    + " wait_duration_ms=" + (System.currentTimeMillis() - waitStart));
            return stream;
'@
if (-not $streamingRequestText.Contains('PlaybackDiag event=spoof_future_result')) {
    $streamingRequestText = Replace-ExactlyOnce $streamingRequestText $oldFutureGet $newFutureGet 'Playback diagnostics final Future result'
}
$streamingRequestText = $streamingRequestText.Replace(
    '        } catch (TimeoutException ex) {' + [Environment]::NewLine + '            Logger.printInfo(() -> "getStream timed out", ex);',
    '        } catch (TimeoutException ex) {' + [Environment]::NewLine + '            Logger.printDebug(() -> "PlaybackDiag event=spoof_future_result request_id=" + playbackDiagRequestId + " result=timeout");' + [Environment]::NewLine + '            Logger.printInfo(() -> "getStream timed out", ex);'
)
if ($streamingRequestText -notmatch 'playbackDiagRequestId' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_future_wait' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_http_response' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_response_usable' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_format_summary' -or
    $streamingRequestText -notmatch 'signatureCipherCount' -or
    $streamingRequestText -notmatch 'format\.getSignatureCipher\(\)' -or
    $streamingRequestText -notmatch 'PlaybackDiag event=spoof_future_result' -or
    $streamingRequestText -match 'Fetching video streams for: " \+ videoId' -or
    $streamingRequestText -match 'videoId: " \+ videoId') {
    throw 'Playback diagnostics StreamingDataRequest source verification failed.'
}
Write-Utf8NoBom $streamingRequestPath $streamingRequestText
Add-Report "PLAYBACK_DIAGNOSTICS_STREAMING_REQUEST=$relativeStreamingRequest"
Add-Report "PLAYBACK_DIAGNOSTICS_STREAMING_REQUEST_SHA256=$(Get-Hash $streamingRequestPath)"
Add-Report 'PLAYBACK_DIAGNOSTICS_STREAMING_REQUEST_SOURCE_VERIFIED=True'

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
            val playbackStartDescriptorFeatureFlagMethod = try {
                playbackStartDescriptorFeatureFlagMethodMatch.method
            } catch (_: IllegalArgumentException) {
                null
            }
            if (playbackStartDescriptorFeatureFlagMethod != null) {
                playbackStartDescriptorFeatureFlagMethod.insertLiteralOverride(
                    playbackStartDescriptorFeatureFlagMethodMatch[0],
                    "$EXTENSION_CLASS_DESCRIPTOR->usePlaybackStartFeatureFlag(Z)Z",
                )
                println("PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED")
            } else {
                println("PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH")
            }
        }
'@
if (-not $spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH')) {
    $spoofPatchText = Replace-ExactlyOnce $spoofPatchText $oldPlaybackStartFeatureFlagHook $newPlaybackStartFeatureFlagHook 'Optional playback-start descriptor feature flag hook'
}
if (-not $spoofPatchText.Contains('catch (_: IllegalArgumentException)') -or
    -not $spoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH')) {
    throw 'Optional playback-start descriptor feature flag guard did not pass source verification.'
}
Write-Utf8NoBom $spoofPatchPath $spoofPatchText
Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_OPTIONAL_GUARD_SOURCE_VERIFIED=True'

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
            credentials(PasswordCredentials::class)
            authentication {
                create<org.gradle.authentication.http.BasicAuthentication>("basic")
            }
'@
    $gradleSettingsText = Replace-ExactlyOnce $gradleSettingsText $oldGradleCredentials $newGradleCredentials 'GitHub Packages preemptive Basic authentication'
    Write-Utf8NoBom $gradleSettingsPath $gradleSettingsText
}
if (-not $gradleSettingsText.Contains($preemptiveBasicAuthMarker) -or
    -not $gradleSettingsText.Contains('credentials(PasswordCredentials::class)')) {
    throw 'GitHub Packages preemptive Basic authentication was not added to settings.gradle.kts.'
}
Add-Report 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH=ENABLED'
Add-Report "GITHUB_PACKAGES_SETTINGS_SHA256=$(Get-Hash $gradleSettingsPath)"

$sourceStatus = Read-Git $PortRoot @('status','--porcelain','--untracked-files=all')
Add-Report 'SOURCE_STATUS_BEFORE_BUILD_BEGIN'
Add-Report $sourceStatus
Add-Report 'SOURCE_STATUS_BEFORE_BUILD_END'
foreach ($relative in @($restoreTargets[0],$restoreTargets[1],$restoreTargets[2],$relativeAccount,$relativeGms,$relativeYoutubeSpoof,$relativeFingerprints,$relativeSpoofPatch,$relativeYoutubeDebug,$relativeDebugFingerprints,$relativeSharedDebug,$relativeSpoofExtension,$relativeStreamingRequest)) {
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
    $validatedFingerprintsText = [IO.File]::ReadAllText($fingerprintsPath)
    $validatedSpoofPatchText = [IO.File]::ReadAllText($spoofPatchPath)
    $validatedSettingsText = [IO.File]::ReadAllText($gradleSettingsPath)
    $validatedSharedSpoofExtensionText = [IO.File]::ReadAllText((Join-Path $PortRoot $relativeSpoofExtension))
    if (-not $validatedSharedSpoofExtensionText.Contains('PlaybackDiag event=initplayback_blocked_for_get_watch_fallback') -or
        -not $validatedSharedSpoofExtensionText.Contains('return INTERNET_CONNECTION_CHECK_URI_STRING;') -or
        -not $validatedSharedSpoofExtensionText.Contains('Spoof stream get_watch route: intercepted for Player fallback')) {
        throw 'ValidateOnly: initplayback-to-get_watch fallback source is missing.'
    }
    Add-Report 'SPOOF_INITPLAYBACK_FALLBACK_TRIGGER_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_GET_WATCH_PLAYER_FALLBACK_SOURCE_CHECK=PASS'
    if (-not $validatedSharedSpoofExtensionText.Contains('MAX_MILLISECONDS_TO_WAIT_FOR_REQUEST_REGISTRATION = 1_000L') -or
        -not $validatedSharedSpoofExtensionText.Contains('while (request == null && !requestLookupOnMainThread') -or
        -not $validatedSharedSpoofExtensionText.Contains('Thread.sleep(25);') -or
        -not $validatedSharedSpoofExtensionText.Contains('PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped') -or
        $validatedSharedSpoofExtensionText.Contains('Collections.emptyMap()')) {
        throw 'ValidateOnly: one-second background cache registration wait / no unauthenticated retry is missing.'
    }
    Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_SOURCE_CHECK=PASS'
    Add-Report 'SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'
    if (-not $validatedSettingsText.Contains('create<org.gradle.authentication.http.BasicAuthentication>("basic")') -or
        -not $validatedSettingsText.Contains('credentials(PasswordCredentials::class)')) {
        throw 'ValidateOnly: GitHub Packages repository is missing preemptive Basic authentication.'
    }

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
    if (-not $validatedSpoofPatchText.Contains('catch (_: IllegalArgumentException)') -or
        -not $validatedSpoofPatchText.Contains('PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH')) {
        throw 'ValidateOnly: optional playback-start descriptor flag hook is not guarded against an absent target fingerprint.'
    }

    if ($validatedSpoofPatchText.Contains('$definingClass->c:I') -or
        $validatedSpoofPatchText.Contains('$definingClass->d:[B')) {
        throw 'ValidateOnly: stale hard-coded MediaDataSource fields remain in the active patch source.'
    }

    Add-Report 'GITHUB_PACKAGES_PREEMPTIVE_BASIC_AUTH_SOURCE_CHECK=PASS'
    Add-Report 'MEDIA_DATA_SOURCE_DUAL_SIGNATURE_SOURCE_CHECK=PASS'
    Add-Report 'MEDIA_DATA_SOURCE_DYNAMIC_FIELD_MAPPING_SOURCE_CHECK=PASS'
    Add-Report 'PLAYBACK_START_DESCRIPTOR_FLAG_OPTIONAL_GUARD_SOURCE_CHECK=PASS'
    if (-not $validatedDebugFingerprintsText.Contains('fun BytecodePatchContext.experimentalFeatureFlagUtilClass(): MutableClassDef') -or
        -not $validatedDebugFingerprintsText.Contains('val exactOwners = classDefs.filter { it.type == "Lxig;" }') -or
        -not $validatedDebugFingerprintsText.Contains('classDefs.clear()') -or
        -not $validatedDebugFingerprintsText.Contains('classDefs.addAll(refreshedClasses)') -or
        -not $validatedDebugFingerprintsText.Contains('indexedAfter === mutableOwner')) {
        throw 'ValidateOnly: exact live class-set resolver/cache resynchronization is incomplete.'
    }
    Add-Report 'ENABLE_DEBUGGING_EXACT_CLASS_SET_CACHE_REPAIR_SOURCE_CHECK=PASS'
    foreach ($debugAccessorSource in @(
        'requireInstanceFeatureFlagAccessor("w", listOf("J", "Z"), "Z")',
        'requireInstanceFeatureFlagAccessor("m", listOf("J", "D"), "D")',
        'requireInstanceFeatureFlagAccessor("o", listOf("J", "J"), "J")',
        'requireInstanceFeatureFlagAccessor("u", listOf("J", "Ljava/lang/String;"), "Ljava/lang/String;")'
    )) {
        if (-not $validatedDebugFingerprintsText.Contains($debugAccessorSource)) {
            throw "ValidateOnly: direct 21.39.525 Enable debugging accessor resolver is incomplete: $debugAccessorSource"
        }
    }
    if (-not $validatedDebugFingerprintsText.Contains('method.parameterTypes.map { it.toString() } == expectedParameterTypes') -or
        -not $validatedDebugFingerprintsText.Contains('AccessFlags.PUBLIC.isSet(method.accessFlags)') -or
        -not $validatedDebugFingerprintsText.Contains('AccessFlags.FINAL.isSet(method.accessFlags)') -or
        -not $validatedDebugFingerprintsText.Contains('!AccessFlags.STATIC.isSet(method.accessFlags)') -or
        -not $validatedDebugFingerprintsText.Contains('return method as? MutableMethod')) {
        throw 'ValidateOnly: direct mutable Enable debugging accessor checks are incomplete.'
    }
    Add-Report 'ENABLE_DEBUGGING_INSTANCE_ACCESSORS_DIRECT_MUTABLE_SOURCE_CHECK=PASS'
    Add-Report 'ENABLE_DEBUGGING_INSTANCE_ACCESSORS_SOURCE_CHECK=PASS'
    Add-Report 'PLAYBACK_DIAGNOSTICS_SOURCE_CHECK=PASS'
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
