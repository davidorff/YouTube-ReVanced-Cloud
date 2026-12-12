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
$MinimumInstalledVersionCode = '1561299935'
$DiagnosticComplianceVersionCode = '1561299935'
$PreviousFullFeatureUpdateVersionCode = '1561299936'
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

$javaPath = Join-Path $JdkRoot 'bin/java'
if (-not (Test-Path -LiteralPath $javaPath -PathType Leaf)) { throw "JDK 17 java not found: $javaPath" }
$javaVersion = @(& $javaPath -version 2>&1 | ForEach-Object { [string]$_ }) -join ' '
if ($javaVersion -notmatch 'version "17\.') { throw "Expected Java 17 under $JdkRoot; got $javaVersion" }
$javaDir = Split-Path -Parent $javaPath
$env:JAVA_HOME = Split-Path -Parent $javaDir
if (-not ($env:PATH -split [regex]::Escape([string][IO.Path]::PathSeparator) | Where-Object { $_ -ieq $javaDir })) {
    $env:PATH = "$javaDir$([IO.Path]::PathSeparator)$env:PATH"
}
$aapt = Join-Path $AndroidSdkRoot 'build-tools/36.0.0/aapt'
$apksigner = Join-Path $AndroidSdkRoot 'build-tools/36.0.0/apksigner'
$adb = Join-Path $AndroidSdkRoot 'platform-tools/adb'
foreach($tool in @($aapt,$apksigner)) {
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "Required Android/JDK tool missing: $tool" }
}

New-Item -ItemType Directory -Force -Path $OutputRoot,$BackupRoot,$DesktopRoot,$LogRoot | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$report = Join-Path $OutputRoot "INDEPENDENT-PACKAGE-BUILD-$stamp.txt"
$log = Join-Path $LogRoot "INDEPENDENT-PACKAGE-BUILD-$stamp.log"
$script:reportLines = [System.Collections.Generic.List[string]]::new()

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

$desktopApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($outApk))
if (Test-Path -LiteralPath $desktopApk) {
    $desktopApk = Join-Path $DesktopRoot "YouTube-ReVanced-21.39.525-Vertical-Swipe-Independent-$ExpectedVersionCode-$stamp.apk"
}
Copy-Item -LiteralPath $outApk -Destination $desktopApk
if ((Get-FileHash -LiteralPath $desktopApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $outApk -Algorithm SHA256).Hash) {
    throw 'Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_APK=$desktopApk"

# Build a second APK as an update candidate for the version above. It must keep
# the same package ID and signing identity while increasing only versionCode.
$VersionFloor = [int][Math]::Max([int]$MinimumInstalledVersionCode, [int]$DiagnosticComplianceVersionCode)
$VersionFloor = [int][Math]::Max($VersionFloor, [int]$PreviousFullFeatureUpdateVersionCode)
$UpdateVersionCode = ($VersionFloor + 1).ToString()
if ([int]$UpdateVersionCode -le [int]$ExpectedVersionCode -or
    [int]$UpdateVersionCode -le [int]$MinimumInstalledVersionCode -or
    [int]$UpdateVersionCode -le [int]$DiagnosticComplianceVersionCode -or
    [int]$UpdateVersionCode -le [int]$PreviousFullFeatureUpdateVersionCode) {
    throw 'Update candidate versionCode must be greater than the base APK, installed DIAG5, and reserved prior full-feature candidate.'
}
Add-Report "PREVIOUS_FULL_FEATURE_UPDATE_VERSION_CODE=$PreviousFullFeatureUpdateVersionCode"
Add-Report "NEXT_UPDATE_VERSION_CODE=$UpdateVersionCode"
$updateApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-Vertical-Swipe-GmsCore-Independent-UPDATE-$UpdateVersionCode-$stamp.apk"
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
$updateBuild = Invoke-Captured 'BUILD SAME-PACKAGE UPDATE CANDIDATE' $javaPath $updateArgs
if ($updateBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $updateApk -PathType Leaf)) {
    throw 'Could not build the same-package versionCode increment candidate.'
}
foreach ($patchName in @('Vertical video swipe','Disable auto captions','Swipe controls','GmsCore support','Suppress GmsCore uncertified-device screen','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $updateBuild.Text -Context 'UPDATE_BUILD'
    Add-Report "UPDATE_CANDIDATE_PATCH_APPLIED_SUCCESSFULLY=$patchName"
    }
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

# Decode the update APK and verify the official Swipe controls runtime host,
# its configuration provider, and the real preference resources.
$apktoolJar = Get-ChildItem -LiteralPath $DownloadsRoot -Filter 'apktool_2.11.1.jar' -File -Recurse |
    Select-Object -First 1
if (-not $apktoolJar) { throw 'Apktool 2.11.1 is required for Swipe controls bytecode verification.' }
$settingsDecodeRoot = Join-Path $WorkRoot "swipe-controls-settings-validation-$stamp"
$decodeResult = Invoke-Captured 'DECODE UPDATE APK FOR SWIPE CONTROLS VERIFICATION' $javaPath @(
    '-jar',$apktoolJar.FullName,'d','-f','-o',$settingsDecodeRoot,$updateApk
)
if ($decodeResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $settingsDecodeRoot -PathType Container)) {
    throw 'Could not decode update APK for Swipe controls verification.'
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
if (-not $mainActivityPath) { throw 'Decoded update APK does not contain the expected target MainActivity.' }
$mainActivityText = [IO.File]::ReadAllText($mainActivityPath)
$superLine = @([IO.File]::ReadAllLines($mainActivityPath) | Where-Object { $_.StartsWith('.super ') } | Select-Object -First 1)
if ($superLine.Count -eq 0 -or $superLine[0].Trim() -ne '.super Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;') {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}

$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostPath = Find-DecodedSmaliClass $settingsDecodeRoot $swipeHostDescriptor
if (-not $swipeHostPath) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }

$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configPath = Find-DecodedSmaliClass $settingsDecodeRoot $configDescriptor
if (-not $configPath) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }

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
    'revanced_disable_auto_captions'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing preference resource: $marker"
    }
    Add-Report "SETTINGS_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY=$mainActivityPath"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'
Add-Report 'SETTINGS_PREFERENCE_RESOURCES_COUNT=16'

$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}
$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName) -match '(?m)^\.class\s+.*Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;\s*
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName) -match '(?m)^\.class\s+.*Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;\s*
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $mainActivitySmali) { throw 'Decoded update APK does not contain the expected target MainActivity.' }
$mainActivityText = [IO.File]::ReadAllText($mainActivitySmali.FullName)
if ($mainActivityText -notmatch '(?m)^\.super Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;\s*
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}
$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($swipeHostDescriptor) } |
    Select-Object -First 1
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($configDescriptor) } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($configDescriptor) } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $mainActivitySmali) { throw 'Decoded update APK does not contain the expected target MainActivity.' }
$mainActivityText = [IO.File]::ReadAllText($mainActivitySmali.FullName)
if ($mainActivityText -notmatch '(?m)^\.super Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;\s*
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}
$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($swipeHostDescriptor) } |
    Select-Object -First 1
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($configDescriptor) } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $mainActivitySmali) { throw 'Decoded update APK does not contain the expected target MainActivity.' }
$mainActivityText = [IO.File]::ReadAllText($mainActivitySmali.FullName)
if ($mainActivityText -notmatch '(?m)^\.super Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;\s*
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}
$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($swipeHostDescriptor) } |
    Select-Object -First 1
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($configDescriptor) } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($configDescriptor) } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
 } |
    Select-Object -First 1
if (-not $mainActivitySmali) { throw 'Decoded update APK does not contain the expected target MainActivity.' }
$mainActivityText = [IO.File]::ReadAllText($mainActivitySmali.FullName)
if ($mainActivityText -notmatch '(?m)^\.super Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;\s*
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
) {
    throw 'MainActivity does not extend the SwipeControlsHostActivity wrapper.'
}
$swipeHostDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsHostActivity;'
$swipeHostSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($swipeHostDescriptor) } |
    Select-Object -First 1
if (-not $swipeHostSmali) { throw 'SwipeControlsHostActivity extension bytecode is missing from the update APK.' }
$configDescriptor = 'Lapp/revanced/extension/youtube/swipecontrols/SwipeControlsConfigurationProvider;'
$configSmali = Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.smali' -File -Recurse |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($configDescriptor) } |
    Select-Object -First 1
if (-not $configSmali) { throw 'SwipeControlsConfigurationProvider bytecode is missing from the update APK.' }
$settingsMarkers = @(
    'revanced_swipe_brightness',
    'revanced_swipe_volume',
    'revanced_swipe_press_to_engage',
    'revanced_swipe_haptic_feedback',
    'revanced_swipe_overlay_style',
    'revanced_swipe_threshold'
)
$resourceFiles = @(Get-ChildItem -LiteralPath $settingsDecodeRoot -Filter '*.xml' -File -Recurse)
$resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
foreach ($marker in $settingsMarkers) {
    if (-not $resourceText.Contains($marker)) {
        throw "Decoded APK is missing Swipe controls preference resource: $marker"
    }
    Add-Report "SWIPE_CONTROLS_SETTING_RESOURCE_VERIFIED=$marker"
}
Add-Report "SWIPE_CONTROLS_MAIN_ACTIVITY_SUPERCLASS=$mainActivityDescriptor"
Add-Report 'SWIPE_CONTROLS_HOST_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_CONFIGURATION_BYTECODE=VERIFIED'
Add-Report 'SWIPE_CONTROLS_SETTING_RESOURCES=VERIFIED'

Add-Report "UPDATE_CANDIDATE_APK_SHA256=$((Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopUpdateApk = Join-Path $DesktopRoot ([IO.Path]::GetFileName($updateApk))
if (Test-Path -LiteralPath $desktopUpdateApk) { throw "Desktop update candidate already exists; refusing to overwrite: $desktopUpdateApk" }
Copy-Item -LiteralPath $updateApk -Destination $desktopUpdateApk
if ((Get-FileHash -LiteralPath $desktopUpdateApk -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $updateApk -Algorithm SHA256).Hash) {
    throw 'Desktop update candidate copy hash mismatch.'
}
Add-Report "DESKTOP_UPDATE_CANDIDATE_APK=$desktopUpdateApk"

# Ordered launch-isolation builds, signed with the existing identity and using
# the same package name so each can be installed as an in-place diagnostic update.
$DiagnosticPackageOnlyVersionCode = '1561299931'
$diagnosticPackageOnlyApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-PACKAGE-ONLY-$DiagnosticPackageOnlyVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticPackageOnlyApk) { throw "Diagnostic output already exists: $diagnosticPackageOnlyApk" }
$diagnosticPackageOnlyArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticPackageOnlyVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticPackageOnlyApk,
    $stock
)
$diagnosticPackageOnlyBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 1: PACKAGE RENAME ONLY' $javaPath $diagnosticPackageOnlyArgs
if ($diagnosticPackageOnlyBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticPackageOnlyApk -PathType Leaf)) {
    throw 'Launch diagnostic 1 package-only build failed.'
}
foreach ($patchName in @('Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticPackageOnlyBuild.Text -Context 'LAUNCH_DIAG_PACKAGE_ONLY'
}
$diag1Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 METADATA' $aapt @('dump','badging',$diagnosticPackageOnlyApk)
if ($diag1Badging.ExitCode -ne 0 -or $diag1Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticPackageOnlyVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 1 package/version metadata mismatch.'
}
$diag1Cert = Get-CertificateFingerprint $diagnosticPackageOnlyApk $apksigner
if ($diag1Cert -ne $oldCert) { throw 'Launch diagnostic 1 signer differs from the established update identity.' }
$diag1Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 1 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticPackageOnlyApk,'AndroidManifest.xml')
if ($diag1Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 1 GmsCore manifest.' }
Assert-GmsCoreManifest $diag1Manifest.Text 'LAUNCH_DIAGNOSTIC_1'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PROFILE=GMSCORE_SUPPORT_BASELINE'
Add-Report 'LAUNCH_DIAGNOSTIC_1_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_1_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_1_APK=$diagnosticPackageOnlyApk"
Add-Report "LAUNCH_DIAGNOSTIC_1_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag1 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticPackageOnlyApk))
Copy-Item -LiteralPath $diagnosticPackageOnlyApk -Destination $desktopDiag1
if ((Get-FileHash -LiteralPath $desktopDiag1 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticPackageOnlyApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 1 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_1_APK=$desktopDiag1"

$DiagnosticGmsCoreVersionCode = '1561299932'
$diagnosticGmsCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-$DiagnosticGmsCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreApk" }
$diagnosticGmsCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Vertical video swipe',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreApk,
    $stock
)
$diagnosticGmsCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 2: GMSCORE + PACKAGE RENAME' $javaPath $diagnosticGmsCoreArgs
if ($diagnosticGmsCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 2 GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Vertical video swipe','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE'
}
$diag2Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreApk)
if ($diag2Badging.ExitCode -ne 0 -or $diag2Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 2 package/version metadata mismatch.'
}
$diag2Cert = Get-CertificateFingerprint $diagnosticGmsCoreApk $apksigner
if ($diag2Cert -ne $oldCert) { throw 'Launch diagnostic 2 signer differs from the established update identity.' }
$diag2Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 2 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreApk,'AndroidManifest.xml')
if ($diag2Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 2 GmsCore manifest.' }
Assert-GmsCoreManifest $diag2Manifest.Text 'LAUNCH_DIAGNOSTIC_2'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PROFILE=GMSCORE_PLUS_VERTICAL_SWIPE_NO_STREAM_SPOOF'
Add-Report 'LAUNCH_DIAGNOSTIC_2_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_2_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_2_APK=$diagnosticGmsCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_2_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag2 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreApk -Destination $desktopDiag2
if ((Get-FileHash -LiteralPath $desktopDiag2 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 2 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_2_APK=$desktopDiag2"

# DIAG-3 adds only Spoof video streams to the GmsCore baseline. This provides an
# independent comparison against DIAG-2, which adds only Vertical video swipe.
$DiagnosticSpoofVersionCode = '1561299933'
$diagnosticSpoofApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-SPOOF-STREAMS-$DiagnosticSpoofVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticSpoofApk) { throw "Diagnostic output already exists: $diagnosticSpoofApk" }
$diagnosticSpoofArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Spoof video streams',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticSpoofVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticSpoofApk,
    $stock
)
$diagnosticSpoofBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 3: GMSCORE + STREAM SPOOF' $javaPath $diagnosticSpoofArgs
if ($diagnosticSpoofBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticSpoofApk -PathType Leaf)) {
    throw 'Launch diagnostic 3 GmsCore/stream-spoof build failed.'
}
foreach ($patchName in @('GmsCore support','Spoof video streams','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticSpoofBuild.Text -Context 'LAUNCH_DIAG_SPOOF'
}
$diag3Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 METADATA' $aapt @('dump','badging',$diagnosticSpoofApk)
if ($diag3Badging.ExitCode -ne 0 -or $diag3Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticSpoofVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 3 package/version metadata mismatch.'
}
$diag3Cert = Get-CertificateFingerprint $diagnosticSpoofApk $apksigner
if ($diag3Cert -ne $oldCert) { throw 'Launch diagnostic 3 signer differs from the established update identity.' }
$diag3Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 3 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticSpoofApk,'AndroidManifest.xml')
if ($diag3Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 3 GmsCore manifest.' }
Assert-GmsCoreManifest $diag3Manifest.Text 'LAUNCH_DIAGNOSTIC_3'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PROFILE=GMSCORE_PLUS_STREAM_SPOOF_NO_VERTICAL_SWIPE'
Add-Report 'LAUNCH_DIAGNOSTIC_3_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_3_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_3_APK=$diagnosticSpoofApk"
Add-Report "LAUNCH_DIAGNOSTIC_3_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag3 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticSpoofApk))
Copy-Item -LiteralPath $diagnosticSpoofApk -Destination $desktopDiag3
if ((Get-FileHash -LiteralPath $desktopDiag3 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticSpoofApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 3 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_3_APK=$desktopDiag3"


# DIAG-4 isolates the GmsCore launch path from optional player-overlay and
# account-error text patches that are not validated for YouTube 21.39.525.
# GmsCore's mandatory stream-request dependency remains part of the profile.
$DiagnosticGmsCoreCoreVersionCode = '1561299934'
$diagnosticGmsCoreCoreApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-CORE-$DiagnosticGmsCoreCoreVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk) { throw "Diagnostic output already exists: $diagnosticGmsCoreCoreApk" }
$diagnosticGmsCoreCoreArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticGmsCoreCoreVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsCoreCoreApk,
    $stock
)
$diagnosticGmsCoreCoreBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 4: GMSCORE CORE WITHOUT OPTIONAL UI PATCHES' $javaPath $diagnosticGmsCoreCoreArgs
if ($diagnosticGmsCoreCoreBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsCoreCoreApk -PathType Leaf)) {
    throw 'Launch diagnostic 4 clean GmsCore build failed.'
}
foreach ($patchName in @('GmsCore support','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsCoreCoreBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_CORE'
}
if ($diagnosticGmsCoreCoreBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded') {
    throw 'DIAG4 unexpectedly applied the incompatible optional player-overlay patch.'
}
$diag4Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 METADATA' $aapt @('dump','badging',$diagnosticGmsCoreCoreApk)
if ($diag4Badging.ExitCode -ne 0 -or $diag4Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticGmsCoreCoreVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 4 package/version metadata mismatch.'
}
$diag4Cert = Get-CertificateFingerprint $diagnosticGmsCoreCoreApk $apksigner
if ($diag4Cert -ne $oldCert) { throw 'Launch diagnostic 4 signer differs from the established update identity.' }
$diag4Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 4 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsCoreCoreApk,'AndroidManifest.xml')
if ($diag4Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 4 GmsCore manifest.' }
Assert-GmsCoreManifest $diag4Manifest.Text 'LAUNCH_DIAGNOSTIC_4'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PROFILE=GMSCORE_CORE_WITHOUT_OPTIONAL_UI_AND_ACCOUNT_TEXT_PATCHES'
Add-Report 'LAUNCH_DIAGNOSTIC_4_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_4_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_4_APK=$diagnosticGmsCoreCoreApk"
Add-Report "LAUNCH_DIAGNOSTIC_4_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag4 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsCoreCoreApk))
Copy-Item -LiteralPath $diagnosticGmsCoreCoreApk -Destination $desktopDiag4
if ((Get-FileHash -LiteralPath $desktopDiag4 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsCoreCoreApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 4 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_4_APK=$desktopDiag4"

 
# DIAG-5 applies the verified disabled-result behavior to the same clean GmsCore
# core profile as DIAG-4. It is the next installable update after versionCode 9934.
$diagnosticGmsComplianceApk = Join-Path $OutputRoot "YouTube-ReVanced-21.39.525-LAUNCH-DIAG-GMSCORE-COMPLIANCE-$DiagnosticComplianceVersionCode-$stamp.apk"
if (Test-Path -LiteralPath $diagnosticGmsComplianceApk) { throw "Diagnostic output already exists: $diagnosticGmsComplianceApk" }
$diagnosticGmsComplianceArgs = @(
    '-jar',$cli,'patch','-b','-p',$rvp,'--exclusive',
    '-e','GmsCore support',
    '-e','Suppress GmsCore uncertified-device screen',
    '-e','Change package name',
    '-e','Change version code',
    '-OPackage name=app.revanced.android.youtube',
    "-OVersion code=$DiagnosticComplianceVersionCode",
    '-OUpdate permissions=true',
    '-OUpdate providers=true',
    '--keystore',$backupKey,
    '--keystore-entry-alias','ReVanced Key',
    '-o',$diagnosticGmsComplianceApk,
    $stock
)
$diagnosticGmsComplianceBuild = Invoke-Captured 'BUILD LAUNCH DIAGNOSTIC 5: GMSCORE CORE WITH DEVICE-COMPLIANCE SCREEN SUPPRESSED' $javaPath $diagnosticGmsComplianceArgs
if ($diagnosticGmsComplianceBuild.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diagnosticGmsComplianceApk -PathType Leaf)) {
    throw 'Launch diagnostic 5 GmsCore device-compliance build failed.'
}
foreach ($patchName in @('GmsCore support','Suppress GmsCore uncertified-device screen','Change package name','Change version code')) {
    Assert-PatchSucceeded -PatchName $patchName -Output $diagnosticGmsComplianceBuild.Text -Context 'LAUNCH_DIAG_GMSCORE_COMPLIANCE'
}
if ($diagnosticGmsComplianceBuild.Text -match '(?m)"Hide player overlay buttons"\s+succeeded' -or
    $diagnosticGmsComplianceBuild.Text -match '(?m)"Account credentials invalid text"\s+succeeded') {
    throw 'DIAG5 unexpectedly applied one of the unvalidated optional GmsCore UI patches.'
}
$diag5Badging = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 METADATA' $aapt @('dump','badging',$diagnosticGmsComplianceApk)
if ($diag5Badging.ExitCode -ne 0 -or $diag5Badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$DiagnosticComplianceVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
    throw 'Launch diagnostic 5 package/version metadata mismatch.'
}
$diag5Cert = Get-CertificateFingerprint $diagnosticGmsComplianceApk $apksigner
if ($diag5Cert -ne $oldCert) { throw 'Launch diagnostic 5 signer differs from the established update identity.' }
$diag5Manifest = Invoke-Captured 'VERIFY LAUNCH DIAGNOSTIC 5 GMSCORE MANIFEST' $aapt @('dump','xmltree',$diagnosticGmsComplianceApk,'AndroidManifest.xml')
if ($diag5Manifest.ExitCode -ne 0) { throw 'Could not inspect launch diagnostic 5 GmsCore manifest.' }
Assert-GmsCoreManifest $diag5Manifest.Text 'LAUNCH_DIAGNOSTIC_5'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PROFILE=GMSCORE_CORE_WITH_DEVICE_COMPLIANCE_FALSE_RESULT'
Add-Report 'LAUNCH_DIAGNOSTIC_5_PACKAGE_VERSION_RESULT=PASS'
Add-Report 'LAUNCH_DIAGNOSTIC_5_SIGNING_CONTINUITY_RESULT=PASS'
Add-Report "LAUNCH_DIAGNOSTIC_5_APK=$diagnosticGmsComplianceApk"
Add-Report "LAUNCH_DIAGNOSTIC_5_APK_SHA256=$((Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash.ToLowerInvariant())"
$desktopDiag5 = Join-Path $DesktopRoot ([IO.Path]::GetFileName($diagnosticGmsComplianceApk))
Copy-Item -LiteralPath $diagnosticGmsComplianceApk -Destination $desktopDiag5
if ((Get-FileHash -LiteralPath $desktopDiag5 -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $diagnosticGmsComplianceApk -Algorithm SHA256).Hash) {
    throw 'Launch diagnostic 5 Desktop copy hash mismatch.'
}
Add-Report "DESKTOP_LAUNCH_DIAGNOSTIC_5_APK=$desktopDiag5"

Add-Report "REPORT=$report"
Add-Report "LOG=$log"
[IO.File]::WriteAllLines($report,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllLines($log,$script:reportLines,(New-Object System.Text.UTF8Encoding($false)))
Write-Host 'INDEPENDENT_PACKAGE_BUILD_RESULT=SUCCESS'
