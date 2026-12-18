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

# Add-Report is called during the Windows SDK path preflight below.
$script:reportLines = [System.Collections.Generic.List[string]]::new()

$ExpectedPortBranch = 'port/youtube-21.39.525'
$ExpectedPortHead = '5590017e457db37e5eddd69c8f8efc465da87155'
$CliHash = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
$RvpHash = $ExpectedRvpHash
$StockHash = '6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807'
$ExpectedSigningKeyHash = 'e5bde87c35f22d6ae38e7a20febfc6025a02fad1c4be3afcb0aa518bdfa03e3f'
$ExpectedSignerCertificateSha256 = '3b76e8de1711a90fe0327724911079033b53e8ccbf35c37c9e9ebfd16085a595'
$ExpectedPackage = 'app.revanced.android.youtube'
$ExpectedVersionCode = '1561299928'
$MinimumInstalledVersionCode = '1561299957'
$DiagnosticComplianceVersionCode = '1561299935'
$PreviousFullFeatureUpdateVersionCode = '1561299957'
$DiagnosticNoSpoofVersionCode = '1561299946'
$ExpectedVersionName = '21.39.525'
$OriginalApk = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.apk'
$OriginalKey = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.keystore'

$RepositoryRoot = Split-Path -Parent $PSScriptRoot
$FeatureProfilePath = Join-Path $RepositoryRoot 'compatibility/21.39.525/feature-profile.json'
if (-not (Test-Path -LiteralPath $FeatureProfilePath -PathType Leaf)) { throw "Reusable feature profile is missing: $FeatureProfilePath" }
try { $FeatureProfile = Get-Content -LiteralPath $FeatureProfilePath -Raw | ConvertFrom-Json -ErrorAction Stop } catch { throw "Could not parse reusable feature profile: $($_.Exception.Message)" }
if ($FeatureProfile.schema_version -ne 1 -or $FeatureProfile.target.youtube_version -ne $ExpectedVersionName -or $FeatureProfile.target.stock_version_code -ne $ExpectedVersionCode -or $FeatureProfile.target.stock_apk_sha256 -ne $StockHash -or $FeatureProfile.target.revanced_package -ne $ExpectedPackage) { throw 'Reusable feature profile does not match the pinned YouTube 21.39.525 target identity.' }
$excludedProbeSelectors = @('Remove background playback restrictions','Loop video','Bypass URL redirects')
if ($FeatureProfile.update_version_policy.minimum_installed_version_code_for_builder -ne $MinimumInstalledVersionCode -or $FeatureProfile.update_version_policy.previous_full_feature_update_version_code -ne $PreviousFullFeatureUpdateVersionCode -or $FeatureProfile.update_version_policy.minimum_next_update_version_code -ne '1561299958') { throw 'Reusable feature profile and builder update-version policy are inconsistent.' }
$optionalPatchCandidates = @($FeatureProfile.isolated_probe_groups | ForEach-Object { [string]$_.selector })
$allowedProbeSelectors = @('Playback speed','Video quality','Seekbar','Theme','Announcements','Pause on audio interrupt','Enable debugging','Spoof device dimensions','Check watch history domain name resolution','Open links externally','Sanitize sharing links','Hide ads','Video ads')
if ($optionalPatchCandidates.Count -ne 13 -or @($optionalPatchCandidates | Where-Object { $_ -notin $allowedProbeSelectors }).Count -ne 0 -or @($optionalPatchCandidates | Select-Object -Unique).Count -ne 13) { throw 'Feature profile must declare exactly thirteen isolated probes: four existing video groups, seven miscellaneous groups and two app-level ad-blocking patches.' }
if (@($optionalPatchCandidates | Where-Object { $_ -in $excludedProbeSelectors }).Count -ne 0) { throw 'Permanently excluded or blocked Miscellaneous selectors must never enter the isolated probe candidate set.' }
if (@($FeatureProfile.excluded_patch_policy.permanently_excluded | ForEach-Object { [string]$_.selector } | Where-Object { $_ -notin @('Remove background playback restrictions','Loop video') }).Count -ne 0 -or @($FeatureProfile.excluded_patch_policy.permanently_excluded).Count -ne 2) { throw 'Only Remove background playback restrictions and Loop video may remain permanently excluded.' }
if (@($FeatureProfile.excluded_patch_policy.blocked_until_safe_target_method_proven | ForEach-Object { [string]$_.selector }) -notcontains 'Bypass URL redirects') { throw 'Bypass URL redirects must remain blocked until a safe target method is proven.' }

if ([string]::IsNullOrWhiteSpace($RvpHash) -or $RvpHash -notmatch '^[0-9a-f]{64}\z') { throw "A valid freshly-built RVP SHA-256 is required: $RvpHash" }
foreach ($root in @($PortRoot,$WorkRoot,$DownloadsRoot,$JdkRoot,$AndroidSdkRoot,$OriginalApkDirectory,$LogRoot)) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Required directory missing: $root" }
}
if (-not (Test-Path -LiteralPath $OriginalKey -PathType Leaf)) {
    throw "Existing CLI signing keystore not found: $OriginalKey. Refusing to generate a new signing identity."
}

$script:Git = (Get-Command git -ErrorAction Stop).Source

function Read-Git([string[]]$Arguments) {
    $output = @(& $script:Git -C $PortRoot @Arguments 2>&1)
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
function Assert-PlaybackStartDescriptorHook([string]$Output,[string]$Context) {
    if ($Output -notmatch '(?m)PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=APPLIED' -or
        $Output -match '(?m)PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=SKIPPED_NO_MATCH') {
        throw "$Context did not apply the playback-start feature-flag workaround required for stream spoofing."
    }
    Add-Report "$Context PLAYBACK_START_DESCRIPTOR_FLAG_HOOK=PASS"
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
$javaDir = Split-Path -Parent $javaPath
$env:JAVA_HOME = Split-Path -Parent $javaDir
if (-not ($env:PATH -split [regex]::Escape([string][IO.Path]::PathSeparator) | Where-Object { $_ -ieq $javaDir })) {
    $env:PATH = "$javaDir$([IO.Path]::PathSeparator)$env:PATH"
}
$aaptRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/aapt.exe' } else { 'build-tools/36.0.0/aapt' }
$apksignerRelative = if ($isWindowsRunner) { 'build-tools/36.0.0/apksigner.bat' } else { 'build-tools/36.0.0/apksigner' }
$adbRelative = if ($isWindowsRunner) { 'platform-tools/adb.exe' } else { 'platform-tools/adb' }
$aapt = Join-Path $AndroidSdkRoot $aaptRelative
$apksigner = Join-Path $AndroidSdkRoot $apksignerRelative
$adb = Join-Path $AndroidSdkRoot $adbRelative
foreach($tool in @($aapt,$apksigner)) {
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "Required Android/JDK tool missing: $tool" }
}
Add-Report "RUNNER_PLATFORM=$(if ($isWindowsRunner) { 'Windows' } else { 'Linux' })"
Add-Report "JAVA_EXECUTABLE=$javaPath"
Add-Report "ANDROID_AAPT_EXECUTABLE=$aapt"
Add-Report "ANDROID_APKSIGNER_EXECUTABLE=$apksigner"

New-Item -ItemType Directory -Force -Path $OutputRoot,$BackupRoot,$DesktopRoot,$LogRoot | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$report = Join-Path $OutputRoot "INDEPENDENT-PACKAGE-BUILD-$stamp.txt"
$log = Join-Path $LogRoot "INDEPENDENT-PACKAGE-BUILD-$stamp.log"


Add-Report '=== INDEPENDENT REVANCED YOUTUBE PACKAGE DISTRIBUTION BUILD ==='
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
Add-Report "FEATURE_PROFILE_ID=$($FeatureProfile.profile_id)"
Add-Report "FEATURE_PROFILE_SHA256=$((Get-FileHash -LiteralPath $FeatureProfilePath -Algorithm SHA256).Hash.ToLowerInvariant())"
Add-Report "FEATURE_PROFILE_TARGET_IDENTITY_CHECK=PASS"
Add-Report "FEATURE_PROFILE_PROBE_SELECTORS=$($optionalPatchCandidates -join ';')"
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

$outApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-$ExpectedVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $outApk) { throw "Output already exists; refusing to overwrite: $outApk" }

$patchArgs = @(
    '-jar',$cli,
    'patch','-b',
    '-p',$rvp,
    '--exclusive',
    '-e','Vertical video swipe',
    '-e','Disable auto captions',
    '-e','Swipe controls',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-OPackage name=app.revanced.android.youtube',
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$outApk,
    $stock
)
$build = Invoke-Captured 'BUILD INDEPENDENT PACKAGE APK' $javaPath $patchArgs
if ($build.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $outApk -PathType Leaf)) {
    throw "Independent-package patch build failed. See $log"
}
foreach ($patchName in @('Vertical video swipe','Disable auto captions','Swipe controls','GmsCore support','Spoof video streams','Change package name')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $build.Text -Context 'INITIAL_BUILD'
}
Assert-PlaybackStartDescriptorHook -Output $build.Text -Context 'INITIAL_BUILD'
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

Add-Report "BASELINE_APK_DISTRIBUTED=False; versionCode=$ExpectedVersionCode is retained only for validation and is not an update candidate."

$alternativeThumbnailsProbeRoot = Join-Path $WorkRoot "alternative-thumbnails-probe-$stamp"
New-Item -ItemType Directory -Force -Path $alternativeThumbnailsProbeRoot | Out-Null
$alternativeThumbnailsProbeApk = Join-Path $alternativeThumbnailsProbeRoot 'youtube-21.39.525-alternative-thumbnails-probe.apk'
if (Test-Path -LiteralPath $alternativeThumbnailsProbeApk) {
    throw "Alternative thumbnails probe already exists; refusing overwrite: $alternativeThumbnailsProbeApk"
}
$alternativeThumbnailsProbeArgs = @(
    '-jar',$cli,
    'patch','-b',
    '-p',$rvp,
    '--exclusive',
    '-e','Alternative thumbnails',
    '-e','Change package name',
    '-OPackage name=app.revanced.android.youtube',
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$alternativeThumbnailsProbeApk,
    $stock
)
$alternativeThumbnailsProbe = Invoke-Captured 'PROBE ALTERNATIVE THUMBNAILS ON YOUTUBE 21.39.525 STOCK APK' $javaPath $alternativeThumbnailsProbeArgs
if ($alternativeThumbnailsProbe.ExitCode -ne 0 -or
    -not (Test-Path -LiteralPath $alternativeThumbnailsProbeApk -PathType Leaf)) {
    throw 'Alternative thumbnails did not apply cleanly to YouTube 21.39.525; not adding it to the release update.'
}
Assert-PatchSucceeded -PatchName 'Alternative thumbnails' -Output $alternativeThumbnailsProbe.Text -Context 'ALTERNATIVE_THUMBNAILS_TARGET_PROBE'
$altThumbProbeBadging = Invoke-Captured 'VERIFY ALTERNATIVE THUMBNAILS PROBE PACKAGE' $aapt @('dump','badging',$alternativeThumbnailsProbeApk)
if ($altThumbProbeBadging.ExitCode -ne 0 -or
    $altThumbProbeBadging.Text -notmatch "package: name='app\.revanced\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
    throw 'Alternative thumbnails probe package/version metadata mismatch.'
}
$altThumbProbeCert = Get-CertificateFingerprint $alternativeThumbnailsProbeApk $apksigner
if ($altThumbProbeCert -ne $oldCert) {
    throw 'Alternative thumbnails probe signer differs from the established update identity.'
}
Add-Report 'ALTERNATIVE_THUMBNAILS_TARGET_PROBE_PACKAGE_RESULT=PASS'
Add-Report 'ALTERNATIVE_THUMBNAILS_TARGET_PROBE_SIGNING_RESULT=PASS'

# Probe potentially compatible official patches independently against the exact 21.39.525 stock APK.
# No patch is force-applied: only clean standalone successes may enter the combined update.
# Probe exact top-level official feature groups loaded from the reusable profile.
$verifiedOptionalPatches = [System.Collections.Generic.List[string]]::new()
foreach ($patchName in $optionalPatchCandidates) {
    $safePatchName = ($patchName -replace '[^A-Za-z0-9]+','-').Trim('-')
    $probeApk = Join-Path $WorkRoot ("optional-patch-probe-" + $stamp + "-" + $safePatchName + ".apk")
    if (Test-Path -LiteralPath $probeApk) {
        throw "Optional patch probe output already exists; refusing overwrite: $probeApk"
    }
    $probeArgs = @(
        '-jar',$cli,
        'patch','-b',
        '-p',$rvp,
        '--exclusive',
        '-e',$patchName,
        '-e','Change package name',
        '-OPackage name=app.revanced.android.youtube',
        '-OUpdate permissions=true',
        '-OUpdate providers=true',
        '--keystore',$backupKey,
        '--keystore-entry-alias','ReVanced Key',
        '-o',$probeApk,
        $stock
    )
    $probe = Invoke-Captured ("PROBE OPTIONAL OFFICIAL PATCH: " + $patchName) $javaPath $probeArgs
    $versionCapPattern = '(?m)WARNING:\s+"' + [regex]::Escape($patchName) +
        '" incompatible with com\.google\.android\.youtube 21\.39\.525 but compatible with com\.google\.android\.youtube (?<versions>[^"\r\n]+)'
    $versionCapMatch = [regex]::Match($probe.Text, $versionCapPattern)
    if ($versionCapMatch.Success) {
        $supportedVersions = $versionCapMatch.Groups['versions'].Value.Trim()
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "=BLOCKED_UPSTREAM_VERSION_CAP")
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "_UPSTREAM_SUPPORTED_VERSIONS=" + $supportedVersions)
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "_RESULT_IS_NOT_FINGERPRINT_OR_RUNTIME_EVIDENCE=True")
        continue
    }
    if ($probe.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $probeApk -PathType Leaf)) {
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "=BLOCKED_APPLY_OR_BUILD_FAILURE; EXIT_CODE=" + $probe.ExitCode)
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "_RESULT_IS_NOT_COMPATIBILITY_EVIDENCE=True")
        continue
    }
    try {
        Assert-PatchSucceeded -PatchName $patchName -Output $probe.Text -Context 'OPTIONAL_PATCH_PROBE'
        $probeBadging = Invoke-Captured ("VERIFY OPTIONAL PATCH PACKAGE: " + $patchName) $aapt @('dump','badging',$probeApk)
        if ($probeBadging.ExitCode -ne 0 -or
            $probeBadging.Text -notmatch "package: name='app\.revanced\.android\.youtube'.*versionCode='1561299928'.*versionName='21\.39\.525'") {
            throw "Optional patch probe metadata mismatch: $patchName"
        }
        $probeCert = Get-CertificateFingerprint $probeApk $apksigner
        if ($probeCert -ne $oldCert) { throw "Optional patch probe signer mismatch: $patchName" }
        $verifiedOptionalPatches.Add($patchName)
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "=PASS")
    } catch {
        Add-Report ("OPTIONAL_PATCH_PROBE_" + $safePatchName + "=NO_EXPLICIT_SUCCESS_OR_VALIDATION_FAILURE; " + $_.Exception.Message)
    }
}
Add-Report ("OPTIONAL_PATCHES_VERIFIED=" + ($verifiedOptionalPatches -join ';'))

# Both ad-blocking groups are mandatory for this integrated release. If either
# target probe fails, do not silently distribute a playback-only build.
foreach ($requiredAdPatch in @('Hide ads','Video ads')) {
    if ($verifiedOptionalPatches -notcontains $requiredAdPatch) {
        throw "Required ad-blocking patch did not pass the isolated 21.39.525 application/package/signing checks: $requiredAdPatch. Refusing playback-only release."
    }
    Add-Report ("REQUIRED_AD_BLOCKING_PATCH_PROBE=PASS:" + $requiredAdPatch)
}
Add-Report 'REQUIRED_AD_BLOCKING_PATCHES=Hide ads;Video ads'

# Video Information is a new official production feature group in this build.
# Count it only when the preceding source-build log proves patch application,
# both time/duration hook insertions, both playback-speed factory return paths,
# final APK signing, and the overall source build succeeded.
$sourceBuildLogs = @(Get-ChildItem -LiteralPath $LogRoot -Filter 'VERTICAL-VIDEO-SWIPE-SOURCE-BUILD-*.log' -File)
if ($sourceBuildLogs.Count -ne 1) {
    throw "Expected exactly one completed target source-build log for production feature qualification; found $($sourceBuildLogs.Count)."
}
$sourceBuildText = [IO.File]::ReadAllText($sourceBuildLogs[0].FullName)
$sourceVideoInformationMarkers = @(
    'VIDEO_INFORMATION_PRODUCTION_PATCH_REQUESTED=True',
    'VIDEO_INFORMATION_PRODUCTION_ENTRYPOINT_SOURCE_VERIFIED=True',
    'REQUIRED_PATCH_SUCCESS=Video information',
    'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED',
    'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED',
    'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED',
    'PATCHED_APK_SIGNATURE=VERIFIED',
    'SOURCE_BUILD_RESULT=SUCCESS',
    'YOUTUBE_APK_PATCHED=True',
    'YOUTUBE_APK_SIGNED=True',
    'DEVICE_RUNTIME_TEST_PERFORMED=False'
)
foreach ($marker in $sourceVideoInformationMarkers) {
    if (-not $sourceBuildText.Contains($marker)) {
        throw "Production Video Information source-build evidence is missing: $marker"
    }
}
$verifiedProductionFeatureGroups = @('Video information')
Add-Report 'PRODUCTION_VIDEO_INFORMATION_SOURCE_BUILD_AND_DEX_GATE=PASS'
Add-Report ("PRODUCTION_FEATURE_GROUPS_VERIFIED=" + ($verifiedProductionFeatureGroups -join ';'))

$verifiedFeatureGroups = @($verifiedProductionFeatureGroups) + @($verifiedOptionalPatches)
if ($verifiedFeatureGroups.Count -eq 0) {
    throw 'No new official production or optional feature group passed its independent 21.39.525 verification; refusing to build a duplicate daily-use update.'
}
Add-Report ("VERIFIED_NEW_FEATURE_GROUPS=" + ($verifiedFeatureGroups -join ';'))
Add-Report "NEW_FEATURE_GROUP_PROBE_GATE=PASS"

$VersionFloor = [int][Math]::Max([int]$MinimumInstalledVersionCode, [int]$DiagnosticComplianceVersionCode)
$VersionFloor = [int][Math]::Max($VersionFloor, [int]$PreviousFullFeatureUpdateVersionCode)
$UpdateVersionCode = ($VersionFloor + 1).ToString()
if ([int]$UpdateVersionCode -lt 1561299958 -or
    [int]$UpdateVersionCode -le [int]$ExpectedVersionCode -or
    [int]$UpdateVersionCode -le [int]$MinimumInstalledVersionCode -or
    [int]$UpdateVersionCode -le [int]$DiagnosticComplianceVersionCode -or
    [int]$UpdateVersionCode -le [int]$PreviousFullFeatureUpdateVersionCode) {
    throw 'Update candidate versionCode must be greater than the stock/base APK, installed Run #131 full-feature candidate and previous full-feature candidate.'
}
Add-Report "PREVIOUS_FULL_FEATURE_UPDATE_VERSION_CODE=$PreviousFullFeatureUpdateVersionCode"
Add-Report "NEXT_UPDATE_VERSION_CODE=$UpdateVersionCode"
Add-Report "UPDATE_CANDIDATE_VERSION_CODE=$UpdateVersionCode"
Add-Report 'UPDATE_CANDIDATE_VERSION_CODE_MUST_BE_AT_LEAST_1561299958=PASS'
$updateApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-UPDATE-$UpdateVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $updateApk) { throw "Update output already exists; refusing to overwrite: $updateApk" }
$updateArgs = @(
    '-jar',$cli,
    'patch','-b',
    '-p',$rvp,
    '--exclusive',
    '-e','Vertical video swipe',
    '-e','Disable auto captions',
    '-e','Swipe controls',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Spoof video streams',
    '-e','Video information',
    '-e','Alternative thumbnails',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    "-OVersion code=$UpdateVersionCode",
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$updateApk,
    $stock
)
foreach ($optionalPatch in $verifiedOptionalPatches) {
    $updateArgs += @('-e',$optionalPatch)
}
$updateBuild = Invoke-Captured 'BUILD SAME-PACKAGE UPDATE CANDIDATE' $javaPath $updateArgs
if ($updateBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $updateApk -PathType Leaf)) {
    throw 'Could not build the same-package versionCode increment candidate.'
}
$requiredUpdatePatches = @('Vertical video swipe','Disable auto captions','Swipe controls','GmsCore support','Suppress GmsCore uncertified-device screen','Spoof video streams','Video information','Alternative thumbnails','Change package name','Change version code') + @($verifiedOptionalPatches)
foreach ($patchName in $requiredUpdatePatches) {
    Assert-PatchSucceeded -PatchName $patchName -Output $updateBuild.Text -Context 'UPDATE_BUILD'
    Add-Report "UPDATE_CANDIDATE_PATCH_APPLIED_SUCCESSFULLY=$patchName"
}
Assert-PlaybackStartDescriptorHook -Output $updateBuild.Text -Context 'UPDATE_BUILD'
if ($updateBuild.Text -match '(?i)"Video information matcher smoke"\s+succeeded') {
    throw 'Report-only Video information matcher smoke selector must never be included in the daily-use update.'
}
Add-Report 'UPDATE_CANDIDATE_VIDEO_INFORMATION_PATCH_RESULT=PASS'
Add-Report "UPDATE_CANDIDATE_APK=$updateApk"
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

# Decode the final signed update and verify settings are backed by extension
# bytecode and actual preference resources, not menu-only placeholders.
$apktoolJar = Get-ChildItem -LiteralPath $DownloadsRoot -Filter 'apktool_2.11.1.jar' -File -Recurse |
    Select-Object -First 1
if (-not $apktoolJar) { throw 'Apktool 2.11.1 is required for settings verification.' }
$settingsDecodeRoot = Join-Path $WorkRoot "settings-update-validation-$stamp"
$decodeResult = Invoke-Captured 'DECODE SIGNED UPDATE FOR SETTINGS VERIFICATION' $javaPath @(
    '-jar',$apktoolJar.FullName,'d','-f','-o',$settingsDecodeRoot,$updateApk
)
if ($decodeResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $settingsDecodeRoot -PathType Container)) {
    throw 'Could not decode signed update APK for settings verification.'
}
function Find-DecodedSmaliClass([string]$Root,[string]$Descriptor) {
    foreach ($file in (Get-ChildItem -LiteralPath $Root -Filter '*.smali' -File -Recurse)) {
        foreach ($line in [IO.File]::ReadAllLines($file.FullName)) {
            if ($line.StartsWith('.class ') -and $line.Contains($Descriptor)) {
                return $file.FullName
            }
        }
    }
    return $null
}
$mainActivityDescriptor = 'Lcom/google/android/apps/youtube/app/watchwhile/MainActivity;'
$mainActivityPath = Find-DecodedSmaliClass $settingsDecodeRoot $mainActivityDescriptor
if (-not $mainActivityPath) { throw 'Decoded APK does not contain the expected target MainActivity.' }
$superLine = @([IO.File]::ReadAllLines($mainActivityPath) | Where-Object { $_.StartsWith('.super ') } | Select-Object -First 1)
if ($superLine.Count -eq 0 -or $superLine[0].Trim() -ne '.super Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;') {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}
$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostPath = Find-DecodedSmaliClass $settingsDecodeRoot $swipeHostDescriptor
if (-not $swipeHostPath) {
    throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.'
}
$swipeHostText = [IO.File]::ReadAllText($swipeHostPath)
if (-not $swipeHostText.Contains('cancelTouchGestures(Landroid/view/MotionEvent;)V')) {
    throw 'SwipeControlsHostActivity does not expose its native gesture-cancellation API.'
}
Add-Report 'VERTICAL_SWIPE_HOST_CANCEL_API=VERIFIED'
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $configDescriptor)) {
    throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.'
}
$verticalControllerDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController;'
$verticalControllerPath = Find-DecodedSmaliClass $settingsDecodeRoot $verticalControllerDescriptor
if (-not $verticalControllerPath) {
    throw 'VerticalVideoSwipeController runtime bytecode is missing from the update APK.'
}
$verticalControllerText = [IO.File]::ReadAllText($verticalControllerPath)
foreach ($forbiddenGestureAreaMarker in @(
    'isInteractiveViewAt',
    'isInNavigationSwipeStrip',
    'central navigation strip',
    'outer 3/8'
)) {
    if ($verticalControllerText.Contains($forbiddenGestureAreaMarker)) {
        throw "Decoded controller still contains an artificial gesture-area restriction: $forbiddenGestureAreaMarker"
    }
}
foreach ($diagnosticMarker in @(
    'Vertical video swipe ACTION_DOWN reached MainActivity dispatch',
    'Vertical video swipe tracking started across full player bounds',
    'Vertical video swipe captured before native touch dispatch',
    'cancelTouchGestures',
    'Vertical video swipe committed'
)) {
    if (-not $verticalControllerText.Contains($diagnosticMarker)) {
        throw "Decoded controller is missing the new gesture diagnostic marker: $diagnosticMarker"
    }
}
Add-Report 'VERTICAL_SWIPE_CLICKABLE_DESCENDANT_VETO=REMOVED'
Add-Report 'VERTICAL_SWIPE_TOUCH_AREA=FULL_WATCH_PLAYER_VIEW'
Add-Report 'VERTICAL_SWIPE_CENTRAL_REGION_LIMIT=REMOVED'
Add-Report 'VERTICAL_SWIPE_TOP_BOTTOM_EDGE_DEAD_ZONES=REMOVED'
Add-Report 'VERTICAL_SWIPE_GESTURE_DIAGNOSTICS=VERIFIED'
$allUpdateSmaliFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse)
$allUpdateSmaliText = ($allUpdateSmaliFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

# Final combined-APK gates: ad hooks and preference resources must be real,
# not merely a successful build log or a menu-only placeholder.
if ($verifiedOptionalPatches -contains 'Hide ads') {
    $adsFilterDescriptor = 'Lapp/revanced/extension/youtube/patches/litho/AdsFilter;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor)) {
        throw 'Hide ads extension class is missing from the final update DEX.'
    }
    $requiredAdsHooks = @(
        'AdsFilter;->closeFullscreenAd(Ljava/lang/Object;[B)V',
        'AdsFilter;->hideGetPremiumView()Z',
        'AdsFilter;->hideEndScreenStoreBanner(Ljava/util/List;Ljava/lang/Object;)V',
        'AdsFilter;->hidePlayerPopupAds(Ljava/lang/String;)Z',
        'AdsFilter;->hideAds(Ljava/lang/String;)Ljava/lang/String;'
    )
    foreach ($hook in $requiredAdsHooks) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Hide ads hook: $hook" }
        Add-Report ("HIDE_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }

    # Verify the original byte[] parameter is preserved in a dedicated local
    # before YouTube reuses p1 as Optional, and that closeFullscreenAd receives
    # that saved value (not the later Optional value).
    $fullscreenAdClassPath = Find-DecodedSmaliClass $settingsDecodeRoot 'Latdz;'
    if (-not $fullscreenAdClassPath) {
        throw 'Final update DEX is missing the pinned fullscreen-ad target class Latdz;.'
    }
    $fullscreenAdClassText = [IO.File]::ReadAllText($fullscreenAdClassPath)
    $fullscreenAdMethodMatch = [regex]::Match(
        $fullscreenAdClassText,
        '(?s)\.method\s+[^\r\n]*\bd\(\[BLuyk;\)V\s*(.*?)\.end method'
    )
    if (-not $fullscreenAdMethodMatch.Success) {
        throw 'Final update DEX is missing Latdz.d(byte[], uyk).'
    }
    $fullscreenAdMethodBody = $fullscreenAdMethodMatch.Groups[1].Value
    $registerDirective = [regex]::Match(
        $fullscreenAdMethodBody,
        '(?m)^\s*\.(locals|registers)\s+(\d+)\s*
    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

    )
    if (-not $registerDirective.Success) {
        throw 'Final fullscreen-ad method has no explicit DEX register directive.'
    }
    $registerCount = [int]$registerDirective.Groups[2].Value
    if (($registerDirective.Groups[1].Value -eq 'locals' -and $registerCount -lt 17) -or
        ($registerDirective.Groups[1].Value -eq 'registers' -and $registerCount -lt 20)) {
        throw "Final fullscreen-ad method does not contain the dedicated saved-buffer local: $($registerDirective.Value)"
    }

    $fullscreenAdInstructions = @(
        $fullscreenAdMethodBody -split '\r?\n' |
            ForEach-Object { $_.Trim() } |
            Where-Object {
                $_ -and
                -not $_.StartsWith('.') -and
                -not $_.StartsWith(':') -and
                -not $_.StartsWith('#')
            }
    )
    $bufferSaveIndices = @()
    $firstOptionalIndex = -1
    $closeCallIndices = @()
    for ($instructionIndex = 0; $instructionIndex -lt $fullscreenAdInstructions.Count; $instructionIndex++) {
        $instruction = $fullscreenAdInstructions[$instructionIndex]
        if ($instruction -match '^move-object(?:/from16|/16)?\s+v16,\s*(?:p1|v18)\s*
    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
            $bufferSaveIndices += $instructionIndex
        }
        if ($firstOptionalIndex -lt 0 -and
            $instruction -match '^invoke-static(?:/range)?\s+\{\},\s+Lj\$/util/Optional;->empty\(\)Lj\$/util/Optional;\s*
    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
            $firstOptionalIndex = $instructionIndex
        }
        if ($instruction -match '^invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*
    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
            $closeCallIndices += $instructionIndex
        }
    }
    if ($bufferSaveIndices.Count -ne 1 -or $firstOptionalIndex -lt 0 -or
        $bufferSaveIndices[0] -ge $firstOptionalIndex) {
        throw "Final DEX does not save the original byte[] exactly once before p1 becomes Optional. saves=$($bufferSaveIndices.Count), optionalIndex=$firstOptionalIndex"
    }
    if ($closeCallIndices.Count -ne 1 -or $closeCallIndices[0] -lt 1) {
        throw "Final DEX must contain exactly one closeFullscreenAd call in Latdz.d; found $($closeCallIndices.Count)."
    }

    $closeCallIndex = $closeCallIndices[0]
    $closeCall = $fullscreenAdInstructions[$closeCallIndex]
    $previousInstruction = $fullscreenAdInstructions[$closeCallIndex - 1]
    $callMatch = [regex]::Match(
        $closeCall,
        '^invoke-static\s+\{\s*v(\d+)\s*,\s*v(\d+)\s*\},\s+Lapp/revanced/extension/youtube/patches/litho/AdsFilter;->closeFullscreenAd\(Ljava/lang/Object;\[B\)V\s*
    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

    )
    $copyMatch = [regex]::Match(
        $previousInstruction,
        '^move-object/from16\s+v(\d+),\s*v16\s*
    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'

    )
    if (-not $callMatch.Success -or -not $copyMatch.Success -or
        $callMatch.Groups[2].Value -ne $copyMatch.Groups[1].Value) {
        throw "closeFullscreenAd does not receive the saved byte[] local v16. previous='$previousInstruction' call='$closeCall'"
    }
    if ([int]$callMatch.Groups[1].Value -ge 16 -or
        [int]$callMatch.Groups[2].Value -ge 16) {
        throw 'closeFullscreenAd arguments do not fit the verified 35c invoke register range.'
    }
    Add-Report 'HIDE_ADS_FULLSCREEN_ORIGINAL_BYTE_ARRAY_SAVED_BEFORE_OPTIONAL=VERIFIED'
    Add-Report "HIDE_ADS_FULLSCREEN_PRESERVED_BUFFER_REGISTER=v16"
    Add-Report "HIDE_ADS_FULLSCREEN_CLOSE_CALL_ARGUMENTS=$($callMatch.Groups[1].Value),v$($callMatch.Groups[2].Value)"
    Add-Report 'HIDE_ADS_FULLSCREEN_CLOSE_CALL_USES_PRESERVED_BYTE_ARRAY=VERIFIED'

    # YouTube 21.08+ uses the returned timely-shelf View hook. The legacy
    # AdsFilter.hideAds()Z method is not referenced in this target path and may
    # therefore be removed from final DEX during compilation.
    $adsFilterClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $adsFilterDescriptor
    $adsFilterClassText = [IO.File]::ReadAllText($adsFilterClassPath)
    $timelyShelfHelperMatch = [regex]::Match(
        $adsFilterClassText,
        '(?s)\.method\s+public static hideTimelyShelfView\(Landroid/view/View;\)V(.*?)\.end method'
    )
    if (-not $timelyShelfHelperMatch.Success) {
        throw 'Final update DEX is missing the target-specific AdsFilter.hideTimelyShelfView(View) helper.'
    }
    $timelyShelfHelperBody = $timelyShelfHelperMatch.Groups[1].Value
    if (-not $timelyShelfHelperBody.Contains('hideViewBy0dpUnderCondition') -or
        -not $timelyShelfHelperBody.Contains('HIDE_GENERAL_ADS')) {
        throw 'Target-specific timely-shelf helper is not wired to the Hide general ads preference.'
    }
    Add-Report 'HIDE_ADS_TIMELY_SHELF_HELPER_BODY=VERIFIED'

    $timelyShelfInvocationPattern = '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+' +
        [regex]::Escape($adsFilterDescriptor) + '->hideTimelyShelfView\(Landroid/view/View;\)V\s*$'
    $timelyShelfInvocationCount = [regex]::Matches($allUpdateSmaliText, $timelyShelfInvocationPattern).Count
    if ($timelyShelfInvocationCount -ne 1) {
        throw "Final update DEX must contain exactly one target-specific timely-shelf hide call site; found $timelyShelfInvocationCount."
    }
    Add-Report "HIDE_ADS_TIMELY_SHELF_VIEW_CALLSITE_COUNT=$timelyShelfInvocationCount"

    $adResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $adResourceText = ($adResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_hide_end_screen_store_banner','revanced_hide_fullscreen_ads',
        'revanced_hide_general_ads','revanced_hide_merchandise_banners',
        'revanced_hide_paid_promotion_label','revanced_hide_player_popup_ads',
        'revanced_hide_self_sponsor_ads','revanced_hide_shopping_links',
        'revanced_hide_view_products_banner','revanced_hide_youtube_premium_promotions'
    )) {
        if (-not $adResourceText.Contains($key)) { throw "Final update is missing Hide ads settings resource: $key" }
        Add-Report ("HIDE_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:" + $key)
    }
    Add-Report 'HIDE_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Video ads') {
    $videoAdsDescriptor = 'Lapp/revanced/extension/youtube/patches/VideoAdsPatch;'
    if (-not (Find-DecodedSmaliClass $settingsDecodeRoot $videoAdsDescriptor)) {
        throw 'Video ads extension class is missing from the final update DEX.'
    }
    foreach ($hook in @(
        'VideoAdsPatch;->shouldShowAds()Z',
        'VideoAdsPatch;->hideShortsAds(Ljava/lang/String;)Ljava/lang/String;'
    )) {
        if (-not $allUpdateSmaliText.Contains($hook)) { throw "Final update DEX is missing required Video ads hook: $hook" }
        Add-Report ("VIDEO_ADS_FINAL_DEX_HOOK=VERIFIED:" + $hook)
    }
    $videoAdsResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $videoAdsResourceText = ($videoAdsResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    if (-not $videoAdsResourceText.Contains('revanced_hide_video_ads')) {
        throw 'Final update is missing the Video ads settings resource revanced_hide_video_ads.'
    }
    Add-Report 'VIDEO_ADS_FINAL_SETTINGS_RESOURCE=VERIFIED:revanced_hide_video_ads'
    Add-Report 'VIDEO_ADS_FINAL_DEX_AND_SETTINGS=VERIFIED'
}
if ($verifiedOptionalPatches -contains 'Hide ads' -and $verifiedOptionalPatches -contains 'Video ads') {
    Add-Report 'INTEGRATED_AD_BLOCKING_FINAL_DEX_AND_SETTINGS=VERIFIED'
}

if ($verifiedOptionalPatches -contains 'Enable debugging') {
    # The isolated probe is necessary but not sufficient: verify the same four
    # instance-only feature-flag helpers in the final, combined update APK.
    $debugHelperMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugHelperMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Final update DEX is missing the Enable debugging invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allUpdateSmaliText,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Final update DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_DEX_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }

    $debuggingResourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
    $debuggingResourceText = ($debuggingResourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $debuggingResourceText.Contains($marker)) {
            throw "Final update is missing Enable debugging preference resource: $marker"
        }
        Add-Report "ENABLE_DEBUGGING_FINAL_SETTINGS_RESOURCE_VERIFIED=$marker"
    }
    Add-Report 'ENABLE_DEBUGGING_FINAL_UPDATE_DEX=VERIFIED'
}

# Independently verify the production Video Information bytecode in the final
# same-signer update APK, not only in the intermediate source-build APK.
$videoInformationTimeHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoTime\(J\)V\s*$'
).Count
$videoInformationLengthHookCount = [regex]::Matches(
    $allUpdateSmaliText,
    '(?m)^\s*invoke-static(?:/range)?\s+\{[^}]+\},\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->setVideoLength\(J\)V\s*$'
).Count
if ($videoInformationTimeHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoTime(J)V call site.'
}
if ($videoInformationLengthHookCount -lt 1) {
    throw 'Final update DEX is missing the VideoInformation.setVideoLength(J)V call site.'
}
$playbackSpeedFactoryClassFiles = @(
    $allUpdateSmaliFiles | Where-Object {
        ([IO.File]::ReadAllText($_.FullName)) -match '(?m)^\.class\s+.*\s+Lqjf;\r?$'
    }
)
if ($playbackSpeedFactoryClassFiles.Count -ne 1) {
    throw "Expected exactly one final-update DEX class Lqjf;, found $($playbackSpeedFactoryClassFiles.Count)."
}
$playbackSpeedFactorySmali = [IO.File]::ReadAllText($playbackSpeedFactoryClassFiles[0].FullName)
$factoryMethodMatches = [regex]::Matches(
    $playbackSpeedFactorySmali,
    '(?s)\.method\s+public\s+static\s+aW\(Lcf;Ljava/lang/String;\)Lqjf;\s*(.*?)\.end method'
)
if ($factoryMethodMatches.Count -ne 1) {
    throw "Expected exactly one final-update Lqjf.aW(Context, String) method, found $($factoryMethodMatches.Count)."
}
$factoryInstructionLines = @(
    $factoryMethodMatches[0].Groups[1].Value -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object {
            $_ -and
            -not $_.StartsWith('#') -and
            -not $_.StartsWith('.') -and
            -not $_.StartsWith(':')
        }
)
$factoryReturnIndices = @()
$factoryStoreCount = 0
for ($instructionIndex = 0; $instructionIndex -lt $factoryInstructionLines.Count; $instructionIndex++) {
    $instruction = $factoryInstructionLines[$instructionIndex]
    if ($instruction -match '^return-object\s+[vp]\d+\s*$') {
        $factoryReturnIndices += $instructionIndex
    }
    if ($instruction -match '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        $factoryStoreCount++
    }
}
if ($factoryReturnIndices.Count -ne 2 -or $factoryStoreCount -ne 2) {
    throw "Final update does not guard both Lqjf.aW return paths: returns=$($factoryReturnIndices.Count) stores=$factoryStoreCount."
}
foreach ($returnIndex in $factoryReturnIndices) {
    if ($returnIndex -eq 0 -or
        $factoryInstructionLines[$returnIndex - 1] -notmatch '^sput-object\s+[vp]\d+,\s+Lapp/revanced/extension/youtube/patches/VideoInformation;->playbackSpeedClass:Lqjf;\s*$') {
        throw "Final update Lqjf.aW return path $returnIndex is missing its immediately preceding VideoInformation extension store."
    }
}
Add-Report "VIDEO_INFORMATION_TIMEHOOK_DEX_INVOKE_COUNT=$videoInformationTimeHookCount"
Add-Report 'VIDEO_INFORMATION_TIMEHOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_LENGTH_HOOK_DEX_INVOKE_COUNT=$videoInformationLengthHookCount"
Add-Report 'VIDEO_INFORMATION_LENGTH_HOOK_DEX_INJECTION=VERIFIED'
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_RETURN_OBJECT_COUNT=$($factoryReturnIndices.Count)"
Add-Report "VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_EXTENSION_STORE_COUNT=$factoryStoreCount"
Add-Report 'VIDEO_INFORMATION_PLAYBACK_SPEED_FACTORY_BOTH_RETURN_PATHS_PATCHED=VERIFIED'
Add-Report 'VIDEO_INFORMATION_FINAL_UPDATE_DEX=VERIFIED'

foreach ($requiredAltThumbHook in @(
    'AlternativeThumbnailsPatch;->overrideImageURL',
    'AlternativeThumbnailsPatch;->handleCronetSuccess',
    'AlternativeThumbnailsPatch;->handleCronetFailure'
)) {
    if (-not $allUpdateSmaliText.Contains($requiredAltThumbHook)) {
        throw "Decoded update missing Alternative thumbnails hook: $requiredAltThumbHook"
    }
    Add-Report "ALTERNATIVE_THUMBNAILS_DEX_HOOK_VERIFIED=$requiredAltThumbHook"
}
Add-Report 'ALTERNATIVE_THUMBNAILS_RUNTIME_BYTECODE=VERIFIED'
$requiredSpoofDiagnosticMarkers = @(
    'playabilityStatus,streamingData',
    'Spoof stream request: client=',
    'Spoof stream client skipped:',
    'Spoof stream HTTP 200: client=',
    'Spoof stream rejected: client=',
    'Spoof stream accepted: client=',
    'videoFormats=',
    'audioFormats=',
    'Spoof stream cache: miss',
    'Spoof stream cache: fallback prefetch queued',
    'Spoof stream cache: fallback request waiting',
    'Spoof stream cache: fallback result bytes=',
    'Spoof stream cache: fallback returned no usable response',
    'Spoof stream cache: hit futureCompletedBeforeWait=',
    'Spoof stream cache: result bytes=',
    'Spoof stream cache: result=null futureCompletedAfterWait=',
    'Spoof stream replacement hook: reached',
    'Spoof stream replacement: applied',
    'Spoof stream result: no client produced a usable response.',
    'Spoof stream transport failure: client=',
    'Spoof stream response parse failure: client=',
    'Spoof stream response processing failure: client=',
    'Spoof stream Future timeout: exception=TimeoutException',
    'Spoof stream Future interrupted: exception=InterruptedException',
    'Spoof stream Future failure: exception=',
    'requestWaitMs=',
    'mainThread=',
    'Spoof stream prefetch: request queued',
    'Spoof stream fetch hook: entered',
    'Spoof stream fetch hook: skipped endpoint=non_player',
    'Spoof stream fetch hook: skipped endpoint=excluded_player_subroute',
    'Spoof stream fetch hook: player_endpoint=true video_id_present=true',
    'Spoof stream initplayback route: native URL preserved',
    'Spoof stream prefetch skipped: missing video identifier',
    'Spoof stream request-hook failure: exception=',
    'attemptedClients=',
    'tls_ssl',
    'UnknownHostException',
    'ConnectException',
    'SSLException',
    'SocketTimeoutException',
    'stage=protobuf_parse',
    'stage=stream_validation'
)
foreach ($marker in $requiredSpoofDiagnosticMarkers) {
    if (-not $allUpdateSmaliText.Contains($marker)) {
        throw "Decoded update is missing a required spoof-stream diagnostic marker: $marker"
    }
    Add-Report "SPOOF_STREAM_DIAGNOSTIC_DEX_MARKER_VERIFIED=$marker"
}
foreach ($unsafeMarker in @('readErrorBodyPreview','errorBodyPreview','videoId=" + videoId','videoId: " + videoId')) {
    if ($allUpdateSmaliText.Contains($unsafeMarker)) { throw "Unsafe Spoof diagnostic text in final DEX: $unsafeMarker" }
}
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_PRIVACY_MARKERS=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_STRING_MARKERS=VERIFIED'

# A helper method existing in the extension is insufficient: require the
# actual patched Cronet request-builder call site in the delivered APK DEX.
$fetchStreamsCallNeedle = '->fetchStreams(Ljava/lang/String;Ljava/util/Map;)V'
$fetchStreamsCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchStreamsCallNeedle)).Count
if ($fetchStreamsCallCount -ne 1) {
    throw "Final update DEX must contain exactly one Spoof fetchStreams call site; found $fetchStreamsCallCount."
}
$fetchStreamsCallRows = [System.Collections.Generic.List[string]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_.Trim().StartsWith('.class ') } | Select-Object -First 1)
    $currentMethod = ''
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line.Trim().StartsWith('.method ')) { $currentMethod = $line.Trim() }
        if ($line.Contains($fetchStreamsCallNeedle)) {
            $fetchStreamsCallRows.Add("FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
        }
    }
}
if ($fetchStreamsCallRows.Count -ne 1) {
    throw "Final DEX fetchStreams call-site context count mismatch: $($fetchStreamsCallRows.Count)."
}
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE_COUNT=$fetchStreamsCallCount"
Add-Report "SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=$($fetchStreamsCallRows[0])"
Add-Report 'SPOOF_FETCH_STREAMS_FINAL_DEX_CALLSITE=VERIFIED'

# The cache-miss recovery path deliberately adds a second asynchronous
# StreamingDataRequest.fetchRequest call site. One call remains in the native
# player-prefetch hook; the second is the no-auth fallback after a cache miss.
$fetchRequestCallNeedle = '->fetchRequest(Ljava/lang/String;Ljava/util/Map;)V'
$fetchRequestCallCount = [regex]::Matches($allUpdateSmaliText,[regex]::Escape($fetchRequestCallNeedle)).Count
if ($fetchRequestCallCount -ne 2) {
    throw "Final update DEX must contain exactly two Spoof fetchRequest call sites (native prefetch plus cache-miss fallback); found $fetchRequestCallCount."
}
Add-Report "SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=$fetchRequestCallCount"
Add-Report 'SPOOF_FETCH_REQUEST_FINAL_DEX_CALLSITE_COUNT=VERIFIED'

# Capture the actual decoded DEX instructions before evaluating the two injected
# replacement hooks. Apktool/baksmali may canonicalize an empty register list
# from "{ }" to "{}"; diagnostics retain the emitted line and caller context.
$spoofExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$spoofHookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
$spoofCallRows = [System.Collections.Generic.List[string]]::new()
$setStreamingDataHelperRecords = [System.Collections.Generic.List[object]]::new()
foreach ($smaliFile in $allUpdateSmaliFiles) {
    $smaliText = [IO.File]::ReadAllText($smaliFile.FullName)
    if ($smaliText -notmatch 'logStreamingDataHook|logStreamingDataApplied|patch_setStreamingData') { continue }
    $smaliLines = [IO.File]::ReadAllLines($smaliFile.FullName)
    $classDeclaration = ($smaliLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    $currentMethod = ''
    $capturingHelper = $false
    $helperLines = $null
    for ($lineIndex = 0; $lineIndex -lt $smaliLines.Count; $lineIndex++) {
        $line = $smaliLines[$lineIndex]
        if ($line -match '^\s*\.method\b') {
            $currentMethod = $line.Trim()
            $capturingHelper = $currentMethod -match '\bpatch_setStreamingData\('
            if ($capturingHelper) {
                $helperLines = [System.Collections.Generic.List[string]]::new()
                $helperLines.Add($line)
            }
        } elseif ($capturingHelper) {
            $helperLines.Add($line)
        }

        if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
            $callRow = "FILE=$($smaliFile.Name) CLASS=$classDeclaration METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())"
            $spoofCallRows.Add($callRow)
        }

        if ($capturingHelper -and $line.Trim() -eq '.end method') {
            $setStreamingDataHelperRecords.Add([PSCustomObject]@{
                File = $smaliFile.FullName
                ClassDeclaration = $classDeclaration
                MethodDeclaration = $currentMethod
                Text = ($helperLines -join [Environment]::NewLine)
            })
            $capturingHelper = $false
            $helperLines = $null
        }
    }
}
Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($spoofCallRows.Count)"
if ($spoofCallRows.Count -eq 0) {
    Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
} else {
    foreach ($row in $spoofCallRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
}
Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($setStreamingDataHelperRecords.Count)"
foreach ($helperRecord in $setStreamingDataHelperRecords) {
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helperRecord.ClassDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helperRecord.MethodDeclaration)"
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helperRecord.File)"
    foreach ($helperLine in ($helperRecord.Text -split '\r?\n')) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$helperLine"
    }
}

$spoofExtensionClassPath = Find-DecodedSmaliClass $settingsDecodeRoot $spoofExtensionDescriptor
if (-not $spoofExtensionClassPath) {
    Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$spoofExtensionDescriptor"
    throw "Final update DEX is missing the shared Spoof extension class: $spoofExtensionDescriptor"
}
$spoofExtensionLines = [IO.File]::ReadAllLines($spoofExtensionClassPath)
$spoofExtensionClassDeclaration = ($spoofExtensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$spoofExtensionClassDeclaration"
Add-Report "SPOOF_EXTENSION_CLASS_FILE=$spoofExtensionClassPath"
$spoofExtensionText = $spoofExtensionLines -join [Environment]::NewLine

# Verify that the bounded cache-registration wait is present in the decoded final APK DEX.
$registrationWaitMethodPattern = '(?ms)^\s*\.method\s+.*\bgetStreamingData\(Ljava/lang/String;\)\[B\s*$.*?^\s*\.end method\s*$'
$registrationWaitMethodMatch = [regex]::Match($spoofExtensionText,$registrationWaitMethodPattern)
if (-not $registrationWaitMethodMatch.Success) {
    throw 'Final update DEX is missing SpoofVideoStreamsPatch.getStreamingData(String).'
}
$registrationWaitMethodText = $registrationWaitMethodMatch.Value
$registrationLookupCount = [regex]::Matches($registrationWaitMethodText,'->getRequestForVideoId\(').Count
$registrationSleepCount = [regex]::Matches($registrationWaitMethodText,'->sleep\(J\)V').Count
$registrationTimeoutConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x3e8\s*$')
$registrationPollConstant = [regex]::IsMatch($registrationWaitMethodText,'(?m)^\s*const-wide(?:/16|/32)?\s+[vp]\d+,\s+0x19\s*$')
$registrationMainThreadGuard = $registrationWaitMethodText.Contains('isCurrentlyOnMainThread()Z')
if ($registrationLookupCount -lt 2) {
    throw "Final DEX registry wait requires initial lookup plus recheck; found $registrationLookupCount calls."
}
if ($registrationSleepCount -ne 1 -or -not $registrationPollConstant) {
    throw 'Final DEX cache wait is missing its single 25ms Thread.sleep(J) poll.'
}
if (-not $registrationTimeoutConstant) { throw 'Final DEX cache wait is missing the 1000ms timeout constant.' }
if (-not $registrationMainThreadGuard) { throw 'Final DEX cache wait is missing the main-thread exclusion check.' }
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_FINAL_DEX_METHOD=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_TIMEOUT_1000MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_POLL_25MS_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_REGISTRY_RECHECK_FINAL_DEX=VERIFIED'
Add-Report 'SPOOF_CACHE_REGISTRATION_WAIT_MAIN_THREAD_GUARD_FINAL_DEX=VERIFIED'

foreach ($methodName in $spoofHookMethodNames) {
    $methodDeclarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
    $methodDeclarationMatch = [regex]::Match($spoofExtensionText,$methodDeclarationPattern)
    if (-not $methodDeclarationMatch.Success -or $methodDeclarationMatch.Groups['flags'].Value -notmatch '\bstatic\b') {
        throw ("Final shared Spoof extension method is missing or not static: {0}->{1}()V" -f $spoofExtensionDescriptor,$methodName)
    }
    Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($methodDeclarationMatch.Value.Trim())"
    $methodStart = -1
    for ($i = 0; $i -lt $spoofExtensionLines.Count; $i++) {
        if ($spoofExtensionLines[$i] -match $methodDeclarationPattern) { $methodStart = $i; break }
    }
    if ($methodStart -lt 0) { throw "Could not locate decoded extension method body: $methodName" }
    for ($i = $methodStart; $i -lt $spoofExtensionLines.Count; $i++) {
        Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($spoofExtensionLines[$i])"
        if ($spoofExtensionLines[$i].Trim() -eq '.end method') { break }
    }
}

if ($setStreamingDataHelperRecords.Count -ne 1) {
    throw "Final update DEX must contain exactly one patch_setStreamingData helper; found $($setStreamingDataHelperRecords.Count)."
}
$setStreamingDataHelperText = $setStreamingDataHelperRecords[0].Text
foreach ($methodName in $spoofHookMethodNames) {
    # Match the exact static opcode, exact shared extension owner and exact method
    # signature, accepting both canonical "{}" and spaced "{ }" empty register lists.
    $invocationPattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
        [regex]::Escape($spoofExtensionDescriptor) + '->' +
        [regex]::Escape($methodName) + '\(\)V'
    $helperInvocationCount = [regex]::Matches($setStreamingDataHelperText,$invocationPattern).Count
    $aggregateInvocationCount = [regex]::Matches($allUpdateSmaliText,$invocationPattern).Count
    Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperInvocationCount AGGREGATE_COUNT=$aggregateInvocationCount"
    if ($helperInvocationCount -ne 1 -or $aggregateInvocationCount -ne 1) {
        throw ("Final update DEX must contain exactly one static helper call in patch_setStreamingData and the complete DEX: {0}->{1}()V. Found helper=$helperInvocationCount aggregate=$aggregateInvocationCount." -f $spoofExtensionDescriptor,$methodName)
    }
}

# Verify the helper's actual execution order as well as exact call counts.
$helperInstructionLines = @(
    $setStreamingDataHelperText -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and -not $_.StartsWith('.') -and -not $_.StartsWith(':') }
)
$hookCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataHook\(\)V\s*$'
$getStreamingCallPattern = '^invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->getStreamingData\(Ljava/lang/String;\)\[B\s*$'
$appliedCallPattern = '^invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($spoofExtensionDescriptor) + '->logStreamingDataApplied\(\)V\s*$'
$hookIndices = @()
$getStreamingIndices = @()
$fieldStoreIndices = @()
$appliedIndices = @()
for ($instructionIndex = 0; $instructionIndex -lt $helperInstructionLines.Count; $instructionIndex++) {
    $instruction = $helperInstructionLines[$instructionIndex]
    if ($instruction -match $hookCallPattern) { $hookIndices += $instructionIndex }
    if ($instruction -match $getStreamingCallPattern) { $getStreamingIndices += $instructionIndex }
    if ($instruction -match '^iput-object\s+[vp]\d+,\s*p0,\s*\S+\s*$') { $fieldStoreIndices += $instructionIndex }
    if ($instruction -match $appliedCallPattern) { $appliedIndices += $instructionIndex }
}
Add-Report "SPOOF_HELPER_ORDER_COUNTS hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)"
if ($hookIndices.Count -ne 1 -or $getStreamingIndices.Count -ne 1 -or $fieldStoreIndices.Count -ne 1 -or $appliedIndices.Count -ne 1) {
    throw "Final update Spoof helper cardinality mismatch: hook=$($hookIndices.Count) get_stream=$($getStreamingIndices.Count) field_store=$($fieldStoreIndices.Count) applied=$($appliedIndices.Count)."
}
Add-Report "SPOOF_HELPER_ORDER hook=$($hookIndices[0]) get_stream=$($getStreamingIndices[0]) field_store=$($fieldStoreIndices[0]) applied=$($appliedIndices[0])"
if (-not ($hookIndices[0] -lt $getStreamingIndices[0] -and $getStreamingIndices[0] -lt $fieldStoreIndices[0] -and $fieldStoreIndices[0] -lt $appliedIndices[0])) {
    throw 'Final update Spoof helper order must be entry hook -> getStreamingData -> protobuf field assignment -> applied hook.'
}
Add-Report 'SPOOF_HELPER_ORDER_CHECK=VERIFIED'
Add-Report 'SPOOF_STREAM_DIAGNOSTIC_BYTECODE=VERIFIED'

$optionalRuntimeHooks = @{
    # Playback speed is a parent patch. Verify all dependent extension entry points,
    # not a child selector that is never returned by the isolated top-level probe.
    'Playback speed' = @(
        'CustomPlaybackSpeedPatch;->getTapAndHoldSpeed()F',
        'CustomPlaybackSpeedPatch;->customPlaybackSpeeds:[F',
        'CustomPlaybackSpeedPatch;->showOldPlaybackSpeedMenu()V',
        'CustomPlaybackSpeedPatch;->showModernCustomPlaybackSpeedDialog(Landroid/content/Context;)V',
        'RememberPlaybackSpeedPatch;->newVideoStarted(',
        'RememberPlaybackSpeedPatch;->userSelectedPlaybackSpeed(F)V',
        'RememberPlaybackSpeedPatch;->getPlaybackSpeedOverride()F',
        'PlaybackSpeedDialogButton;->initializeButton(Landroid/view/View;)V',
        'PlaybackSpeedDialogButton;->videoSpeedChanged(F)V'
    )
    'Advanced video quality menu' = @('AdvancedVideoQualityMenuPatch;->forceAdvancedVideoQualityMenuCreation(Z)Z')
    'Enable tap to seek' = @('TapToSeekPatch;->tapToSeekEnabled()Z')
    'Enable slide to seek' = @('SlideToSeekPatch;->isSlideToSeekDisabled(Z)Z')
    'Disable precise seeking gesture' = @('DisablePreciseSeekingGesturePatch;->isGestureDisabled()Z')
    'Hide seekbar' = @('HideSeekbarPatch;->hideSeekbar()Z')
    'Seekbar color' = @('SeekbarColorPatch;->getVideoPlayerSeekbarColor(I)I')
    'Announcements' = @('AnnouncementsPatch;->showAnnouncement(Landroid/app/Activity;)V')
    'Pause on audio interrupt' = @(
        'PauseOnAudioInterruptPatch;->shouldPauseOnAudioInterrupt()Z',
        'PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I'
    )
    'Spoof device dimensions' = @(
        'SpoofDeviceDimensionsPatch;->getMinHeightOrWidth(I)I',
        'SpoofDeviceDimensionsPatch;->getMaxHeightOrWidth(I)I'
    )
    'Check watch history domain name resolution' = @(
        'CheckWatchHistoryDomainNameResolutionPatch;->checkDnsResolver(Landroid/app/Activity;)V'
    )
    'Open links externally' = @('OpenLinksExternallyPatch;->getIntent(Ljava/lang/String;)Ljava/lang/String;')
    'Sanitize sharing links' = @('SanitizeSharingLinksPatch;->sanitize(Ljava/lang/String;)Ljava/lang/String;')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($hook in $optionalRuntimeHooks[$optionalPatch]) {
        if (-not $allUpdateSmaliText.Contains($hook)) {
            throw "Decoded update is missing runtime extension hook for accepted optional patch $optionalPatch : $hook"
        }
        Add-Report ("OPTIONAL_PATCH_DEX_HOOK_VERIFIED=" + $optionalPatch + ":" + $hook)
    }
}
Add-Report ("OPTIONAL_PATCHES_RUNTIME_HOOKS_VERIFIED=" + ($verifiedOptionalPatches -join ';'))
Add-Report 'SPOOF_STREAMING_STAYS_ENABLED_IN_FULL_UPDATE=True'
Add-Report 'VERTICAL_SWIPE_CAPTURE_THRESHOLD=EARLY_TOUCH_SLOP_0_55'
Add-Report 'VERTICAL_SWIPE_NATIVE_FULLSCREEN_GESTURE_PREEMPTION=EARLY_CAPTURE_AND_HOST_CANCEL'
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_save_and_restore_brightness',
    'revanced_swipe_lowest_value_enable_auto_brightness',
    'revanced_swipe_overlay_style',
    'revanced_swipe_overlay_background_opacity',
    'revanced_swipe_overlay_progress_brightness_color',
    'revanced_swipe_overlay_progress_volume_color',
    'revanced_swipe_text_overlay_size',
    'revanced_swipe_overlay_timeout',
    'revanced_swipe_threshold',
    'revanced_swipe_volume_sensitivity',
    'revanced_swipe_change_video_vertical',
    'revanced_disable_auto_captions',
    'revanced_alt_thumbnail_home',
    'revanced_alt_thumbnail_subscription',
    'revanced_alt_thumbnail_library',
    'revanced_alt_thumbnail_player',
    'revanced_alt_thumbnail_search',
    'revanced_alt_thumbnail_dearrow_api_url',
    'revanced_alt_thumbnail_stills_fast',
    'revanced_alt_thumbnail_stills_time',
    'revanced_gms_core_screen',
    'revanced_gms_core_check_updates',
    'revanced_gms_core_settings',
    'revanced_spoof_video_streams_screen',
    'revanced_spoof_video_streams',
    'revanced_spoof_video_streams_client_type',
    'revanced_spoof_video_streams_about',
    'revanced_spoof_video_streams_av1',
    'revanced_spoof_video_streams_stats_for_nerds'
)
$optionalSettingMarkers = @{
    # Match the exact top-level selector used by feature-profile.json and require
    # the settings added by every Playback speed dependency.
    'Playback speed' = @(
        'revanced_custom_speed_menu',
        'revanced_restore_old_speed_menu',
        'revanced_custom_playback_speeds',
        'revanced_speed_tap_and_hold',
        'revanced_playback_speed_default',
        'revanced_remember_playback_speed_last_selected',
        'revanced_remember_playback_speed_last_selected_toast',
        'revanced_playback_speed_dialog_button'
    )
    'Advanced video quality menu' = @('revanced_advanced_video_quality_menu')
    'Enable tap to seek' = @('revanced_tap_to_seek')
    'Enable slide to seek' = @('revanced_slide_to_seek')
    'Disable precise seeking gesture' = @('revanced_disable_precise_seeking_gesture')
    'Hide seekbar' = @('revanced_hide_seekbar','revanced_hide_seekbar_thumbnail','revanced_fullscreen_large_seekbar')
    'Seekbar color' = @()
    'Announcements' = @('revanced_announcements')
    'Pause on audio interrupt' = @('revanced_pause_on_audio_interrupt')
    'Spoof device dimensions' = @('revanced_spoof_device_dimensions')
    'Check watch history domain name resolution' = @(
        'revanced_check_watch_history_domain_name_dialog_title',
        'revanced_check_watch_history_domain_name_dialog_message',
        'revanced_check_watch_history_domain_name_dialog_ignore'
    )
    'Open links externally' = @('revanced_external_browser')
    'Sanitize sharing links' = @('revanced_sanitize_sharing_links')
}
foreach ($optionalPatch in $verifiedOptionalPatches) {
    foreach ($marker in $optionalSettingMarkers[$optionalPatch]) {
        if ($marker) { $settingsMarkers += $marker }
    }
}
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}

# Verify the compiled YouTube APK resource itself, not only the source arrays.
# This catches app-scope selection mistakes that source-only checks can miss.
$apkClientEntriesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entries"\s*>(.*?)</string-array>')
$apkClientValuesMatch = [regex]::Match($resourceText, '(?s)<string-array\s+name="revanced_spoof_video_streams_client_type_entry_values"\s*>(.*?)</string-array>')
if (-not $apkClientEntriesMatch.Success -or -not $apkClientValuesMatch.Success) {
    throw 'Decoded APK is missing the Spoof video streams client selector arrays.'
}
$apkClientEntryItems = @([regex]::Matches($apkClientEntriesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$apkClientValueItems = @([regex]::Matches($apkClientValuesMatch.Groups[1].Value, '<item>(.*?)</item>') | ForEach-Object { $_.Groups[1].Value.Trim() })
$expectedApkClientEntryItems = @('Android Reel','Android Reel (no auth)','Android VR 1.43.32','Android VR 1.64.34 (DASH)','Android Creator 26.10.000','visionOS (legacy 0.1)','visionOS 1.02','visionOS 1.03 (AV1)','visionOS Experimental 1.06','visionOS Experimental 1.06 (AV1)')
$expectedApkClientValueItems = @('ANDROID_REEL','ANDROID_REEL_NO_AUTH','ANDROID_VR_1_43_32','ANDROID_VR_1_64_34','ANDROID_CREATOR_26_10_000','VISIONOS','VISIONOS_1_02','VISIONOS_1_03','VISIONOS_1_06','VISIONOS_1_06_AV1')
if ($apkClientEntryItems.Count -ne $expectedApkClientEntryItems.Count -or $apkClientValueItems.Count -ne $expectedApkClientValueItems.Count -or $apkClientEntryItems.Count -ne $apkClientValueItems.Count) {
    throw 'Decoded APK Spoof client selector arrays have an unexpected item count.'
}
for ($arrayIndex = 0; $arrayIndex -lt $expectedApkClientValueItems.Count; $arrayIndex++) {
    if ($apkClientEntryItems[$arrayIndex] -ne $expectedApkClientEntryItems[$arrayIndex] -or $apkClientValueItems[$arrayIndex] -ne $expectedApkClientValueItems[$arrayIndex]) {
        throw "Decoded APK Spoof client selector entry/value mismatch at index $arrayIndex."
    }
}
Add-Report 'APK_SPOOF_CLIENT_SETTINGS_ARRAYS_VERSIONED=VERIFIED'
Add-Report "SETTINGS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES=VERIFIED'
Add-Report ("SETTINGS_PREFERENCE_RESOURCES_COUNT=" + $settingsMarkers.Count)
Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

Add-Report 'NO_SPOOF_DIAGNOSTIC_REBUILD=False'
Add-Report 'NO_SPOOF_DIAGNOSTIC_DISTRIBUTED=False'
Add-Report 'PREVIOUS_NO_SPOOF_DIAGNOSTIC_VERSION_CODE=1561299946; retained only as the minimum update version floor.'
Add-Report "NEXT_FULL_FEATURE_UPDATE_VERSION_CODE=$([int]$UpdateVersionCode + 1)"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
