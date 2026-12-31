[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PortRoot,
    [Parameter(Mandatory=$true)][string]$WorkRoot,
    [Parameter(Mandatory=$true)][string]$DownloadsRoot,
    [Parameter(Mandatory=$true)][string]$JdkRoot,
    [Parameter(Mandatory=$true)][string]$AndroidSdkRoot,
    [Parameter(Mandatory=$true)][string]$OutputRoot,
    [Parameter(Mandatory=$true)][string]$LogRoot,
    [Parameter(Mandatory=$true)][string]$OriginalApkDirectory,
    [Parameter(Mandatory=$true)][string]$ExpectedRvpHash
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ExpectedPortBranch = 'port/youtube-21.39.525'
$ExpectedPortHead = '5590017e457db37e5eddd69c8f8efc465da87155'
$ExpectedCliHash = 'c25549bc17d59d2eb94fa5f86e60e9b77a02772ca88f7050f8f1276f923a9958'
$ExpectedStockHash = '6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807'
$ExpectedSigningKeyHash = 'e5bde87c35f22d6ae38e7a20febfc6025a02fad1c4be3afcb0aa518bdfa03e3f'
$ExpectedSignerCertificateSha256 = '3b76e8de1711a90fe0327724911079033b53e8ccbf35c37c9e9ebfd16085a595'
$ExpectedPackage = 'app.revanced.android.youtube'
$ExpectedVersionCode = '1561299928'
$ExpectedVersionName = '21.39.525'
$isWindowsRunner = $env:OS -eq 'Windows_NT'

$script:ReportLines = [System.Collections.Generic.List[string]]::new()
function Add-Report([string]$Value) {
    $script:ReportLines.Add($Value)
    Write-Host $Value
}
function Invoke-Captured([string]$Name,[string]$FilePath,[string[]]$Arguments) {
    Add-Report "===== $Name ====="
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @(& $FilePath @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPreference
    }
    $text = @($output | ForEach-Object { [string]$_ })
    Add-Report "EXIT_CODE=$exitCode"
    foreach ($line in $text) { Add-Report $line }
    return [PSCustomObject]@{ ExitCode=$exitCode; Lines=$text; Text=($text -join [Environment]::NewLine) }
}
function Find-Hash([string[]]$Roots,[string]$Pattern,[string]$ExpectedHash) {
    foreach ($root in $Roots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $root -Filter $Pattern -File -Recurse -ErrorAction SilentlyContinue)) {
            if ((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -eq $ExpectedHash) {
                return $file.FullName
            }
        }
    }
    return $null
}
function Get-CertificateFingerprint([string]$Apk,[string]$ApkSigner) {
    $result = Invoke-Captured "VERIFY SIGNER: $([IO.Path]::GetFileName($Apk))" $ApkSigner @('verify','--print-certs',$Apk)
    if ($result.ExitCode -ne 0) { throw "apksigner verification failed: $Apk" }
    if ($result.Text -notmatch 'Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F]+)') {
        throw "Could not read signer certificate SHA-256 from $Apk"
    }
    return $Matches[1].ToLowerInvariant()
}
function Get-ToolPath([string[]]$RelativeCandidates,[string]$Label) {
    foreach ($relative in $RelativeCandidates) {
        $path = Join-Path $AndroidSdkRoot $relative
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
    throw "$Label not found under $AndroidSdkRoot (checked: $($RelativeCandidates -join ', '))"
}

try {
    foreach ($root in @($PortRoot,$WorkRoot,$DownloadsRoot,$JdkRoot,$AndroidSdkRoot,$OriginalApkDirectory)) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Required directory missing: $root" }
    }
    if ($ExpectedRvpHash -notmatch '^[0-9a-f]{64}$') { throw "Invalid expected RVP SHA-256: $ExpectedRvpHash" }

    $git = (Get-Command git -ErrorAction Stop).Source
    $branch = ([string](& $git -C $PortRoot branch --show-current)).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Could not read pinned source branch.' }
    $head = ([string](& $git -C $PortRoot rev-parse HEAD)).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Could not read pinned source HEAD.' }
    if ($branch -ne $ExpectedPortBranch -or $head -ne $ExpectedPortHead) {
        throw "Pinned source identity mismatch: expected $ExpectedPortBranch/$ExpectedPortHead; found $branch/$head."
    }
    Add-Report "PINNED_SOURCE=$branch@$head"

    $javaRelativeCandidates = if ($isWindowsRunner) { @('bin/java.exe','bin/java') } else { @('bin/java','bin/java.exe') }
    $javaPath = $null
    foreach ($candidate in $javaRelativeCandidates) {
        $candidatePath = Join-Path $JdkRoot $candidate
        if (Test-Path -LiteralPath $candidatePath -PathType Leaf) { $javaPath = $candidatePath; break }
    }
    if (-not $javaPath) { throw "JDK 17 java not found under $JdkRoot." }
    $javaVersion = (Invoke-Captured 'CHECK PINNED JDK' $javaPath @('-version')).Text
    if ($javaVersion -notmatch 'version "17\.') { throw "Expected JDK 17, found: $javaVersion" }

    $aaptCandidates = if ($isWindowsRunner) { @('build-tools/36.0.0/aapt.exe','build-tools/36.0.0/aapt') } else { @('build-tools/36.0.0/aapt') }
    $apksignerCandidates = if ($isWindowsRunner) { @('build-tools/36.0.0/apksigner.bat','build-tools/36.0.0/apksigner') } else { @('build-tools/36.0.0/apksigner') }
    $aapt = Get-ToolPath $aaptCandidates 'AAPT'
    $apksigner = Get-ToolPath $apksignerCandidates 'apksigner'
    $apktool = Join-Path $DownloadsRoot 'apktool_2.11.1.jar'
    if (-not (Test-Path -LiteralPath $apktool -PathType Leaf)) { throw "Apktool 2.11.1 JAR is missing: $apktool" }

    $cli = Find-Hash @($WorkRoot,$DownloadsRoot) 'revanced-cli-6.0.0-all.jar' $ExpectedCliHash
    $rvp = Find-Hash @((Join-Path $WorkRoot 'vertical-video-swipe-source-test')) 'official-vertical-video-swipe-gmscore-*.rvp' $ExpectedRvpHash
    $stock = Find-Hash @($DownloadsRoot,$WorkRoot) '*.apk' $ExpectedStockHash
    $baselineApk = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.apk'
    $signingKey = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.keystore'
    foreach ($item in @(@{Name='CLI';Path=$cli},@{Name='RVP';Path=$rvp},@{Name='stock APK';Path=$stock})) {
        if (-not $item.Path) { throw "Verified $($item.Name) not found by pinned SHA-256." }
    }
    if (-not (Test-Path -LiteralPath $baselineApk -PathType Leaf)) { throw "Source-build signed baseline APK missing: $baselineApk" }
    if (-not (Test-Path -LiteralPath $signingKey -PathType Leaf)) { throw "Pinned signing keystore missing: $signingKey" }
    $keyHash = (Get-FileHash -LiteralPath $signingKey -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($keyHash -ne $ExpectedSigningKeyHash) { throw "Pinned signing key SHA-256 mismatch: $keyHash" }

    $oldCert = Get-CertificateFingerprint $baselineApk $apksigner
    if ($oldCert -ne $ExpectedSignerCertificateSha256) {
        throw "Source-build baseline signer identity mismatch: $oldCert"
    }

    New-Item -ItemType Directory -Force -Path $OutputRoot,$LogRoot | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $probeApk = Join-Path $OutputRoot "YouTube-21.39.525-Enable-Debugging-Probe-$stamp.apk"
    $decodeRoot = Join-Path $WorkRoot "enable-debugging-probe-decoded-$stamp"
    if (Test-Path -LiteralPath $probeApk) { throw "Probe APK already exists; refusing overwrite: $probeApk" }
    if (Test-Path -LiteralPath $decodeRoot) { throw "Decode output already exists; refusing reuse: $decodeRoot" }

    Add-Report '=== ISOLATED ENABLE DEBUGGING TARGET PATCH PROBE ==='
    Add-Report "RUNNER_PLATFORM=$(if ($isWindowsRunner) { 'Windows' } else { 'Linux' })"
    Add-Report "CLI_SHA256=$ExpectedCliHash"
    Add-Report "RVP=$rvp"
    Add-Report "RVP_SHA256=$ExpectedRvpHash"
    Add-Report "STOCK_APK=$stock"
    Add-Report "STOCK_APK_SHA256=$ExpectedStockHash"
    Add-Report "SIGNING_KEY_SHA256=$keyHash"
    Add-Report "BASELINE_SIGNER_SHA256=$oldCert"
    Add-Report 'FULL_UPDATE_BUILD_PERFORMED=False'
    Add-Report 'VERSIONCODE_1561299953_BUILD_PERFORMED=False'

    $patchArgs = @(
        '-jar',$cli,'patch','-b','-p',$rvp,
        '--exclusive',
        '-e','Enable debugging',
        '-e','Change package name',
        '-OPackage name=app.revanced.android.youtube',
        '-OUpdate permissions=true',
        '-OUpdate providers=true',
        '--keystore',$signingKey,
        '--keystore-entry-alias','ReVanced Key',
        '-o',$probeApk,
        $stock
    )
    $patch = Invoke-Captured 'APPLY ONLY ENABLE DEBUGGING TO EXACT YOUTUBE 21.39.525 STOCK APK' $javaPath $patchArgs
    if ($patch.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $probeApk -PathType Leaf)) {
        throw "Enable debugging isolated patch application failed (exit=$($patch.ExitCode))."
    }
    foreach ($patchName in @('Enable debugging','Change package name')) {
        $escaped = [regex]::Escape($patchName)
        if ($patch.Text -match '(?m)"' + $escaped + '"[ \t]+failed\s*:') {
            throw "ReVanced CLI reports patch failure: $patchName"
        }
        if ($patch.Text -notmatch '(?m)"' + $escaped + '"[ \t]+succeeded\b') {
            throw "ReVanced CLI did not explicitly report patch success: $patchName"
        }
        Add-Report "PATCH_APPLIED_SUCCESSFULLY=$patchName"
    }

    $badging = Invoke-Captured 'VERIFY PROBE APK PACKAGE AND VERSION' $aapt @('dump','badging',$probeApk)
    if ($badging.ExitCode -ne 0 -or $badging.Text -notmatch "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$ExpectedVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'") {
        throw 'Enable debugging probe APK package/version metadata does not match the pinned target.'
    }
    Add-Report 'PACKAGE_VERSION_IDENTITY=PASS'

    $newCert = Get-CertificateFingerprint $probeApk $apksigner
    if ($newCert -ne $oldCert) { throw "Probe APK signer mismatch: baseline=$oldCert probe=$newCert" }
    Add-Report "PROBE_SIGNER_SHA256=$newCert"
    Add-Report 'SIGNER_CONTINUITY=PASS'

    $decode = Invoke-Captured 'DECODE ENABLE DEBUGGING PROBE APK' $javaPath @('-jar',$apktool,'d','-f','-o',$decodeRoot,$probeApk)
    if ($decode.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $decodeRoot -PathType Container)) {
        throw 'Apktool could not decode the Enable debugging probe APK.'
    }
    $smaliFiles = @(Get-ChildItem -LiteralPath $decodeRoot -Filter '*.smali' -File -Recurse)
    if ($smaliFiles.Count -eq 0) { throw 'Decoded probe APK contains no smali files.' }
    $allSmali = ($smaliFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

    $debugMethods = @(
        'patch_getBooleanFeatureFlag',
        'patch_getDoubleFeatureFlag',
        'patch_getLongFeatureFlag',
        'patch_getStringFeatureFlag'
    )
    foreach ($methodName in $debugMethods) {
        $invocationPattern = '(?m)^\s*invoke-virtual/range\s+\{[^}]+\},\s+Lxig;->' + [regex]::Escape($methodName) + '\('
        $invocationCount = [regex]::Matches($allSmali,$invocationPattern).Count
        if ($invocationCount -lt 1) {
            throw "Decoded DEX is missing the expected invoke-virtual/range call to Lxig;->$methodName."
        }
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\('
        $declaration = [regex]::Match($allSmali,$declarationPattern)
        if (-not $declaration.Success -or $declaration.Groups['flags'].Value -match '\bstatic\b') {
            throw "Decoded DEX helper is missing or incorrectly static: Lxig;->$methodName."
        }
        Add-Report "DEX_INSTANCE_HELPER=$methodName INVOKE_VIRTUAL_RANGE_COUNT=$invocationCount NON_STATIC_DECLARATION=PASS"
    }
    Add-Report 'ENABLE_DEBUGGING_INSTANCE_DEX_CALLS=VERIFIED'

    $resourceFiles = @(Get-ChildItem -LiteralPath $decodeRoot -Filter '*.xml' -File -Recurse)
    $resourceText = ($resourceFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($marker in @('revanced_debug','revanced_debug_protocolbuffer','revanced_debug_stacktrace','revanced_debug_toast_on_error')) {
        if (-not $resourceText.Contains($marker)) { throw "Decoded probe APK is missing Enable debugging preference resource: $marker" }
        Add-Report "DEBUGGING_SETTINGS_RESOURCE_VERIFIED=$marker"
    }

    $apkHash = (Get-FileHash -LiteralPath $probeApk -Algorithm SHA256).Hash.ToLowerInvariant()
    Add-Report "PROBE_APK=$probeApk"
    Add-Report "PROBE_APK_SIZE=$((Get-Item -LiteralPath $probeApk).Length)"
    Add-Report "PROBE_APK_SHA256=$apkHash"
    Add-Report 'ENABLE_DEBUGGING_ISOLATED_PROBE_RESULT=PASS'
    Add-Report 'APK_DISTRIBUTED_AS_RELEASE=False'
    $reportPath = Join-Path $OutputRoot "ENABLE-DEBUGGING-PROBE-$stamp.txt"
    [IO.File]::WriteAllLines($reportPath,$script:ReportLines,(New-Object System.Text.UTF8Encoding($false)))
    Write-Host "ENABLE_DEBUGGING_PROBE_REPORT=$reportPath"
} catch {
    Add-Report 'ENABLE_DEBUGGING_ISOLATED_PROBE_RESULT=FAILED'
    Add-Report "ERROR=$($_.Exception.Message)"
    if ($OutputRoot -and (Test-Path -LiteralPath $OutputRoot -PathType Container)) {
        $failurePath = Join-Path $OutputRoot ("ENABLE-DEBUGGING-PROBE-FAILED-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".txt")
        [IO.File]::WriteAllLines($failurePath,$script:ReportLines,(New-Object System.Text.UTF8Encoding($false)))
        Write-Host "ENABLE_DEBUGGING_PROBE_FAILURE_REPORT=$failurePath"
    }
    throw
}
