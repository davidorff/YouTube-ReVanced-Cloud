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
$ExpectedExtensionDescriptor = 'Lapp/revanced/extension/shared/spoof/SpoofVideoStreamsPatch;'
$HookMethodNames = @('logStreamingDataHook','logStreamingDataApplied')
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
    $lines = @($output | ForEach-Object { [string]$_ })
    Add-Report "EXIT_CODE=$exitCode"
    foreach ($line in $lines) { Add-Report $line }
    return [PSCustomObject]@{ ExitCode=$exitCode; Lines=$lines; Text=($lines -join [Environment]::NewLine) }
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
function Get-AndroidTool([string[]]$RelativeCandidates,[string]$Label) {
    foreach ($relative in $RelativeCandidates) {
        $path = Join-Path $AndroidSdkRoot $relative
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
    throw "$Label not found under $AndroidSdkRoot (checked: $($RelativeCandidates -join ', '))"
}
function Save-Report([string]$Name) {
    if (-not (Test-Path -LiteralPath $OutputRoot -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $OutputRoot | Out-Null
    }
    $reportPath = Join-Path $OutputRoot $Name
    Add-Report "PROBE_REPORT=$reportPath"
    [IO.File]::WriteAllLines($reportPath,$script:ReportLines,(New-Object System.Text.UTF8Encoding($false)))
}

try {
    if (-not $isWindowsRunner) { throw "This diagnostic probe is restricted to GitHub-hosted Windows; OS=$env:OS" }
    foreach ($root in @($PortRoot,$WorkRoot,$DownloadsRoot,$JdkRoot,$AndroidSdkRoot,$OriginalApkDirectory,$LogRoot)) {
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
    Add-Report 'RUNNER_PLATFORM=GitHub-hosted Windows 2025'
    Add-Report 'FULL_UPDATE_BUILD_PERFORMED=False'
    Add-Report 'VERSIONCODE_1561299953_BUILD_PERFORMED=False'
    Add-Report 'RELEASE_OR_DISTRIBUTION_PERFORMED=False'
    Add-Report "EXPECTED_SHARED_EXTENSION_OWNER=$ExpectedExtensionDescriptor"

    $javaCandidates = if ($isWindowsRunner) { @('bin/java.exe','bin/java') } else { @('bin/java','bin/java.exe') }
    $java = $null
    foreach ($relative in $javaCandidates) {
        $candidate = Join-Path $JdkRoot $relative
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $java = $candidate; break }
    }
    if (-not $java) { throw "JDK 17 java executable missing under $JdkRoot." }
    $javaVersion = (Invoke-Captured 'CHECK JDK 17' $java @('-version')).Text
    if ($javaVersion -notmatch 'version "17\.') { throw "Expected JDK 17, found: $javaVersion" }

    $aapt = Get-AndroidTool @('build-tools/36.0.0/aapt.exe','build-tools/36.0.0/aapt') 'AAPT'
    $apksigner = Get-AndroidTool @('build-tools/36.0.0/apksigner.bat','build-tools/36.0.0/apksigner') 'apksigner'
    $apktool = Join-Path $DownloadsRoot 'apktool_2.11.1.jar'
    if (-not (Test-Path -LiteralPath $apktool -PathType Leaf)) { throw "Apktool 2.11.1 JAR missing: $apktool" }

    $cli = Find-Hash @($WorkRoot,$DownloadsRoot) 'revanced-cli-6.0.0-all.jar' $ExpectedCliHash
    $rvp = Find-Hash @((Join-Path $WorkRoot 'vertical-video-swipe-source-test')) 'official-vertical-video-swipe-gmscore-*.rvp' $ExpectedRvpHash
    $stock = Find-Hash @($DownloadsRoot,$WorkRoot) '*.apk' $ExpectedStockHash
    $baselineApk = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.apk'
    $signingKey = Join-Path $OriginalApkDirectory 'youtube-21.39.525-revanced-vertical-swipe.keystore'
    foreach ($item in @(@{Name='CLI';Path=$cli},@{Name='RVP';Path=$rvp},@{Name='stock APK';Path=$stock})) {
        if (-not $item.Path) { throw "Verified $($item.Name) not found by its pinned SHA-256." }
    }
    if (-not (Test-Path -LiteralPath $baselineApk -PathType Leaf)) { throw "Signed baseline APK missing: $baselineApk" }
    if (-not (Test-Path -LiteralPath $signingKey -PathType Leaf)) { throw "Pinned signing key missing: $signingKey" }
    $keyHash = (Get-FileHash -LiteralPath $signingKey -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($keyHash -ne $ExpectedSigningKeyHash) { throw "Pinned signing key SHA-256 mismatch: $keyHash" }
    $baselineSigner = Get-CertificateFingerprint $baselineApk $apksigner
    if ($baselineSigner -ne $ExpectedSignerCertificateSha256) {
        throw "Baseline signer certificate mismatch: $baselineSigner"
    }
    Add-Report "CLI_SHA256=$ExpectedCliHash"
    Add-Report "RVP=$rvp"
    Add-Report "RVP_SHA256=$ExpectedRvpHash"
    Add-Report "STOCK_APK=$stock"
    Add-Report "STOCK_APK_SHA256=$ExpectedStockHash"
    Add-Report "SIGNING_KEY_SHA256=$keyHash"
    Add-Report "BASELINE_SIGNER_SHA256=$baselineSigner"

    New-Item -ItemType Directory -Force -Path $OutputRoot,$LogRoot | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $probeApk = Join-Path $OutputRoot "SPOOF-DEX-PROBE-$stamp.apk"
    $decodeRoot = Join-Path $WorkRoot "spoof-dex-probe-decoded-$stamp"
    if (Test-Path -LiteralPath $probeApk) { throw "Refusing to overwrite probe APK: $probeApk" }
    if (Test-Path -LiteralPath $decodeRoot) { throw "Refusing to reuse decode directory: $decodeRoot" }

    $patchArgs = @(
        '-jar',$cli,'patch','-b','-p',$rvp,
        '--exclusive',
        '-e','Spoof video streams',
        '-e','Change package name',
        '-OPackage name=app.revanced.android.youtube',
        '-OUpdate permissions=true',
        '-OUpdate providers=true',
        '--keystore',$signingKey,
        '--keystore-entry-alias','ReVanced Key',
        '-o',$probeApk,
        $stock
    )
    $patch = Invoke-Captured 'APPLY ONLY SPOOF VIDEO STREAMS TO PINNED YOUTUBE 21.39.525 STOCK APK' $java $patchArgs
    if ($patch.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $probeApk -PathType Leaf)) {
        throw "Spoof Video Streams isolated patch application failed (exit=$($patch.ExitCode))."
    }
    foreach ($name in @('Spoof video streams','Change package name')) {
        $escaped = [regex]::Escape($name)
        if ($patch.Text -match '(?m)"' + $escaped + '"[ \t]+failed\s*:') {
            throw "ReVanced CLI reports a failed patch: $name"
        }
        if ($patch.Text -notmatch '(?m)"' + $escaped + '"[ \t]+succeeded\b') {
            throw "ReVanced CLI did not explicitly confirm patch success: $name"
        }
        Add-Report "PATCH_APPLIED_SUCCESSFULLY=$name"
    }

    $badging = Invoke-Captured 'VERIFY SPOOF PROBE PACKAGE AND VERSION' $aapt @('dump','badging',$probeApk)
    $identityPattern = "package: name='$([regex]::Escape($ExpectedPackage))' versionCode='$ExpectedVersionCode' versionName='$([regex]::Escape($ExpectedVersionName))'"
    if ($badging.ExitCode -ne 0 -or $badging.Text -notmatch $identityPattern) {
        throw 'Spoof DEX probe package/version identity does not match the pinned YouTube target.'
    }
    Add-Report 'PACKAGE_VERSION_IDENTITY=PASS'
    $probeSigner = Get-CertificateFingerprint $probeApk $apksigner
    if ($probeSigner -ne $baselineSigner) { throw "Spoof probe signer mismatch: baseline=$baselineSigner probe=$probeSigner" }
    Add-Report "PROBE_SIGNER_SHA256=$probeSigner"
    Add-Report 'SIGNER_CONTINUITY=PASS'

    $decode = Invoke-Captured 'DECODE SPOOF VIDEO STREAMS PROBE APK' $java @('-jar',$apktool,'d','-f','-o',$decodeRoot,$probeApk)
    if ($decode.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $decodeRoot -PathType Container)) {
        throw 'Apktool could not decode the isolated Spoof probe APK.'
    }
    $smaliFiles = @(Get-ChildItem -LiteralPath $decodeRoot -Filter '*.smali' -File -Recurse)
    if ($smaliFiles.Count -eq 0) { throw 'Decoded Spoof probe APK contains no smali files.' }
    Add-Report "DECODED_SMALI_FILE_COUNT=$($smaliFiles.Count)"
    $allSmaliText = ($smaliFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine

    $callRows = [System.Collections.Generic.List[string]]::new()
    $helperRecords = [System.Collections.Generic.List[object]]::new()
    $extensionFile = $null
    foreach ($smaliFile in $smaliFiles) {
        $lines = [IO.File]::ReadAllLines($smaliFile.FullName)
        $classLine = ($lines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
        if ($classLine -and $classLine.Contains($ExpectedExtensionDescriptor)) {
            $extensionFile = $smaliFile
        }
        $currentMethod = ''
        $capturing = $false
        $helperLines = $null
        for ($lineIndex = 0; $lineIndex -lt $lines.Count; $lineIndex++) {
            $line = $lines[$lineIndex]
            if ($line -match '^\s*\.method\b') {
                $currentMethod = $line.Trim()
                $capturing = $currentMethod -match '\bpatch_setStreamingData\('
                if ($capturing) {
                    $helperLines = [System.Collections.Generic.List[string]]::new()
                    $helperLines.Add($line)
                }
            } elseif ($capturing) {
                $helperLines.Add($line)
            }

            if ($line.Contains('logStreamingDataHook') -or $line.Contains('logStreamingDataApplied')) {
                $callRows.Add("FILE=$($smaliFile.FullName) CLASS=$classLine METHOD=$currentMethod LINE=$($lineIndex + 1) TEXT=$($line.Trim())")
            }

            if ($capturing -and $line.Trim() -eq '.end method') {
                $helperRecords.Add([PSCustomObject]@{
                    File=$smaliFile.FullName
                    ClassDeclaration=$classLine
                    MethodDeclaration=$currentMethod
                    Text=($helperLines -join [Environment]::NewLine)
                })
                $capturing=$false
                $helperLines=$null
            }
        }
    }

    Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW_COUNT=$($callRows.Count)"
    if ($callRows.Count -eq 0) {
        Add-Report 'SPOOF_FINAL_DEX_HOOK_REFERENCE_ROWS=NONE'
    } else {
        foreach ($row in $callRows) { Add-Report "SPOOF_FINAL_DEX_HOOK_REFERENCE_ROW=$row" }
    }
    Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_COUNT=$($helperRecords.Count)"
    foreach ($helper in $helperRecords) {
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_CLASS=$($helper.ClassDeclaration)"
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_METHOD=$($helper.MethodDeclaration)"
        Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_FILE=$($helper.File)"
        foreach ($line in ($helper.Text -split '\r?\n')) {
            Add-Report "SPOOF_SET_STREAMING_DATA_HELPER_BODY=$line"
        }
    }

    if (-not $extensionFile) {
        Add-Report "SPOOF_EXTENSION_CLASS_MISSING=$ExpectedExtensionDescriptor"
        throw "Decoded DEX is missing the shared Spoof extension class: $ExpectedExtensionDescriptor"
    }
    $extensionLines = [IO.File]::ReadAllLines($extensionFile.FullName)
    $extensionClassLine = ($extensionLines | Where-Object { $_ -match '^\s*\.class\s+' } | Select-Object -First 1)
    Add-Report "SPOOF_EXTENSION_CLASS_DECLARATION=$extensionClassLine"
    Add-Report "SPOOF_EXTENSION_CLASS_FILE=$($extensionFile.FullName)"
    $extensionText = $extensionLines -join [Environment]::NewLine
    foreach ($methodName in $HookMethodNames) {
        $declarationPattern = '(?m)^\s*\.method\s+(?<flags>[^\r\n]*)\b' + [regex]::Escape($methodName) + '\(\)V'
        $match = [regex]::Match($extensionText,$declarationPattern)
        if (-not $match.Success -or $match.Groups['flags'].Value -notmatch '\bstatic\b') {
            Add-Report "SPOOF_EXTENSION_METHOD_MISSING_OR_NOT_STATIC=$methodName"
            throw "Shared Spoof extension method is missing or not static: $ExpectedExtensionDescriptor->$methodName()V"
        }
        Add-Report "SPOOF_EXTENSION_METHOD_DECLARATION=$($match.Value.Trim())"
        $methodStart = -1
        for ($i = 0; $i -lt $extensionLines.Count; $i++) {
            if ($extensionLines[$i] -match $declarationPattern) { $methodStart=$i; break }
        }
        for ($i = $methodStart; $i -lt $extensionLines.Count; $i++) {
            Add-Report "SPOOF_EXTENSION_METHOD_BODY=$($extensionLines[$i])"
            if ($extensionLines[$i].Trim() -eq '.end method') { break }
        }
    }

    if ($helperRecords.Count -ne 1) {
        Add-Report "SPOOF_HELPER_COUNT_CHECK=FAIL expected=1 actual=$($helperRecords.Count)"
        throw "Expected exactly one patch_setStreamingData helper; found $($helperRecords.Count)."
    }
    $helperText = $helperRecords[0].Text
    foreach ($methodName in $HookMethodNames) {
        $pattern = '(?m)^\s*invoke-static\s+\{\s*\}\s*,\s*' +
            [regex]::Escape($ExpectedExtensionDescriptor) + '->' +
            [regex]::Escape($methodName) + '\(\)V'
        $helperCount = [regex]::Matches($helperText,$pattern).Count
        $aggregateCount = [regex]::Matches($allSmaliText,$pattern).Count
        Add-Report "SPOOF_FINAL_DEX_CALL=$methodName HELPER_COUNT=$helperCount AGGREGATE_COUNT=$aggregateCount"
        if ($helperCount -ne 1 -or $aggregateCount -ne 1) {
            throw "Final DEX is missing exactly one static helper call to $ExpectedExtensionDescriptor->$methodName()V."
        }
    }

    $helperLinesArray = @($helperText -split '\r?\n' | ForEach-Object { $_.Trim() })
    $hookIndex = -1
    $getStreamingIndex = -1
    $storeIndex = -1
    $appliedIndex = -1
    $hookOrderPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($ExpectedExtensionDescriptor) + '->logStreamingDataHook\(\)V'
    $getStreamOrderPattern = 'invoke-static\s+\{[^}]+\}\s*,\s*' + [regex]::Escape($ExpectedExtensionDescriptor) + '->getStreamingData\('
    $appliedOrderPattern = 'invoke-static\s+\{\s*\}\s*,\s*' + [regex]::Escape($ExpectedExtensionDescriptor) + '->logStreamingDataApplied\(\)V'
    for ($i = 0; $i -lt $helperLinesArray.Count; $i++) {
        if ($helperLinesArray[$i] -match $hookOrderPattern) { $hookIndex=$i }
        if ($helperLinesArray[$i] -match $getStreamOrderPattern) { $getStreamingIndex=$i }
        if ($helperLinesArray[$i] -match '^iput-object\s+') { $storeIndex=$i }
        if ($helperLinesArray[$i] -match $appliedOrderPattern) { $appliedIndex=$i }
    }
    Add-Report "SPOOF_HELPER_CALL_ORDER hook=$hookIndex get_stream=$getStreamingIndex field_store=$storeIndex applied=$appliedIndex"
    if ($hookIndex -lt 0 -or $getStreamingIndex -lt 0 -or $storeIndex -lt 0 -or $appliedIndex -lt 0 -or
        -not ($hookIndex -lt $getStreamingIndex -and $getStreamingIndex -lt $storeIndex -and $storeIndex -lt $appliedIndex)) {
        throw 'Spoof helper does not preserve the required entry -> stream fetch -> protobuf field assignment -> applied call order.'
    }
    Add-Report 'SPOOF_STREAMING_DATA_HELPER_CALLS=VERIFIED'
    Add-Report 'APK_DISTRIBUTED_AS_RELEASE=False'

    $apkHash = (Get-FileHash -LiteralPath $probeApk -Algorithm SHA256).Hash.ToLowerInvariant()
    Add-Report "PROBE_APK=$probeApk"
    Add-Report "PROBE_APK_SIZE=$((Get-Item -LiteralPath $probeApk).Length)"
    Add-Report "PROBE_APK_SHA256=$apkHash"
    Add-Report 'SPOOF_STREAMING_DATA_DEX_PROBE_RESULT=PASS'
    Save-Report "SPOOF-DEX-PROBE-$stamp.txt"
} catch {
    Add-Report 'SPOOF_STREAMING_DATA_DEX_PROBE_RESULT=FAILED'
    Add-Report "ERROR=$($_.Exception.Message)"
    if (Test-Path -LiteralPath $OutputRoot -PathType Container) {
        $failurePath = Join-Path $OutputRoot ("SPOOF-DEX-PROBE-FAILED-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".txt")
        [IO.File]::WriteAllLines($failurePath,$script:ReportLines,(New-Object System.Text.UTF8Encoding($false)))
        Write-Host "SPOOF_DEX_PROBE_FAILURE_REPORT=$failurePath"
    }
    throw
}
