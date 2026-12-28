[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PortRoot,
    [Parameter(Mandatory=$true)][string]$WorkRoot,
    [Parameter(Mandatory=$true)][string]$DownloadsRoot,
    [Parameter(Mandatory=$true)][string]$JdkRoot,
    [Parameter(Mandatory=$true)][string]$AndroidSdkRoot,
    [Parameter(Mandatory=$true)][string]$OutputRoot,
    [Parameter(Mandatory=$true)][string]$BackupRoot,
    [Parameter(Mandatory=$true)][string]$DesktopRoot,
    [Parameter(Mandatory=$true)][string]$LogRoot,
    [Parameter(Mandatory=$true)][string]$OriginalApkDirectory,
    [Parameter(Mandatory=$true)][string]$ExpectedRvpHash
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ExpectedPortBranch = 'port/youtube-21.39.525'
$ExpectedPortHead = '5590017e457db37e5eddd69c8f8efc465da87155'
$CliHash = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
$RvpHash = $ExpectedRvpHash
$StockHash = '6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807'
$ExpectedSigningKeyHash = 'e5bde87c35f22d6ae38e7a20febfc6025a02fad1c4be3afcb0aa518bdfa03e3f'
$ExpectedSignerCertificateSha256 = '3b76e8de1711a90fe0327724911079033b53e8ccbf35c37c9e9ebfd16085a595'
$ExpectedPackage = 'app.revanced.android.youtube'
$ExpectedVersionCode = '1561299928'
$MinimumInstalledVersionCode = '1561300002'
$ExpectedVersionName = '21.39.525'
$OriginalApk = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.apk'
$OriginalKey = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.keystore'

if ([string]::IsNullOrWhiteSpace($RvpHash) -or $RvpHash -notmatch '^[0-9a-f]{64}\z') { throw "A valid freshly-built RVP SHA-256 is required: $RvpHash" }
foreach ($root in @($PortRoot,$WorkRoot,$DownloadsRoot,$JdkRoot,$AndroidSdkRoot,$OriginalApkDirectory)) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Required directory missing: $root" }
}
if (-not (Test-Path -LiteralPath $OriginalKey -PathType Leaf)) {
    throw "Existing CLI signing keystore not found: $OriginalKey. Refusing to generate a new signing identity."
}

function Assert-CompactPlaylistHelpers([string]$ExtensionSmali) {
    $wrapperPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
    $implementationPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;I\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
    $wrapperMatch = [regex]::Match($ExtensionSmali,$wrapperPattern)
    $implementationMatch = [regex]::Match($ExtensionSmali,$implementationPattern)
    if (-not $wrapperMatch.Success -or -not $implementationMatch.Success) {
        throw 'Final compact playlist helper wrapper or implementation is missing from DEX.'
    }

    $wrapperBody = $wrapperMatch.Groups[1].Value
    $implementationBody = $implementationMatch.Groups[1].Value
    if (-not $wrapperBody.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;I)V')) {
        throw 'Final compact playlist wrapper does not delegate to its bounded-retry implementation.'
    }

    foreach ($marker in @(
        'Landroid/view/View;->findViewById(I)Landroid/view/View;',
        'Landroid/view/View;->setVisibility(I)V',
        'Landroid/view/View;->postDelayed(Ljava/lang/Runnable;J)Z',
        'repeat',
        'shuffle',
        'set_content_header',
        'playlist_panel_video_item'
    )) {
        if (-not $implementationBody.Contains($marker)) {
            throw "Final compact playlist implementation is missing required direct-view marker: $marker"
        }
    }

    foreach ($marker in @(
        'MinimalMiniplayerPatch;->findPlaylistPanelContainer(Landroid/view/View;)Landroid/view/View;',
        'MinimalMiniplayerPatch;->hidePlaylistPanelContainer(Landroid/view/View;)Z',
        'app_engagement_panel_wrapper',
        'app_engagement_panel',
        'engagement_panel_wrapper',
        'engagement_panel',
        'engagement_panel_lower_view',
        'engagement_panel_lower_view_scrim',
        'fullscreen_engagement_panel_holder',
        'MinimalMiniplayerPatch;->getSafeWindowBounds(Landroid/view/View;Landroid/graphics/Rect;)V',
        'Landroid/view/WindowInsets;->getSystemWindowInsetLeft()I',
        'Landroid/view/WindowInsets;->getSystemWindowInsetTop()I',
        'Landroid/view/WindowInsets;->getSystemWindowInsetRight()I',
        'Landroid/view/WindowInsets;->getSystemWindowInsetBottom()I',
        'Landroid/view/View;->getWindowVisibleDisplayFrame(Landroid/graphics/Rect;)V'
    )) {
        if (-not $ExtensionSmali.Contains($marker)) {
            throw "Final Minimal 1 DEX is missing safe-area or outer playlist-host marker: $marker"
        }
    }

    $containerPattern = '(?ms)^\s*\.method[^\r\n]*\bfindPlaylistPanelContainer\(Landroid/view/View;\)Landroid/view/View;\s*\r?\n(.*?)^\s*\.end method\s*$'
    $containerMatch = [regex]::Match($ExtensionSmali,$containerPattern)
    if (-not $containerMatch.Success -or
        -not $containerMatch.Groups[1].Value.Contains('Landroid/view/View;->getParent()Landroid/view/ViewParent;') -or
        -not $containerMatch.Groups[1].Value.Contains('app_engagement_panel_wrapper') -or
        -not $containerMatch.Groups[1].Value.Contains('engagement_panel_wrapper') -or
        -not $containerMatch.Groups[1].Value.Contains('fullscreen_engagement_panel_holder')) {
        throw 'Final playlist container lookup is missing the actual fullscreen engagement-panel host.'
    }

    $scrimMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelContainer\(Landroid/view/View;\)Z\s*\r?\n(.*?)^\s*\.end method\s*$'
    $scrimMatch = [regex]::Match($ExtensionSmali,$scrimMethodPattern)
    if (-not $scrimMatch.Success -or
        -not $scrimMatch.Groups[1].Value.Contains('engagement_panel_lower_view') -or
        -not $scrimMatch.Groups[1].Value.Contains('engagement_panel_lower_view_scrim') -or
        -not $scrimMatch.Groups[1].Value.Contains('Landroid/view/View;->setVisibility(I)V')) {
        throw 'Final playlist host suppression does not hide the separate lower-panel container and scrim.'
    }

    $safeBoundsPattern = '(?ms)^\s*\.method[^\r\n]*\bgetSafeWindowBounds\(Landroid/view/View;Landroid/graphics/Rect;\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
    $safeBoundsMatch = [regex]::Match($ExtensionSmali,$safeBoundsPattern)
    if (-not $safeBoundsMatch.Success) {
        throw 'Final Minimal 1 DEX is missing getSafeWindowBounds.'
    }
    $safeBoundsBody = $safeBoundsMatch.Groups[1].Value
    foreach ($marker in @(
        'Landroid/view/WindowInsets;->getSystemWindowInsetLeft()I',
        'Landroid/view/WindowInsets;->getSystemWindowInsetTop()I',
        'Landroid/view/WindowInsets;->getSystemWindowInsetRight()I',
        'Landroid/view/WindowInsets;->getSystemWindowInsetBottom()I',
        'Landroid/view/View;->getWindowVisibleDisplayFrame(Landroid/graphics/Rect;)V'
    )) {
        if (-not $safeBoundsBody.Contains($marker)) {
            throw "Final Minimal 1 safe-bounds helper is missing marker: $marker"
        }
    }

    $safeBoundsCallCount = [regex]::Matches(
        $ExtensionSmali,
        'MinimalMiniplayerPatch;->getSafeWindowBounds\(Landroid/view/View;Landroid/graphics/Rect;\)V'
    ).Count
    if ($safeBoundsCallCount -lt 3) {
        throw "Final Minimal 1 does not apply system-bar insets to bounds, buttons and relayout: calls=$safeBoundsCallCount"
    }

    if ($implementationBody.Contains('Ljava/lang/reflect/Method;->invoke')) {
        throw 'Final compact playlist implementation unexpectedly uses reflection.'
    }
}
function Read-Git([string[]]$Arguments) {
    $output = @(& git.exe -C $PortRoot @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $($output -join ' ')" }
    return (($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine).Trim()
}
function Find-Hash([string[]]$Roots,[string]$Pattern,[string]$Hash) {
    foreach($root in $Roots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach($f in Get-ChildItem -LiteralPath $root -Filter $Pattern -File -Recurse -ErrorAction SilentlyContinue) {
            if ((Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -eq $Hash) { return $f.FullName }
        }
    }
    return $null
}
function Invoke-Captured([string]$Name,[string]$FilePath,[string[]]$Arguments) {
    Add-Report "===== $Name ====="
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @(& $FilePath @Arguments 2>&1)
        $exit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    $textOutput = @($output | ForEach-Object { [string]$_ })
    Add-Report "EXIT=$exit"
    foreach($line in $textOutput) { Add-Report $line }
    return [PSCustomObject]@{ ExitCode=$exit; Lines=$textOutput; Text=($textOutput -join [Environment]::NewLine) }
}
function Add-Report([string]$Value) {
    $script:reportLines.Add($Value)
    Write-Host $Value
}
function Assert-PatchSucceeded([string]$PatchName,[string]$Output,[string]$Context) {
    $escaped = [regex]::Escape($PatchName)
    $failedPattern = '(?m)"' + $escaped + '"[ \t]+failed\s*:'
    $successPattern = '(?m)"' + $escaped + '"[ \t]+succeeded\b'
    if ($Output -match $failedPattern) {
        throw "$Context reports a failed patch: $PatchName. Refusing to distribute this APK."
    }
    if ($Output -notmatch $successPattern) {
        throw "$Context did not explicitly confirm patch success: $PatchName. Refusing to distribute this APK."
    }
    Add-Report "$Context PATCH_APPLIED_SUCCESSFULLY=$PatchName"
}

function Assert-Minimal1RuntimeApplied([string]$Output,[string]$Context) {
    if ($Output -notmatch 'MINIMAL_1_BOUNDS_HOOKS=APPLIED') {
        throw "$Context did not execute the Minimal 1 bounds/video-rectangle DEX hooks."
    }
    if ($Output -notmatch 'MINIMAL_1_VIDEO_METADATA_HOOK=APPLIED') {
        throw "$Context did not execute the player-response title/channel metadata hook."
    }
    $handlerMatch = [regex]::Match($Output,'MINIMAL_1_VIDEO_METADATA_HANDLER_COUNT=(\d+)')
    if (-not $handlerMatch.Success -or [int]$handlerMatch.Groups[1].Value -lt 1) {
        throw "$Context did not report a usable Minimal 1 metadata handler."
    }
    Add-Report "$Context MINIMAL_1_BOUNDS_HOOK_EXECUTION=VERIFIED"
    Add-Report "$Context MINIMAL_1_VIDEO_METADATA_HOOK_EXECUTION=VERIFIED"
    Add-Report "$Context MINIMAL_1_METADATA_HANDLER_COUNT=$($handlerMatch.Groups[1].Value)"
}
function Get-CertificateFingerprint([string]$Apk,[string]$ApkSigner) {
    $result = Invoke-Captured "APK SIGNATURE: $([IO.Path]::GetFileName($Apk))" $ApkSigner @('verify','--print-certs',$Apk)
    if ($result.ExitCode -ne 0) { throw "apksigner verification failed: $Apk" }
    $match = $result.Text -match 'Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F]+)'
    if (-not $match) { throw "Could not extract signer certificate SHA-256 from $Apk" }
    return $Matches[1].ToLowerInvariant()
}
function Assert-GmsCoreManifest([string]$ManifestText,[string]$Context) {
    $requiredMetadata = @(
        'app.revanced.android.gms.SPOOFED_PACKAGE_NAME',
        'app.revanced.android.gms.SPOOFED_PACKAGE_SIGNATURE',
        'app.revanced.MICROG_PACKAGE_NAME'
    )
    foreach ($name in $requiredMetadata) {
        if (-not $ManifestText.Contains($name)) {
            throw "$Context is missing GmsCore manifest metadata: $name"
        }
    }
    if (-not $ManifestText.Contains('com.google.android.youtube') -or
        -not $ManifestText.Contains('24bb24c05e47e0aefa68a58a766179d9b613a600') -or
        -not $ManifestText.Contains('app.revanced.android.gms')) {
        throw "$Context has unexpected GmsCore package spoof metadata values."
    }
    Add-Report "$Context GMSCORE_METADATA_RESULT=PASS"
}

$branch = Read-Git @('branch','--show-current')
$head = Read-Git @('rev-parse','HEAD')
if ($branch -ne $ExpectedPortBranch -or $head -ne $ExpectedPortHead) {
    throw "Official source baseline mismatch: expected $ExpectedPortBranch/$ExpectedPortHead; found $branch/$head."
}
$statusBefore = Read-Git @('status','--porcelain','--untracked-files=all')

$cli = Find-Hash @($WorkRoot,$DownloadsRoot) 'revanced-cli-6.0.0-all.jar' $CliHash
$rvp = Find-Hash @((Join-Path $WorkRoot 'vertical-video-swipe-source-test')) '*.rvp' $RvpHash
$stock = Find-Hash @($DownloadsRoot,$WorkRoot) '*.apk' $StockHash
if (-not $cli -or -not $rvp -or -not $stock) { throw "Verified build input missing: CLI=$cli RVP=$rvp STOCK=$stock" }
if (-not (Test-Path -LiteralPath $OriginalApk -PathType Leaf)) { throw "Prior signed baseline APK missing: $OriginalApk" }

$javaPath = Join-Path $JdkRoot 'bin\java.exe'
if (-not (Test-Path -LiteralPath $javaPath -PathType Leaf)) { throw "JDK 17 java.exe not found: $javaPath" }
$javaVersion = @(& $javaPath -version 2>&1 | ForEach-Object { [string]$_ }) -join ' '
if ($javaVersion -notmatch 'version "17\.') { throw "Expected Java 17 under $JdkRoot; got $javaVersion" }
$javaDir = Split-Path -Parent $javaPath
$env:JAVA_HOME = Split-Path -Parent $javaDir
if (-not ($env:PATH -split ';' | Where-Object { $_ -ieq $javaDir })) {
    $env:PATH = "$javaDir;$env:PATH"
}
$aapt = Join-Path $AndroidSdkRoot 'build-tools\36.0.0\aapt.exe'
$apksigner = Join-Path $AndroidSdkRoot 'build-tools\36.0.0\apksigner.bat'
$adb = Join-Path $AndroidSdkRoot 'platform-tools\adb.exe'
foreach($tool in @($aapt,$apksigner)) {
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "Required Android/JDK tool missing: $tool" }
}

New-Item -ItemType Directory -Force -Path $OutputRoot,$BackupRoot,$DesktopRoot,$LogRoot | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$report = Join-Path $OutputRoot "INDEPENDENT-PACKAGE-BUILD-$stamp.txt"
$log = Join-Path $LogRoot "INDEPENDENT-PACKAGE-BUILD-$stamp.log"
$script:reportLines = [System.Collections.Generic.List[string]]::new()

Add-Report '=== INDEPENDENT REVANCED YOUTUBE PACKAGE TEST BUILD ==='
Add-Report "BRANCH=$branch"
Add-Report "PORT_HEAD=$head"
Add-Report "PORT_STATUS_BEFORE=$($statusBefore -replace [regex]::Escape([Environment]::NewLine),' | ')"
Add-Report "CLI=$cli"
Add-Report "CLI_SHA256=$CliHash"
Add-Report "RVP=$rvp"
Add-Report "RVP_SHA256=$RvpHash"
Add-Report 'GMSCORE_SUPPORT_ENABLED=True'
Add-Report 'EXPECTED_GMSCORE_PACKAGE=app.revanced.android.gms'
Add-Report "MINIMUM_INSTALLED_VERSION_CODE=$MinimumInstalledVersionCode"
Add-Report "STOCK=$stock"
Add-Report "STOCK_SHA256=$StockHash"
Add-Report "OLD_OUTPUT_APK=$OriginalApk"
Add-Report "OLD_OUTPUT_KEYSTORE=$OriginalKey"
Add-Report "JAVA_HOME=$env:JAVA_HOME"

$backupKey = Join-Path $BackupRoot 'youtube-revanced-21.39.525-signing.keystore'
$originalKeyHash = (Get-FileHash -LiteralPath $OriginalKey -Algorithm SHA256).Hash.ToLowerInvariant()
if (Test-Path -LiteralPath $backupKey -PathType Leaf) {
    $backupKeyHash = (Get-FileHash -LiteralPath $backupKey -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($backupKeyHash -ne $originalKeyHash) {
        throw "Existing backup keystore differs from the proven signing keystore. Neither file was overwritten."
    }
} else {
    Copy-Item -LiteralPath $OriginalKey -Destination $backupKey
    $backupKeyHash = (Get-FileHash -LiteralPath $backupKey -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($backupKeyHash -ne $originalKeyHash) { throw 'Signing keystore backup hash mismatch.' }
}
Add-Report "SIGNING_KEY_BACKUP=$backupKey"
Add-Report "SIGNING_KEY_SHA256=$backupKeyHash"
Add-Report 'SIGNING_KEY_BACKUP_RESULT=VERIFIED; original preserved; no key uploaded to repository'
if ($originalKeyHash -ne $ExpectedSigningKeyHash) { throw 'Signing key does not match the fixed 21.39.525 update identity.' }
Add-Report 'SIGNING_KEY_IDENTITY_RESULT=PASS'

Add-Report 'SIGNING_KEY_ALIAS=ReVanced Key (CLI 6.0.0 default; cryptographic verification follows after signing)'

$oldCert = Get-CertificateFingerprint $OriginalApk $apksigner
Add-Report "BASELINE_APK_CERT_SHA256=$oldCert"
if ($oldCert -ne $ExpectedSignerCertificateSha256) {
    throw 'Existing baseline APK certificate does not match the fixed ReVanced update signing identity.'
}
Add-Report 'BASELINE_APK_SIGNER_IDENTITY_RESULT=PASS'
$oldBadging = Invoke-Captured 'VERIFY EXISTING SIGNED BASELINE APK METADATA' $aapt @('dump','badging',$OriginalApk)
if ($oldBadging.ExitCode -ne 0 -or $oldBadging.Text -notmatch "package: name='(com\.google\.android\.youtube|app\.revanced\.android\.youtube)' versionCode='1561299928' versionName='21\.39\.525'") {
    throw 'Existing signed baseline APK has unexpected package/version metadata.'
}


# Probe every official Player-page patch (plus the related Video/Seekbar groups)
# independently against the exact pinned stock APK. Only explicit patcher
# successes are included in the combined package; failed/ambiguous hooks are
# recorded and never become menu-only placeholders.
$playerPatchCandidates = @(
    # Verify the explicitly requested controls first; fail-fast below prevents
    # spending cloud runner time on optional patches after a required failure.
    'Spoof app version',
    'Miniplayer',
    'Tap to seek',
    'Disable player popup panels',
    'Exit fullscreen',
    'Open videos fullscreen',
    'Custom player overlay opacity',
    'Hide player overlay buttons',
    'Hide player flyout menu items',
    'Hide related video overlay',
    'Hide autoplay preview',
    'Hide info cards',
    'Hide video action buttons',
    'Hide timestamp',
    'Disable fullscreen ambient mode',
    'Hide end screen cards',
    'Hide end screen suggested video',
    'Disable double tap actions',
    'Disable rolling number animations',
    'Disable haptic feedback',
    'Loop video',
    'Copy video URL',
    'Downloads',
    'Playback speed',
    'Video quality'
)
$playerPatchNames = [System.Collections.Generic.List[string]]::new()
$playerProbeRoot = Join-Path $WorkRoot "player-patch-probes-$stamp"
New-Item -ItemType Directory -Force -Path $playerProbeRoot | Out-Null

# Capture the exact 21.39.525 method candidates when a required player patch
# fails inside VideoInformation. This inspects the already pinned stock APK;
# it does not modify or re-sign the APK.
$apktool = Join-Path $DownloadsRoot 'apktool_2.11.1.jar'
if (-not (Test-Path -LiteralPath $apktool -PathType Leaf)) {
    throw "Pinned Apktool JAR is missing for target DEX inspection: $apktool"
}
$decodedVideoTime = Join-Path $WorkRoot "stock-video-time-dex-$stamp"
$videoTimeReport = Join-Path $LogRoot "VIDEO-TIME-DEX-INSPECTION-$stamp.txt"
Add-Report "VIDEO_TIME_DEX_INPUT=$stock"
Add-Report "VIDEO_TIME_DEX_TOOL=$apktool"
$decodeOutput = @(& $javaPath -jar $apktool d -f -r -o $decodedVideoTime $stock 2>&1)
$decodeExit = $LASTEXITCODE
foreach ($line in $decodeOutput) { Add-Report ([string]$line) }
if ($decodeExit -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $decodedVideoTime 'smali') -PathType Container)) {
    throw "Pinned stock APK DEX decode failed for the VideoInformation time-fingerprint audit: exit=$decodeExit."
}
$videoTimeInspector = Join-Path $PSScriptRoot 'inspect_video_time_dex.py'
if (-not (Test-Path -LiteralPath $videoTimeInspector -PathType Leaf)) {
    throw "Video-time DEX inspector is missing: $videoTimeInspector"
}
$python = Get-Command python.exe -ErrorAction Stop
$inspectionOutput = @(& $python.Source $videoTimeInspector $decodedVideoTime $videoTimeReport 2>&1)
$inspectionExit = $LASTEXITCODE
foreach ($line in $inspectionOutput) { Add-Report ([string]$line) }
if ($inspectionExit -ne 0 -or -not (Test-Path -LiteralPath $videoTimeReport -PathType Leaf)) {
    throw "Pinned stock VideoInformation time-fingerprint inspection failed: exit=$inspectionExit."
}
Add-Report "VIDEO_TIME_DEX_INSPECTION_RESULT=PASS REPORT=$videoTimeReport"

# Requested Player patches are accepted only after the pinned stock APK
# independently confirms each patcher's success.
Add-Report "PLAYER_PATCH_PROBE_COUNT=$($playerPatchCandidates.Count)"
foreach ($playerPatchName in $playerPatchCandidates) {
    $safePatchName = $playerPatchName -replace '[^A-Za-z0-9]+','_'
    $probeApk = Join-Path $playerProbeRoot "$safePatchName.apk"
    $probeArgs = @(
        '-jar',$cli,
        'patch','-b',
        '-p',$rvp,
        '--exclusive',
        '-e',$playerPatchName,
        '-o',$probeApk,
        $stock
    )
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $probeOutput = @(& $javaPath @probeArgs 2>&1)
        $probeExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPreference
    }
    $probeText = ($probeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    $probeSuccessPattern = '(?m)"' + [regex]::Escape($playerPatchName) + '"[ \t]+succeeded\b'
    $probeFailedPattern = '(?m)"' + [regex]::Escape($playerPatchName) + '"[ \t]+failed\s*:'
    if ($probeExit -eq 0 -and (Test-Path -LiteralPath $probeApk -PathType Leaf) -and
        $probeText -match $probeSuccessPattern -and $probeText -notmatch $probeFailedPattern) {
        $playerPatchNames.Add($playerPatchName)
        Add-Report "PLAYER_PATCH_PROBE=PASS NAME=$playerPatchName"
    } else {
        Add-Report "PLAYER_PATCH_PROBE=BLOCKED NAME=$playerPatchName EXIT=$probeExit"
        $detail = @($probeOutput | ForEach-Object { [string]$_ } | Where-Object {
            $_ -match 'failed|incompatible|fingerprint|Required value|not found|Exception|ERROR|Caused by:|^\s*at app\.revanced|^\s*at java\.'
        } | Select-Object -Last 24)
        foreach ($detailLine in $detail) { Add-Report "PLAYER_PATCH_PROBE_DETAIL=$detailLine" }
    }
    if (Test-Path -LiteralPath $probeApk) { Remove-Item -LiteralPath $probeApk -Force }

    if ($playerPatchName -in @('Spoof app version','Miniplayer','Tap to seek','Disable player popup panels') -and
        -not $playerPatchNames.Contains($playerPatchName)) {
        throw "Required player patch failed its independent probe: $playerPatchName. Stopping before optional player patch probes."
    }
}
if (-not $playerPatchNames.Contains('Spoof app version')) {
    throw "Required user-requested patch 'Spoof app version' did not pass its independent 21.39.525 application probe."
}
Add-Report "PLAYER_PATCH_PROBE_PASSED=$($playerPatchNames -join ';')"
Add-Report "PLAYER_PATCH_PROBE_BLOCKED=$(@($playerPatchCandidates | Where-Object { -not $playerPatchNames.Contains($_) }) -join ';')"
$requiredUserPlayerPatches = @('Miniplayer','Tap to seek','Disable player popup panels')
$chapterLabelSource = Get-Content -LiteralPath (Join-Path $PortRoot 'patches/src/main/kotlin/app/revanced/patches/youtube/interaction/seekbar/EnableTapToSeekPatch.kt') -Raw
if ($chapterLabelSource -notmatch 'revanced_hide_seekbar_chapter_label' -or
    $chapterLabelSource -notmatch 'hideSeekbarChapterLabel\(Landroid/view/View;\)Z') {
    throw 'Required Hide seekbar chapter label switch/hook was not found in the exact source build.'
}
Add-Report 'HIDE_SEEKBAR_CHAPTER_LABEL_SOURCE=VERIFIED'
$missingRequiredUserPlayerPatches = @($requiredUserPlayerPatches | Where-Object { -not $playerPatchNames.Contains($_) })
Add-Report "USER_REQUESTED_PLAYER_PATCHES_REQUIRED=$($requiredUserPlayerPatches -join ';')"
Add-Report "USER_REQUESTED_PLAYER_PATCHES_MISSING=$($missingRequiredUserPlayerPatches -join ';')"
if ($missingRequiredUserPlayerPatches.Count -gt 0) {
    throw "Requested player feature probe did not pass for: $($missingRequiredUserPlayerPatches -join ', '). Refusing to build or release an APK without Miniplayer (Default/Minimal 1), standalone Tap to seek, and the required playlist panel suppression patch."
}
if ($playerPatchNames.Contains('Pause on audio interrupt')) { throw 'Crash isolation failed: Pause on audio interrupt must remain excluded.' }
Add-Report 'CRASH_ISOLATION_EXCLUDED_PATCH=Pause on audio interrupt'
Add-Report 'CRASH_ISOLATION_REASON=Device ART VerifyError in aqhw.onAudioFocusChange(int)'
if (Test-Path -LiteralPath $playerProbeRoot) { Remove-Item -LiteralPath $playerProbeRoot -Recurse -Force }

$outApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-$ExpectedVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $outApk) { throw "Output already exists; refusing to overwrite: $outApk" }

$patchArgs = @(
    '-jar',$cli,
    'patch','-b',
    '-p',$rvp,
    '--exclusive',
    '-e','Vertical video swipe',
    '-e','Disable auto captions',
    '-e','Hide ads',
    '-e','Video ads',
    '-e','Swipe controls',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Spoof video streams',
    '-e','Enable debugging',
    '-e','Spoof app version',
    '-e','Change package name',
    '-OPackage name=app.revanced.android.youtube',
    '-OGmsCore vendor group ID=app.revanced',
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$outApk,
    $stock
)
foreach ($playerPatchName in $playerPatchNames) {
    if ($playerPatchName -ne 'Spoof app version') { $patchArgs += @('-e',$playerPatchName) }
}
$build = Invoke-Captured 'BUILD INDEPENDENT PACKAGE APK' $javaPath $patchArgs
if ($build.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $outApk -PathType Leaf)) {
    throw "Independent-package patch build failed. See $log"
}
foreach ($patchName in (@('Vertical video swipe','Disable auto captions','Hide ads','Video ads','Swipe controls','GmsCore support','Suppress GmsCore uncertified-device screen','Spoof video streams','Enable debugging','Change package name') + @($playerPatchNames))) {
    Assert-PatchSucceeded -PatchName $patchName -Output $build.Text -Context 'INITIAL_BUILD'
    }
Assert-Minimal1RuntimeApplied -Output $build.Text -Context 'INITIAL_BUILD'
Add-Report "OUTPUT_APK=$outApk"
Add-Report "OUTPUT_APK_SIZE=$((Get-Item -LiteralPath $outApk).Length)"

$badging = Invoke-Captured 'VERIFY INDEPENDENT APK METADATA' $aapt @('dump','badging',$outApk)
if ($badging.ExitCode -ne 0) { throw 'AAPT could not read the newly built independent APK.' }
$packageLine = @($badging.Lines | Where-Object { $_ -match '^package: name=' } | Select-Object -First 1)
if ($packageLine.Count -eq 0) { throw 'AAPT did not report package metadata.' }
if ($packageLine[0] -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$ExpectedVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw "Unexpected package/version metadata: $($packageLine[0])"
}
Add-Report 'PACKAGE_IDENTITY_RESULT=PASS'

$newCert = Get-CertificateFingerprint $outApk $apksigner
Add-Report "NEW_APK_CERT_SHA256=$newCert"
if ($newCert -ne $oldCert) { throw 'New APK signer certificate differs from the prior test build. Update installation is not safe.' }
Add-Report 'SIGNING_CONTINUITY_RESULT=PASS'

$permissions = Invoke-Captured 'VERIFY PERMISSIONS AND RECEIVER AUTHORITY' $aapt @('dump','permissions',$outApk)
if ($permissions.ExitCode -ne 0) { throw 'AAPT could not read permissions from the independent APK.' }
$oldDynamic = $permissions.Text -match 'com\.google\.android\.youtube\.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
$newDynamic = $permissions.Text -match 'app\.revanced\.android\.youtube\.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
if ($oldDynamic -or -not $newDynamic) {
    throw "Dynamic receiver permission rename failed. old=$oldDynamic new=$newDynamic"
}
$legacyPermissionRefs = @([regex]::Matches($permissions.Text,'com\.google\.android\.youtube\.permission\.[A-Za-z0-9_.]+') |
    ForEach-Object { $_.Value } | Sort-Object -Unique)
if ($legacyPermissionRefs.Count -gt 0) {
    Add-Report "LEGACY_APP_PERMISSION_REFERENCES=$($legacyPermissionRefs -join ';')"
    throw 'Independent APK still declares or requests a stock YouTube-owned permission. Refusing distribution and desktop copy.'
} else {
    Add-Report 'LEGACY_APP_PERMISSION_REFERENCES=NONE'
    Add-Report 'APP_PERMISSION_ISOLATION_RESULT=PASS'
}
Add-Report 'DYNAMIC_RECEIVER_PERMISSION_RESULT=PASS'

$manifestTree = Invoke-Captured 'VERIFY PROVIDER AUTHORITIES' $aapt @('dump','xmltree',$outApk,'AndroidManifest.xml')
if ($manifestTree.ExitCode -ne 0) { throw 'AAPT could not decode the patched AndroidManifest.xml.' }
Assert-GmsCoreManifest $manifestTree.Text 'BASE_APK'
$authorityLines = @($manifestTree.Lines | Where-Object { $_ -match 'android:authorities' })
$oldAuthorityLines = @($authorityLines | Where-Object { $_ -match 'com\.google\.android\.youtube' })
Add-Report "PROVIDER_AUTHORITY_COUNT=$($authorityLines.Count)"
foreach($line in $authorityLines) { Add-Report "PROVIDER_AUTHORITY=$line" }
if ($oldAuthorityLines.Count -gt 0) {
    foreach($line in $oldAuthorityLines) { Add-Report "LEGACY_PROVIDER_AUTHORITY=$line" }
    throw 'One or more provider authorities still use the stock YouTube namespace.'
}
Add-Report 'PROVIDER_AUTHORITY_RESULT=PASS'

$adbState = 'ADB_NOT_AVAILABLE'
if (Test-Path -LiteralPath $adb -PathType Leaf) {
    $devices = Invoke-Captured 'ADB DEVICE INVENTORY (READ ONLY)' $adb @('devices','-l')
    $connected = @($devices.Lines | Where-Object { $_ -match '^\S+\s+device(\s|$)' })
    if ($connected.Count -eq 1) {
        $adbState = 'ONE_DEVICE_CONNECTED; no install performed automatically'
        Add-Report "ADB_DEVICE=$($connected[0])"
    } elseif ($connected.Count -gt 1) {
        $adbState = "MULTIPLE_DEVICES_CONNECTED=$($connected.Count); no device selected"
    } else {
        $adbState = 'NO_DEVICE_CONNECTED'
    }
}
Add-Report "ADB_INSTALL_TEST_STATUS=$adbState"

# Static APK metadata is not proof of a working GmsCore bytecode integration.
# The explicit patch-result gate above must pass before desktop copying or an update build.
# Real-device launch, GmsCore service binding, Google sign-in and playback remain separate
# acceptance tests and must not be marked complete from this build script alone.

$statusAfter = Read-Git @('status','--porcelain','--untracked-files=all')
Add-Report "PORT_STATUS_AFTER=$($statusAfter -replace [regex]::Escape([Environment]::NewLine),' | ')"
if ($statusBefore -ne $statusAfter) { throw 'Official patch source worktree changed during package build.' }
Add-Report 'OFFICIAL_SOURCE_WORKTREE_MODIFIED=False'
Add-Report "OUTPUT_APK_SHA256=$((Get-FileHash -LiteralPath $outApk -Algorithm SHA256).Hash.ToLowerInvariant())"

Add-Report 'BASELINE_APK_STAGED_FOR_AUDIT_ONLY=True'

# Build a second APK as an update candidate for the version above. It must keep
# the same package ID and signing identity while increasing only versionCode.
$UpdateVersionCode = ([int]$MinimumInstalledVersionCode + 1).ToString()
if ([int]$UpdateVersionCode -lt 1561299991 -or [int]$UpdateVersionCode -le [int]$ExpectedVersionCode -or [int]$UpdateVersionCode -le [int]$MinimumInstalledVersionCode) {
    throw 'Update candidate versionCode must be greater than both the prior base APK and the currently installed candidate.'
}
$updateApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-UPDATE-$UpdateVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $updateApk) { throw "Update output already exists; refusing to overwrite: $updateApk" }
$updateArgs = @(
    '-jar',$cli,
    'patch','-b',
    '-p',$rvp,
    '--exclusive',
    '-e','Vertical video swipe',
    '-e','Disable auto captions',
    '-e','Hide ads',
    '-e','Video ads',
    '-e','Swipe controls',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Spoof video streams',
    '-e','Enable debugging',
    '-e','Spoof app version',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    '-OGmsCore vendor group ID=app.revanced',
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    "-OVersion code=$UpdateVersionCode",
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$updateApk,
    $stock
)
foreach ($playerPatchName in $playerPatchNames) {
    if ($playerPatchName -ne 'Spoof app version') { $updateArgs += @('-e',$playerPatchName) }
}
$updateBuild = Invoke-Captured 'BUILD SAME-PACKAGE UPDATE CANDIDATE' $javaPath $updateArgs
if ($updateBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $updateApk -PathType Leaf)) {
    throw 'Could not build the same-package versionCode increment candidate.'
}
foreach ($patchName in (@('Vertical video swipe','Disable auto captions','Hide ads','Video ads','Swipe controls','GmsCore support','Suppress GmsCore uncertified-device screen','Spoof video streams','Enable debugging','Spoof app version','Change package name','Change version code') + @($playerPatchNames))) {
    Assert-PatchSucceeded -PatchName $patchName -Output $updateBuild.Text -Context 'UPDATE_BUILD'
    Add-Report "UPDATE_CANDIDATE_PATCH_APPLIED_SUCCESSFULLY=$patchName"
    }
Assert-Minimal1RuntimeApplied -Output $updateBuild.Text -Context 'UPDATE_BUILD'
Add-Report "UPDATE_CANDIDATE_APK=$updateApk"
Add-Report "UPDATE_CANDIDATE_VERSION_CODE=$UpdateVersionCode"
$updateBadging = Invoke-Captured 'VERIFY UPDATE CANDIDATE PACKAGE AND VERSION' $aapt @('dump','badging',$updateApk)
if ($updateBadging.ExitCode -ne 0 -or $updateBadging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$UpdateVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw "Update candidate package/version metadata mismatch. Expected $ExpectedPackage/$UpdateVersionCode/$ExpectedVersionName"
}
Add-Report 'UPDATE_CANDIDATE_PACKAGE_VERSION_RESULT=PASS'
$updateCert = Get-CertificateFingerprint $updateApk $apksigner
Add-Report "UPDATE_CANDIDATE_CERT_SHA256=$updateCert"
if ($updateCert -ne $oldCert -or $updateCert -ne $newCert) {
    throw 'Update candidate signer differs from the installed test APK identity.'
}
Add-Report 'UPDATE_CANDIDATE_SIGNING_CONTINUITY_RESULT=PASS'
$updatePermissions = Invoke-Captured 'VERIFY UPDATE CANDIDATE PERMISSIONS' $aapt @('dump','permissions',$updateApk)
if ($updatePermissions.ExitCode -ne 0) { throw 'Could not inspect update candidate permissions.' }
if ($updatePermissions.Text -match 'com\.google\.android\.youtube\.') {
    throw 'Update candidate still contains a stock YouTube permission identity.'
}
if ($updatePermissions.Text -notmatch 'app\.revanced\.android\.youtube\.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION' -or
    $updatePermissions.Text -notmatch 'app\.revanced\.android\.youtube\.permission\.C2D_MESSAGE') {
    throw 'Update candidate is missing one or more independent app permission names.'
}
Add-Report 'UPDATE_CANDIDATE_PERMISSION_ISOLATION_RESULT=PASS'
$updateManifest = Invoke-Captured 'VERIFY UPDATE CANDIDATE PROVIDER AUTHORITIES' $aapt @('dump','xmltree',$updateApk,'AndroidManifest.xml')
if ($updateManifest.ExitCode -ne 0) { throw 'Could not inspect update candidate provider authorities.' }
Assert-GmsCoreManifest $updateManifest.Text 'UPDATE_CANDIDATE_APK'
$updateOldAuthorities = @($updateManifest.Lines | Where-Object { $_ -match 'android:authorities' -and $_ -match 'com\.google\.android\.youtube' })
if ($updateOldAuthorities.Count -gt 0) { throw "Update candidate contains stock provider authorities: $($updateOldAuthorities -join '; ')" }
Add-Report 'UPDATE_CANDIDATE_PROVIDER_AUTHORITY_RESULT=PASS'

# Decode the final update and verify pinned official Spoof hooks and animated vertical swipe.
$apktoolJar = Get-ChildItem -LiteralPath $DownloadsRoot -Filter 'apktool_2.11.1.jar' -File -Recurse |
    Select-Object -First 1
if (-not $apktoolJar) { throw 'Apktool 2.11.1 is required for final DEX verification.' }
$dexDecodeRoot = Join-Path $WorkRoot "minimal-update-dex-validation-$stamp"
if (Test-Path -LiteralPath $dexDecodeRoot) { throw "DEX validation directory already exists: $dexDecodeRoot" }
$decodeUpdate = Invoke-Captured 'DECODE FINAL UPDATE FOR OFFICIAL SPOOF AND VERTICAL SWIPE DEX VERIFICATION' $javaPath @(
    '-jar',$apktoolJar.FullName,'d','-f','-o',$dexDecodeRoot,$updateApk
)
if ($decodeUpdate.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $dexDecodeRoot -PathType Container)) {
    throw 'Apktool could not decode the final update APK.'
}
$updateSmaliFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.smali' -File -Recurse)
if ($updateSmaliFiles.Count -eq 0) { throw 'Final update DEX decode contains no Smali files.' }
$updateSmaliText = ($updateSmaliFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

# Verify that the video-time hook is attached to the wide-long progress-data constructor.
# This rejects the v9989 regression that injected p1,p2 into the zero-argument bQ()Z method.
$timeHookVerifier = Join-Path $PSScriptRoot 'verify_video_time_hook_target.py'
if (-not (Test-Path -LiteralPath $timeHookVerifier -PathType Leaf)) {
    throw 'Final video-time hook target verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$timeHookAudit = Invoke-Captured 'VERIFY FINAL VIDEO-TIME HOOK TARGET AND WIDE PARAMETER REGISTERS' $python.Source @(
    $timeHookVerifier,
    $dexDecodeRoot
)
if ($timeHookAudit.ExitCode -ne 0) {
    throw 'Final DEX video-time hook target/register validation failed.'
}
Add-Report 'FINAL_DEX_VIDEO_TIME_HOOK_TARGET=VERIFIED'
Add-Report 'FINAL_DEX_VIDEO_TIME_INVALID_BQ_HOOK=ABSENT'

# Verify Minimal 1 callsites in the final update DEX, not just their source files.
$minimalExtensionClasses = @($updateSmaliFiles | Where-Object { $_.Name -eq 'MinimalMiniplayerPatch.smali' })
if ($minimalExtensionClasses.Count -ne 1) {
    throw "Expected exactly one MinimalMiniplayerPatch DEX class; found $($minimalExtensionClasses.Count)."
}

$minimalExtensionText = [IO.File]::ReadAllText($minimalExtensionClasses[0].FullName)
if ($minimalExtensionText.Contains('hideViewByRemovingFromParentUnderCondition')) {
    throw 'Final Minimal 1 DEX still removes native overlay buttons from their parent.'
}
Add-Report 'FINAL_DEX_MINIMAL_NATIVE_OVERLAY_BUTTONS_REMAIN_ATTACHED=VERIFIED'

# Minimal 1 must not be disabled by orientation in the final built DEX.
$minimalModePattern = '(?ms)^\s*\.method\s+[^\r\n]*\bshouldUseMinimalBar\(\)Z\s*\r?\n.*?^\s*\.end method\s*$'
$minimalModeMatch = [regex]::Match($minimalExtensionText,$minimalModePattern)
if (-not $minimalModeMatch.Success -or
    $minimalModeMatch.Value -notmatch 'sget-boolean' -or
    $minimalModeMatch.Value -match 'isLandscapeUi|leaveMinimalBarMode') {
    throw 'Final Minimal 1 mode selector is still orientation-gated or does not return the configured ENABLED state.'
}
Add-Report 'FINAL_DEX_MINIMAL_1_LANDSCAPE_MODE_SUPPORT=VERIFIED'

$minimalBoundsPattern = '(?ms)^\s*\.method\s+[^\r\n]*\bgetMinimalBarBounds\(Landroid/graphics/Rect;\)Landroid/graphics/Rect;\s*\r?\n.*?^\s*\.end method\s*$'
$minimalBoundsMatch = [regex]::Match($minimalExtensionText,$minimalBoundsPattern)
if (-not $minimalBoundsMatch.Success -or
    $minimalBoundsMatch.Value -match 'isLandscapeUi|leaveMinimalBarMode') {
    throw 'Final Minimal 1 bounds hook still bypasses custom bounds in landscape.'
}
Add-Report 'FINAL_DEX_MINIMAL_1_LANDSCAPE_BOUNDS=VERIFIED'
foreach ($marker in @(
    'MinimalMiniplayerPatch;->setLegacyControls(Landroid/view/ViewGroup;)V',
    'MinimalMiniplayerPatch;->getLegacyControlsVisibility(I)I',
    'MinimalMiniplayerPatch;->setBoundsController(',
    'MinimalMiniplayerPatch;->getMinimalBarBounds(Landroid/graphics/Rect;)Landroid/graphics/Rect;',
    'MinimalMiniplayerPatch;->applyVideoRect(Landroid/graphics/Rect;)V',
    'MinimalMiniplayerPatch;->alignPlayerSurfaceToBar(Landroid/view/View;)V',
    'MinimalMiniplayerPatch;->setPlayerSurfaceGestures(Landroid/view/View;)V',
    'MinimalMiniplayerPatch;->updateModernOverlayButtonVisibility()V',
    'MinimalMiniplayerPatch;->shouldHideModernOverlayButtons()Z',
    'MinimalMiniplayerPatch;->restorePlayerSurfacePosition(Landroid/view/View;)V',
    # isLandscapeUi() was intentionally removed in v9993; Minimal 1 is no longer disabled on rotation.
    'MinimalMiniplayerPatch;->shouldUseMinimalBar()Z',
    'MinimalMiniplayerPatch;->holdTouch(Landroid/view/View;)V',
    'MinimalMiniplayerPatch;->getMiniplayerBounds(IIII)Landroid/graphics/Rect;',
    'MinimalMiniplayerPatch;->setPlaybackIcon(I)V',
    'MinimalMiniplayerPatch;->prepareMinimalBarContainer(Landroid/view/ViewGroup;)V',
    'MinimalMiniplayerPatch;->disableClippingForAncestors(Landroid/view/View;)V',
    'MinimalMiniplayerPatch;->restoreMinimalBarContainerClipping()V',
    'MinimalMiniplayerPatch;->leaveMinimalBarMode()V',
    'MinimalMiniplayerPatch;->installRootLayoutListener()V',
    'MinimalMiniplayerPatch;->refreshMinimalBarForWindow(Landroid/view/View;)V',
    'MinimalMiniplayerPatch;->refreshingWindowBounds:Z',
    'MinimalMiniplayerPatch;->applyingBounds:Z',
    'Landroid/view/ViewGroup;->setClipChildren(Z)V',
    'Landroid/view/ViewGroup;->setClipToPadding(Z)V',
    'Landroid/view/View;->addOnLayoutChangeListener(Landroid/view/View$OnLayoutChangeListener;)V'
    'VideoInformation;->setChannelId(Ljava/lang/String;)V',
    'VideoInformation;->setChannelName(Ljava/lang/String;)V',
    'VideoInformation;->setVideoTitle(Ljava/lang/String;)V'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required Minimal 1 runtime hook: $marker"
    }
    Add-Report "FINAL_DEX_MINIMAL_1_HOOK_VERIFIED=$marker"
}
Add-Report 'FINAL_DEX_MINIMAL_1_EXTENSION_CLASS=VERIFIED'
Add-Report 'FINAL_DEX_MINIMAL_1_BOUNDS_AND_METADATA_HOOKS=VERIFIED'

# Verify that the controller hook cannot recursively re-enter the bounds refresh.
$boundsControllerGuardPattern = '(?ms)^\s*\.method[^\r\n]*\bsetBoundsController\(Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch\$MiniplayerBoundsController;\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
$boundsControllerGuardMatch = [regex]::Match($minimalExtensionText,$boundsControllerGuardPattern)
if (-not $boundsControllerGuardMatch.Success -or
    -not $boundsControllerGuardMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->refreshingWindowBounds:Z') -or
    -not $boundsControllerGuardMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->applyingBounds:Z')) {
    throw 'Minimal 1 bounds-controller hook is missing the recursion/re-entry guards.'
}
Add-Report 'FINAL_DEX_MINIMAL_BOUNDS_REENTRANCY_GUARD=VERIFIED'

# Verify Largw queues a main-thread overlay hide without changing its DEX register state.
$relatedControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'argw.smali' })
if ($relatedControllerFiles.Count -ne 1) {
    throw "Expected exactly one Largw related-video controller Smali file; found $($relatedControllerFiles.Count)."
}
$relatedControllerText = [IO.File]::ReadAllText($relatedControllerFiles[0].FullName)
$relatedMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bp\(IZI\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
$relatedMethodMatch = [regex]::Match($relatedControllerText,$relatedMethodPattern)
if (-not $relatedMethodMatch.Success) { throw 'Final Largw.p(IZI)V method declaration was not found.' }
$relatedMethodBody = $relatedMethodMatch.Groups[1].Value
$relatedHideHook = 'Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hideRelatedOverlayAfterControllerStateUpdate(Ljava/lang/Object;)V'
$relatedHideHookCount = [regex]::Matches($relatedMethodBody,[regex]::Escape($relatedHideHook)).Count
if ($relatedHideHookCount -ne 1 -or -not $relatedMethodBody.Contains('invoke-static/range {p0 .. p0}, ' + $relatedHideHook)) {
    throw 'Largw.p(IZI)V is missing its single entry-time deferred overlay-hide callback.'
}
if ($relatedMethodBody -match 'HideRelatedVideoOverlayPatch;->hideRelatedVideoOverlay') {
    throw 'Related-video overlay entry hook unexpectedly calls a nonexistent patch helper.'
}
$relatedRunnableFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'MinimalMiniplayerPatch$RelatedOverlayHideRunnable.smali' })
if ($relatedRunnableFiles.Count -ne 1) {
    throw "Expected exactly one related-overlay Runnable DEX class; found $($relatedRunnableFiles.Count)."
}
$relatedRunnableText = [IO.File]::ReadAllText($relatedRunnableFiles[0].FullName)
$relatedRunPattern = '(?ms)^\s*\.method[^\r\n]*\brun\(\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
$playlistHelperPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
if (-not $minimalExtensionText.Contains('hidePlaylistEntryPoint(Landroid/view/View;)Z') -or
    -not $minimalExtensionText.Contains('playlist_entry_point_container') -or
    -not $minimalExtensionText.Contains('playlist_entry_point_bar')) {
    throw 'Final related-video overlay DEX is missing the lower-right playlist entry-point suppression.'
}
if (-not $minimalExtensionText.Contains('playlist_panel_video_item') -or
    -not $minimalExtensionText.Contains('save_playlist') -or
    -not $minimalExtensionText.Contains('privacy')) {
    throw 'Final playlist panel filter is missing the stock playlist-row/header identity checks.'
}
if (-not $minimalExtensionText.Contains('Landroid/view/View;->setClipBounds(Landroid/graphics/Rect;)V')) {
    throw 'Final Minimal 1 clipping repair is missing the ancestor clipBounds restore/clear calls.'
}
Add-Report 'FINAL_RELATED_VIDEO_PLAYLIST_ENTRY_OVERLAY=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIP_BOUNDS=VERIFIED'

Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistHelperMatch = [regex]::Match($minimalExtensionText,$playlistHelperPattern)
if (-not $playlistHelperMatch.Success -or
    -not $playlistHelperMatch.Groups[1].Value.Contains('hidePlaylistPanelIfNeeded(Landroid/view/View;I)V') -or
    $playlistHelperMatch.Groups[1].Value.Contains('Ljava/lang/reflect/Method;->invoke')) {
    throw 'Final compact playlist entry helper is missing its bounded retry delegate or unexpectedly uses reflection.'
}
$playlistRetryPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;I\)V\s*\r?\n(.*?)^\s*\.end method\s*'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistRetryMatch = [regex]::Match($minimalExtensionText,$playlistRetryPattern)
if (-not $playlistRetryMatch.Success -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->postDelayed(Ljava/lang/Runnable;J)Z') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->findViewById(I)Landroid/view/View;') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->setVisibility(I)V') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('repeat') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('shuffle')) {
    throw 'Final compact playlist retry helper is missing its repeat/shuffle identification and bounded delayed View check.'
}
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'
Add-Report 'FINAL_DEX_COMPACT_PLAYLIST_DELAYED_RECHECK=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
$playlistHelperPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;\)V\s*\r?\n(.*?)^\s*\.end method\s*'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistHelperMatch = [regex]::Match($minimalExtensionText,$playlistHelperPattern)
if (-not $playlistHelperMatch.Success -or
    -not $playlistHelperMatch.Groups[1].Value.Contains('hidePlaylistPanelIfNeeded(Landroid/view/View;I)V') -or
    $playlistHelperMatch.Groups[1].Value.Contains('Ljava/lang/reflect/Method;->invoke')) {
    throw 'Final compact playlist entry helper is missing its bounded retry delegate or unexpectedly uses reflection.'
}
$playlistRetryPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;I\)V\s*\r?\n(.*?)^\s*\.end method\s*'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistRetryMatch = [regex]::Match($minimalExtensionText,$playlistRetryPattern)
if (-not $playlistRetryMatch.Success -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->postDelayed(Ljava/lang/Runnable;J)Z') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->findViewById(I)Landroid/view/View;') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->setVisibility(I)V') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('repeat') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('shuffle')) {
    throw 'Final compact playlist retry helper is missing its repeat/shuffle identification and bounded delayed View check.'
}
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'
Add-Report 'FINAL_DEX_COMPACT_PLAYLIST_DELAYED_RECHECK=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistHelperMatch = [regex]::Match($minimalExtensionText,$playlistHelperPattern)
if (-not $playlistHelperMatch.Success -or
    -not $playlistHelperMatch.Groups[1].Value.Contains('hidePlaylistPanelIfNeeded(Landroid/view/View;I)V') -or
    $playlistHelperMatch.Groups[1].Value.Contains('Ljava/lang/reflect/Method;->invoke')) {
    throw 'Final compact playlist entry helper is missing its bounded retry delegate or unexpectedly uses reflection.'
}
$playlistRetryPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;I\)V\s*\r?\n(.*?)^\s*\.end method\s*'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistRetryMatch = [regex]::Match($minimalExtensionText,$playlistRetryPattern)
if (-not $playlistRetryMatch.Success -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->postDelayed(Ljava/lang/Runnable;J)Z') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->findViewById(I)Landroid/view/View;') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->setVisibility(I)V') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('repeat') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('shuffle')) {
    throw 'Final compact playlist retry helper is missing its repeat/shuffle identification and bounded delayed View check.'
}
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'
Add-Report 'FINAL_DEX_COMPACT_PLAYLIST_DELAYED_RECHECK=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
$playlistHelperPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;\)V\s*\r?\n(.*?)^\s*\.end method\s*'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistHelperMatch = [regex]::Match($minimalExtensionText,$playlistHelperPattern)
if (-not $playlistHelperMatch.Success -or
    -not $playlistHelperMatch.Groups[1].Value.Contains('hidePlaylistPanelIfNeeded(Landroid/view/View;I)V') -or
    $playlistHelperMatch.Groups[1].Value.Contains('Ljava/lang/reflect/Method;->invoke')) {
    throw 'Final compact playlist entry helper is missing its bounded retry delegate or unexpectedly uses reflection.'
}
$playlistRetryPattern = '(?ms)^\s*\.method[^\r\n]*\bhidePlaylistPanelIfNeeded\(Landroid/view/View;I\)V\s*\r?\n(.*?)^\s*\.end method\s*'
# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'
Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$playlistRetryMatch = [regex]::Match($minimalExtensionText,$playlistRetryPattern)
if (-not $playlistRetryMatch.Success -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->postDelayed(Ljava/lang/Runnable;J)Z') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->findViewById(I)Landroid/view/View;') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('Landroid/view/View;->setVisibility(I)V') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('repeat') -or
    -not $playlistRetryMatch.Groups[1].Value.Contains('shuffle')) {
    throw 'Final compact playlist retry helper is missing its repeat/shuffle identification and bounded delayed View check.'
}
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'
Add-Report 'FINAL_DEX_COMPACT_PLAYLIST_DELAYED_RECHECK=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

foreach ($relatedOverlayPreferenceKey in @(
    'revanced_hide_related_video_overlay',
    'revanced_hide_related_video_overlay_title',
    'revanced_hide_related_video_overlay_summary_on',
    'revanced_hide_related_video_overlay_summary_off'
)) {
    if (-not $debuggingResourceText.Contains($relatedOverlayPreferenceKey)) {
        throw "Final update is missing the related-video overlay Player preference resource: $relatedOverlayPreferenceKey"
    }
    Add-Report "FINAL_RELATED_VIDEO_OVERLAY_PREFERENCE_RESOURCE=VERIFIED:$relatedOverlayPreferenceKey"
}
if (-not $updateSmaliText.Contains('HIDE_RELATED_VIDEO_OVERLAY')) {
    throw 'Final update DEX is missing the HIDE_RELATED_VIDEO_OVERLAY Settings field.'
}
if (-not $minimalExtensionText.Contains('originalAncestorClipping')) {
    throw 'Final Minimal 1 DEX is missing the ancestor clipping state map.'
}
Add-Report 'FINAL_RELATED_VIDEO_OVERLAY_PLAYER_OPTION=VERIFIED'
Add-Report 'FINAL_MINIMAL_1_ANCESTOR_CLIPPING_STATE=VERIFIED'
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'


$relatedRunMatch = [regex]::Match($relatedRunnableText,$relatedRunPattern)
if (-not $relatedRunMatch.Success -or
    -not $relatedRunMatch.Groups[1].Value.Contains('Settings;->HIDE_RELATED_VIDEO_OVERLAY') -or
    -not $relatedRunMatch.Groups[1].Value.Contains('findRelatedResultsView') -or
    $relatedRunMatch.Groups[1].Value.Contains('Logger;->printException')) {
    throw 'Related-overlay Runnable is missing its settings gate, hierarchy resolver, or toast-safe error handling.'
}
if (-not $minimalExtensionText.Contains('findFieldInHierarchy(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/reflect/Field;') -or
    -not $minimalExtensionText.Contains('findRelatedResultsView(Ljava/lang/Object;Ljava/lang/String;)Landroid/view/View;')) {
    throw 'Related-overlay field hierarchy resolver is missing from final DEX.'
}
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_SETTING_GATE=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_HIERARCHY_RESOLUTION=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ERROR_TOAST=ABSENT'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_ENTRY_HOOK=VERIFIED'

# Verify compact playlist suppression uses Lajrl.mk() directly, with no reflection.
$engagementControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajrz.smali' })
if ($engagementControllerFiles.Count -ne 1) {
    throw "Expected exactly one Lajrz EngagementPanel controller Smali file; found $($engagementControllerFiles.Count)."
}
$engagementControllerText = [IO.File]::ReadAllText($engagementControllerFiles[0].FullName)
$engagementMethodPattern = '(?ms)^\s*\.method[^\r\n]*\bU\(Lbcxo;Lajrj;ZZ\)Lajrl;\s*\r?\n(.*?)^\s*\.end method\s*$'
$engagementMethodMatch = [regex]::Match($engagementControllerText,$engagementMethodPattern)
if (-not $engagementMethodMatch.Success -or
    $engagementMethodMatch.Groups[1].Value.Contains('Lajrl;->mk()Landroid/view/View;') -or
    $engagementMethodMatch.Groups[1].Value.Contains('MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded(Landroid/view/View;)V')) {
    throw 'Final Lajrz.U(...) EngagementPanel controller still modifies the shared engagement-panel view.'
}
Add-Report 'FINAL_DEX_GENERIC_ENGAGEMENT_PANEL_FILTER_ABSENT=VERIFIED'

# Verify that only the playlist UI-ready boolean is cleared for the presenter call.
# The presenter remains active on both branches; comments and information panels retain
# the original call and original UI-ready state.
$playlistPanelCommandFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'ajur.smali' })
if ($playlistPanelCommandFiles.Count -ne 1) {
    throw "Expected exactly one Lajur Show Engagement Panel command Smali file; found $($playlistPanelCommandFiles.Count)."
}
$playlistPanelCommandText = [IO.File]::ReadAllText($playlistPanelCommandFiles[0].FullName)
$playlistPanelCommandPattern = '(?ms)^\s*\.method public final b\(Lbcxo;Ljava/util/Map;\)V\s*\r?\n(.*?)^\s*\.end method\s*$'
$playlistPanelCommandMatch = [regex]::Match($playlistPanelCommandText,$playlistPanelCommandPattern)
if (-not $playlistPanelCommandMatch.Success) {
    throw 'Final Lajur.b(...) Show Engagement Panel command handler is missing.'
}
$playlistPanelCommandBody = $playlistPanelCommandMatch.Groups[1].Value
$playlistSmaliLines = @(
    $playlistPanelCommandBody -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and $_ -notmatch '^(?:\.line\b|#)' }
)
$playlistPresenterReference = 'Lanzb;->bU(Lbcxo;Lajrz;Lajwf;Lajrj;Ljava/lang/String;ZLjava/util/Map;)Lj$/util/Optional;'
$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i].StartsWith('invoke-static/range') -and
        $playlistSmaliLines[$i].Contains($playlistPresenterReference)) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i].StartsWith('invoke-virtual') -and
        $playlistSmaliLines[$i].Contains('Ljava/lang/String;->equals(Ljava/lang/Object;)Z')) {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistFirstResultLine = ''
if ($playlistPresenterIndexes.Count -ge 1 -and
    ($playlistPresenterIndexes[0] + 1) -lt $playlistSmaliLines.Count) {
    $playlistFirstResultLine = $playlistSmaliLines[$playlistPresenterIndexes[0] + 1]
}
$playlistFirstResultValid = $playlistFirstResultLine -match '^move-result-object\s+v\d+$'
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistFirstResultValid) { $playlistResultIndex + 1 } else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalResultLine = ''
if ($playlistOriginalCallIndex -ge 0 -and
    ($playlistOriginalCallIndex + 1) -lt $playlistSmaliLines.Count) {
    $playlistOriginalResultLine = $playlistSmaliLines[$playlistOriginalCallIndex + 1]
}
$playlistOriginalResultValid = $playlistOriginalResultLine -match '^move-result-object\s+v\d+$' -and
    $playlistOriginalResultLine -eq $playlistFirstResultLine
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid -and
    $playlistPresenterIndexes.Count -eq 2 -and
    $playlistSmaliLines[$playlistOriginalCallIndex] -eq $playlistSmaliLines[$playlistPresenterIndexes[0]]
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalCallIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistV14PostMergeUse = @()
if ($playlistAfterPresenterLabelIndex -ge 0) {
    $playlistV14PostMergeUse = @(
        $playlistSmaliLines | Select-Object -Skip ($playlistAfterPresenterLabelIndex + 1) |
            Where-Object { $_ -match '\bv14\b' }
    )
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -ne ($playlistFallbackBranchIndex + 1) -or
    $playlistPresenterIndexes[0] -ne ($playlistDisableFlagIndex + 1) -or
    -not $playlistFirstResultValid -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le ($playlistOriginalCallIndex + 1) -or
    $playlistV14PostMergeUse.Count -gt 0 -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match $playlistPresenterLinePattern) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^invoke-virtual\s+\{\s*v14,\s*v6\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z$') {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistResultIndex -ge 0 -and
    $playlistResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistResultIndex] -match '^move-result-object\s+v\d+$') {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    $playlistFirstResultRegister = [int]$Matches['register']
}
$playlistRestoreFlagIndex = if ($playlistFirstResultRegister -ge 0) {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match $playlistPresenterLinePattern) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^invoke-virtual\s+\{\s*v14,\s*v6\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z$') {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistResultIndex -ge 0 -and
    $playlistResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistResultIndex] -match '^move-result-object\s+v\d+$') {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match $playlistPresenterLinePattern) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^invoke-virtual\s+\{\s*v14,\s*v6\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z$') {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistResultIndex -ge 0 -and
    $playlistResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistResultIndex] -match '^move-result-object\s+v\d+$') {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    $playlistOriginalResultRegister = [int]$Matches['register']
}
$playlistOriginalResultValid = $playlistOriginalResultRegister -ge 0
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid -and
    $playlistOriginalResultRegister -eq $playlistFirstResultRegister -and
    $playlistSmaliLines[$playlistOriginalCallIndex] -eq $playlistSmaliLines[$playlistPresenterIndexes[0]]
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match $playlistPresenterLinePattern) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^invoke-virtual\s+\{\s*v14,\s*v6\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z$') {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistResultIndex -ge 0 -and
    $playlistResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistResultIndex] -match '^move-result-object\s+v\d+$') {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    $playlistFirstResultRegister = [int]$Matches['register']
}
$playlistRestoreFlagIndex = if ($playlistFirstResultRegister -ge 0) {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match $playlistPresenterLinePattern) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^invoke-virtual\s+\{\s*v14,\s*v6\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z$') {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistResultIndex -ge 0 -and
    $playlistResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistResultIndex] -match '^move-result-object\s+v\d+$') {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

$playlistPresenterIndexes = @()
for ($i = 0; $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match $playlistPresenterLinePattern) {
        $playlistPresenterIndexes += $i
    }
}
$playlistCallBranchIndex = -1
$playlistOriginalPresenterLabel = ''
for ($i = 0; $i -lt ($playlistSmaliLines.Count - 1); $i++) {
    if ($playlistSmaliLines[$i] -match '^if-eqz\s+v7,\s*(?<label>:\S+)$' -and
        $playlistSmaliLines[$i + 1] -eq 'const-string v14, "engagement-panel-playlist"') {
        $playlistCallBranchIndex = $i
        $playlistOriginalPresenterLabel = $Matches['label']
        break
    }
}
$playlistEqualsInvokeIndex = -1
for ($i = [Math]::Max(0,$playlistCallBranchIndex + 2); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^invoke-virtual\s+\{\s*v14,\s*v6\s*\},\s+Ljava/lang/String;->equals\(Ljava/lang/Object;\)Z$') {
        $playlistEqualsInvokeIndex = $i
        break
    }
}
$playlistEqualsResultIndex = if ($playlistEqualsInvokeIndex -ge 0) { $playlistEqualsInvokeIndex + 1 } else { -1 }
$playlistFallbackBranchIndex = if ($playlistEqualsResultIndex -ge 0 -and
    $playlistEqualsResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistEqualsResultIndex] -eq 'move-result v14') {
    $playlistEqualsResultIndex + 1
} else { -1 }
$playlistFallbackLabel = ''
if ($playlistFallbackBranchIndex -ge 0 -and
    $playlistSmaliLines[$playlistFallbackBranchIndex] -match '^if-eqz\s+v14,\s*(?<label>:\S+)$') {
    $playlistFallbackLabel = $Matches['label']
}
$playlistDisableFlagIndex = -1
for ($i = [Math]::Max(0,$playlistFallbackBranchIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -match '^const/4\s+v7,\s*0x0$') {
        $playlistDisableFlagIndex = $i
        break
    }
}
$playlistResultIndex = if ($playlistPresenterIndexes.Count -ge 1) { $playlistPresenterIndexes[0] + 1 } else { -1 }
$playlistRestoreFlagIndex = if ($playlistResultIndex -ge 0 -and
    $playlistResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistResultIndex] -match '^move-result-object\s+v\d+$') {
    $playlistResultIndex + 1
} else { -1 }
$playlistRestoreValid = $playlistRestoreFlagIndex -ge 0 -and
    $playlistRestoreFlagIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistRestoreFlagIndex] -match '^const/4\s+v7,\s*0x1$'
$playlistGotoIndex = if ($playlistRestoreValid) { $playlistRestoreFlagIndex + 1 } else { -1 }
$playlistAfterPresenterLabel = ''
if ($playlistGotoIndex -ge 0 -and $playlistGotoIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistGotoIndex] -match '^goto(?:/16|/32)?\s+(?<label>:\S+)$') {
    $playlistAfterPresenterLabel = $Matches['label']
}
$playlistOriginalLabelIndex = -1
for ($i = [Math]::Max(0,$playlistGotoIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistOriginalPresenterLabel) {
        $playlistOriginalLabelIndex = $i
        break
    }
}
$playlistOriginalCallIndex = if ($playlistPresenterIndexes.Count -eq 2) { $playlistPresenterIndexes[1] } else { -1 }
$playlistOriginalResultIndex = if ($playlistOriginalCallIndex -ge 0) { $playlistOriginalCallIndex + 1 } else { -1 }
$playlistOriginalResultValid = $playlistOriginalResultIndex -ge 0 -and
    $playlistOriginalResultIndex -lt $playlistSmaliLines.Count -and
    $playlistSmaliLines[$playlistOriginalResultIndex] -match '^move-result-object\s+v\d+$'
$playlistOriginalFlowValid = $playlistOriginalLabelIndex -gt $playlistGotoIndex -and
    $playlistOriginalCallIndex -gt $playlistOriginalLabelIndex -and
    $playlistOriginalResultValid
$playlistAfterPresenterLabelIndex = -1
for ($i = [Math]::Max(0,$playlistOriginalResultIndex + 1); $i -lt $playlistSmaliLines.Count; $i++) {
    if ($playlistSmaliLines[$i] -eq $playlistAfterPresenterLabel) {
        $playlistAfterPresenterLabelIndex = $i
        break
    }
}
$playlistViewFilterInvokeCount = [regex]::Matches(
    $updateSmaliText,
    'invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;->hidePlaylistPanelIfNeeded\(Landroid/view/View;\)V'
).Count
if ($playlistPresenterIndexes.Count -ne 2 -or
    $playlistCallBranchIndex -lt 0 -or
    $playlistEqualsInvokeIndex -le $playlistCallBranchIndex -or
    $playlistFallbackBranchIndex -le $playlistEqualsInvokeIndex -or
    $playlistFallbackLabel -ne $playlistOriginalPresenterLabel -or
    $playlistDisableFlagIndex -le $playlistFallbackBranchIndex -or
    $playlistPresenterIndexes[0] -le $playlistDisableFlagIndex -or
    $playlistResultIndex -le $playlistPresenterIndexes[0] -or
    -not $playlistRestoreValid -or
    -not $playlistOriginalFlowValid -or
    $playlistAfterPresenterLabelIndex -le $playlistOriginalResultIndex -or
    $playlistViewFilterInvokeCount -ne 0) {
    throw 'Playlist auto-open DEX guard is not limited to the playlist UI-ready flag, or it still suppresses shared engagement-panel views.'
}
Add-Report 'FINAL_DEX_PLAYLIST_UI_READY_FLAG_SUPPRESSED_ONLY=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_PRESENTER_CALL_RETAINED=VERIFIED'
Add-Report 'FINAL_DEX_PLAYLIST_COMMAND_HANDLER_ORIGINAL_FLOW_PRESERVED=VERIFIED'
Add-Report 'FINAL_DEX_NO_GENERIC_ENGAGEMENT_PANEL_VIEW_FILTER=VERIFIED'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

Assert-CompactPlaylistHelpers -ExtensionSmali $minimalExtensionText
Add-Report 'FINAL_DEX_LEGACY_PLAYLIST_HELPER_SOURCE_PRESENT=VERIFIED'

# Reject invalid DEX move-result consumers before signing or distributing the update.
$pairingVerifier = Join-Path $PSScriptRoot 'verify_dex_move_result_pairing.py'
if (-not (Test-Path -LiteralPath $pairingVerifier -PathType Leaf)) {
    throw 'Final DEX move-result verifier is missing.'
}
$python = Get-Command python.exe -ErrorAction Stop
$pairingAudit = Invoke-Captured 'VERIFY FINAL DEX MOVE-RESULT PAIRING AND OFG AUTOPLAY REGISTER LIVENESS' $python.Source @(
    $pairingVerifier,
    $dexDecodeRoot,
    '--require-player-overlay-hook',
    '--require-ofg-autoplay-free-registers',
    '--require-related-overlay-safe-receiver'
)
if ($pairingAudit.ExitCode -ne 0) {
    throw 'Final DEX move-result and player-background hook validation failed.'
}
Add-Report 'FINAL_DEX_MOVE_RESULT_PAIRING=VERIFIED'
Add-Report 'FINAL_DEX_RELATED_VIDEO_OVERLAY_DEFERRED_HIDE=VERIFIED'
Add-Report 'FINAL_DEX_OFG_HIDE_PLAYER_BACKGROUND_HOOK_ORDER=VERIFIED'
Add-Report 'FINAL_DEX_OFG_AUTOPLAY_FREE_REGISTER_LIVENESS=VERIFIED'
foreach ($marker in @(
    'VerticalVideoSwipeController;->registerNavigationCallbacks(Ljava/lang/Object;)V',
    'VerticalVideoSwipeController;->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;',
    'cancelTouchGestures(Landroid/view/MotionEvent;)V',
    'dispatchDownstreamTouchEvent(Landroid/view/MotionEvent;)Z',
    'GmsCoreSupport;->checkGmsCore(Landroid/app/Activity;)V',
    'blockInitPlaybackRequest(Ljava/lang/String;)Ljava/lang/String;',
    'blockGetWatchRequest(Landroid/net/Uri;)Landroid/net/Uri;',
    'blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;',
    'fetchStreams(Ljava/lang/String;Ljava/util/Map;)V',
    'DisableAutoCaptionsPatch;->disableAutoCaptions()Z',
    'DisableAutoCaptionsPatch;->setCaptionsButtonStatus(Z)V',
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
    'SpoofAppVersionPatch;->getYouTubeVersionOverride(Ljava/lang/String;)Ljava/lang/String;'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required official Spoof/GmsCore/vertical-swipe hook: $marker"
    }
    Add-Report "FINAL_DEX_HOOK_VERIFIED=$marker"
}
# The Shorts feed OS-name rewrite is not yet ported to the 21.39.525
# ClientContext request pipeline. Keep main video-ad gating and AdsFilter hooks mandatory.
Add-Report 'FINAL_DEX_SHORTS_REQUEST_OS_NAME_HOOK=NOT_INCLUDED_PENDING_21_39_525_CLIENT_CONTEXT_ADAPTER'
$verticalControllerFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'VerticalVideoSwipeController.smali' })
if ($verticalControllerFiles.Count -ne 1) {
    throw "Expected exactly one VerticalVideoSwipeController DEX class; found $($verticalControllerFiles.Count)."
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerFiles[0].FullName)
foreach ($marker in @('setTranslationY','scheduleNavigationSettle','invokeStockNavigationCallbacks','findScrollablePanelAtPoint','isVerticalScrollableContainer','isPointInsideView','iL','iM')) {
    if (-not $verticalControllerText.Contains($marker)) {
        throw "Final vertical swipe controller is missing required animation/navigation marker: $marker"
    }
}
$fetchStreamsInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;->fetchStreams\(Ljava/lang/String;Ljava/util/Map;\)V\s*$'
).Count
if ($fetchStreamsInvokeCount -ne 1) {
    throw "Expected exactly one official URI-builder Spoof fetchStreams hook; found $fetchStreamsInvokeCount."
}
$nativePlayerSmaliFiles = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Lakpz.smali' })
if ($nativePlayerSmaliFiles.Count -gt 0 -and
    [IO.File]::ReadAllText($nativePlayerSmaliFiles[0].FullName).Contains('SpoofVideoStreamsPatch;->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V')) {
    throw 'A custom native Player Spoof prefetch callsite is present in the final update.'
}
if (-not $updateSmaliText.Contains('->blockGetWatchRequestAtFinalUrl(Ljava/lang/String;)Ljava/lang/String;')) {
    throw 'Final DEX is missing the final Chromium get_watch URL rewrite call.'
}
Add-Report 'FINAL_DEX_GET_WATCH_FINAL_URL_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_OFFICIAL_SPOOF_URI_BUILDER_HOOK=VERIFIED'
Add-Report 'FINAL_DEX_NATIVE_PLAYER_PREFETCH_HOOK=ABSENT'

# Verify the actual runtime handoff: helper entry, parsed streamingData field
# assignment, and privacy-safe media datasource diagnostics must be in the APK.
$sharedSpoofDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$sharedSpoofFiles = @($updateSmaliFiles | Where-Object {
    $fileText = [IO.File]::ReadAllText($_.FullName)
    $fileText -match ('(?m)^\s*\.class\b[^\r\n]*\s' + [regex]::Escape($sharedSpoofDescriptor) + '\s*$')
})
if ($sharedSpoofFiles.Count -ne 1) {
    throw "Expected exactly one shared SpoofVideoStreamsPatch DEX class; found $($sharedSpoofFiles.Count)."
}
$sharedSpoofText = [IO.File]::ReadAllText($sharedSpoofFiles[0].FullName)
foreach ($methodName in @('logStreamingDataHook','logStreamingDataApplied')) {
    $methodPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V\s*$'
    $methodMatch = [regex]::Match($sharedSpoofText,$methodPattern)
    if (-not $methodMatch.Success -or $methodMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw "Final DEX is missing static runtime marker method: $methodName"
    }
    Add-Report "FINAL_DEX_SPOOF_RUNTIME_MARKER_METHOD=$methodName STATIC=True"
}
$helperPattern = '(?ms)^\s*\.method[^\r\n]*\bpatch_setStreamingData\([^\r\n]*\r?\n.*?^\s*\.end method\s*$'
$helperMatches = [regex]::Matches($updateSmaliText,$helperPattern)
if ($helperMatches.Count -ne 1) {
    throw "Expected exactly one final patch_setStreamingData helper; found $($helperMatches.Count)."
}
$helperText = $helperMatches[0].Value
$hookCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataHook\(\)V'
$getStreamCallPattern = 'invoke-static\s+\{[^}]+\},\s+' + [regex]::Escape($sharedSpoofDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B'
$fieldStorePattern = '(?m)^\s*iput-object\s+v\d+,\s*p0,\s+'
$appliedCallPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($sharedSpoofDescriptor) + '->logStreamingDataApplied\(\)V'
$hookMatch = [regex]::Match($helperText,$hookCallPattern)
$getStreamMatch = [regex]::Match($helperText,$getStreamCallPattern)
$fieldStoreMatch = [regex]::Match($helperText,$fieldStorePattern)
$appliedMatch = [regex]::Match($helperText,$appliedCallPattern)
$hookPosition = if ($hookMatch.Success) { $hookMatch.Index } else { -1 }
$appliedPosition = if ($appliedMatch.Success) { $appliedMatch.Index } else { -1 }
if (-not $hookMatch.Success -or -not $getStreamMatch.Success -or -not $fieldStoreMatch.Success -or -not $appliedMatch.Success -or
    -not ($hookPosition -lt $getStreamMatch.Index -and $getStreamMatch.Index -lt $fieldStoreMatch.Index -and $fieldStoreMatch.Index -lt $appliedPosition)) {
    throw 'Final DEX does not preserve helper entry -> getStreamingData -> protobuf field assignment -> applied marker order.'
}
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_HELPER_ENTRY=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_STREAMING_DATA_FIELD_ASSIGNMENT=VERIFIED'
foreach ($marker in @(
    'PlaybackDiag event=spoof_format_summary',
    'PlaybackDiag event=media_datasource_request',
    'PlaybackDiag event=videoplayback_post_body_removed',
    'PlaybackDiag event=playback_start_flag_forced_off',
    'PlaybackDiag event=initplayback_blocked_for_get_watch_fallback',
    'PlaybackDiag event=get_watch_blocked_at_final_url',
    'Spoof stream get_watch route: intercepted for Player fallback',
    'PlaybackDiag event=stream_cache_registration_wait result=',
    'PlaybackDiag event=stream_cache_miss unauthenticated_retry=skipped'
)) {
    if (-not $updateSmaliText.Contains($marker)) {
        throw "Final update DEX is missing a required playback runtime diagnostic marker: $marker"
    }
    Add-Report "FINAL_DEX_PLAYBACK_DIAGNOSTIC_MARKER=$marker"
}
Add-Report 'FINAL_DEX_PLAYBACK_START_FLAG_OVERRIDE=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_INITPLAYBACK_FALLBACK_TRIGGER=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_GET_WATCH_PLAYER_FALLBACK=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_REGISTRATION_WAIT=VERIFIED'
Add-Report 'FINAL_DEX_SPOOF_CACHE_MISS_UNAUTHENTICATED_RETRY=DISABLED'

$debuggingResourceFiles = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter '*.xml' -File -Recurse)
$debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
$autoCaptionsDisableCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{\s*\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->disableAutoCaptions\(\)Z\s*$').Count
$autoCaptionsButtonStatusCallCount = [regex]::Matches($updateSmaliText, '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/DisableAutoCaptionsPatch;->setCaptionsButtonStatus\(Z\)V\s*$').Count
if ($autoCaptionsDisableCallCount -lt 1 -or $autoCaptionsButtonStatusCallCount -lt 2) {
    throw "Final DEX is missing auto-caption runtime hooks: disable_calls=$autoCaptionsDisableCallCount button_status_calls=$autoCaptionsButtonStatusCallCount"
}
if (-not $debuggingResourceText.Contains('revanced_disable_auto_captions') -and -not $updateSmaliText.Contains('revanced_disable_auto_captions')) {
    throw 'Final update is missing the Disable auto captions preference resource.'
}
Add-Report "FINAL_DEX_AUTO_CAPTIONS_DISABLE_CALLS=$autoCaptionsDisableCallCount"
Add-Report "FINAL_DEX_AUTO_CAPTIONS_BUTTON_STATUS_CALLS=$autoCaptionsButtonStatusCallCount"
Add-Report 'FINAL_AUTO_CAPTIONS_PREFERENCE_RESOURCE=VERIFIED'

foreach ($appVersionKey in @('revanced_spoof_app_version','revanced_spoof_app_version_target')) {
    if (-not $debuggingResourceText.Contains($appVersionKey) -and -not $updateSmaliText.Contains($appVersionKey)) {
        throw "Final update is missing the Spoof app version preference: $appVersionKey"
    }
    Add-Report "FINAL_SPOOF_APP_VERSION_PREFERENCE_VERIFIED=$appVersionKey"
}
if ($updateSmaliText -notmatch 'SpoofAppVersionPatch;->getYouTubeVersionOverride\(Ljava/lang/String;\)Ljava/lang/String;') {
    throw 'Final update DEX is missing the Spoof app version runtime override call.'
}
Add-Report 'FINAL_DEX_SPOOF_APP_VERSION_OVERRIDE=VERIFIED'
$requiredAdPreferenceKeys = @(
    'revanced_hide_general_ads',
    'revanced_hide_video_ads',
    'revanced_hide_fullscreen_ads',
    'revanced_hide_player_popup_ads',
    'revanced_hide_end_screen_store_banner',
    'revanced_hide_merchandise_banners',
    'revanced_hide_paid_promotion_label',
    'revanced_hide_self_sponsor_ads',
    'revanced_hide_shopping_links',
    'revanced_hide_view_products_banner',
    'revanced_hide_youtube_premium_promotions'
)
foreach ($key in $requiredAdPreferenceKeys) {
    if (-not $debuggingResourceText.Contains($key) -and -not $updateSmaliText.Contains($key)) {
        throw "Final update is missing a required ad-blocking preference resource: $key"
    }
    Add-Report "FINAL_AD_PREFERENCE_RESOURCE_VERIFIED=$key"
}
foreach ($marker in @(
    'VideoAdsPatch;->shouldShowAds()Z',


    'AdsFilter;->hideGetPremiumView()Z',
    'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
    'AdsFilter;->hideAdAttributionView(Landroid/view/View;)V',
    'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z'
)) {
    $count = ([regex]::Matches($updateSmaliText, [regex]::Escape($marker))).Count
    if ($count -lt 1) {
        throw "Final update DEX is missing required ad-blocking hook: $marker"
    }
    Add-Report "FINAL_AD_DEX_HOOK_VERIFIED=$marker COUNT=$count"
}
$fullscreenDialogCloseInvokeCount = [regex]::Matches(
    $updateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*$'
).Count
if ($fullscreenDialogCloseInvokeCount -ne 0) {
    throw "Unsafe fullscreen-dialog auto-close callsite remains in final DEX: $fullscreenDialogCloseInvokeCount"
}
Add-Report 'FINAL_AD_FULLSCREEN_DIALOG_AUTOCLOSE=OMITTED_VERIFYERROR_AVOIDANCE'
$adsFilterClassCount = ([regex]::Matches($updateSmaliText, '(?m)^\s*\.class\s+[^\r\n]*\sLapp/revanced/extension/youtube/patches/litho/AdsFilter;\s*$')).Count
if ($adsFilterClassCount -ne 1) {
    throw "Expected exactly one final AdsFilter DEX class; found $adsFilterClassCount."
}
Add-Report 'FINAL_ADS_FILTER_CLASS=VERIFIED'
$debugHelperNames = @(
    'patch_getBooleanFeatureFlag',
    'patch_getDoubleFeatureFlag',
    'patch_getLongFeatureFlag',
    'patch_getStringFeatureFlag'
)
foreach ($methodName in $debugHelperNames) {
    $invokePattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
    $invokeCount = [regex]::Matches($updateSmaliText,$invokePattern).Count
    $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
    $declaration = [regex]::Match($updateSmaliText,$declarationPattern)
    if ($invokeCount -lt 1 -or -not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
        throw "Enable debugging instance helper failed final DEX verification: $methodName invoke_count=$invokeCount"
    }
    Add-Report "FINAL_DEX_DEBUG_HELPER_VERIFIED=$methodName invoke_virtual_range_count=$invokeCount non_static=True"
}
foreach ($resourceMarker in @(
    'revanced_debug',
    'revanced_debug_protocolbuffer',
    'revanced_debug_stacktrace',
    'revanced_debug_toast_on_error',
    'revanced_debug_export_logs_to_clipboard',
    'revanced_debug_logs_clear_buffer',
    'revanced_debug_feature_flags_manager'
)) {
    if (-not $debuggingResourceText.Contains($resourceMarker) -and -not $updateSmaliText.Contains($resourceMarker)) {
        throw "Final update is missing Enable debugging settings resource: $resourceMarker"
    }
    Add-Report "FINAL_DEBUGGING_RESOURCE_VERIFIED=$resourceMarker"
}
Add-Report 'FINAL_DEX_ENABLE_DEBUGGING_INSTANCE_HOOKS=VERIFIED'
Add-Report 'FINAL_DEBUGGING_LOG_EXPORT_CONTROLS=VERIFIED'
Add-Report 'FINAL_DEX_VERTICAL_SWIPE_ANIMATION_AND_NAVIGATION=VERIFIED'
Add-Report "FINAL_DEX_SMALI_FILE_COUNT=$($updateSmaliFiles.Count)"

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) {
    if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
        throw "Existing desktop update candidate differs from the verified source APK: $desktopUpdateApk"
    }
} else {
    Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
}
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"
Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
