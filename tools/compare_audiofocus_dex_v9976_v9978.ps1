[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$workingRoot = Join-Path $env:RUNNER_TEMP 'audiofocus-dex-comparison'
$downloadsRoot = Join-Path $workingRoot 'downloads'
$decodedRoot = Join-Path $workingRoot 'decoded'
New-Item -ItemType Directory -Force -Path $downloadsRoot, $decodedRoot | Out-Null

$apkInputs = @(
    [PSCustomObject]@{
        Label = 'v9976'
        AssetId = 922568502
        SHA256 = '3822e5f3ae7f97a1d1e72aca3969549e8fe6ccc081c03ab3537afc995691fd9b'
    },
    [PSCustomObject]@{
        Label = 'v9978'
        AssetId = 925399373
        SHA256 = 'b36211344c7cfe1d36b1a7f2385f874bb3a901a4828a4794b062080d98dee392'
    }
)

$apktool = Join-Path $workingRoot 'apktool_2.11.1.jar'
$apktoolUri = 'https://github.com/iBotPeaches/Apktool/releases/download/v2.11.1/apktool_2.11.1.jar'
& curl.exe --fail --location --retry 3 --retry-delay 2 --silent --show-error --output $apktool $apktoolUri
if ($LASTEXITCODE -ne 0) { throw 'Could not download official Apktool 2.11.1.' }
if ((Get-Item -LiteralPath $apktool).Length -lt 20000000) { throw 'Downloaded Apktool JAR is unexpectedly small.' }
$apktoolVersion = (& java -jar $apktool --version 2>&1 | ForEach-Object { [string]$_ }) -join ' '
if ($LASTEXITCODE -ne 0 -or $apktoolVersion -notmatch '2\.11\.1') {
    throw "Unexpected Apktool version: $apktoolVersion"
}
Write-Host "APKTOOL_VERSION=$apktoolVersion"

$methods = @{}
$methodPaths = @{}
$reportLines = [System.Collections.Generic.List[string]]::new()
$reportLines.Add('=== AUDIO FOCUS DEX COMPARISON: v9976 vs v9978 ===')
$reportLines.Add('TARGET=classes4.dex / aqhw.onAudioFocusChange(I)V')
$reportLines.Add("APKTOOL=$apktoolVersion")

foreach ($input in $apkInputs) {
    $apk = Join-Path $downloadsRoot "$($input.Label).apk"
    Write-Host "DOWNLOAD_START=$($input.Label)"
    if ([string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN) -or [string]::IsNullOrWhiteSpace($env:GITHUB_REPOSITORY)) {
        throw 'Authenticated GitHub release download requires GITHUB_TOKEN and GITHUB_REPOSITORY.'
    }
    $assetUri = "https://api.github.com/repos/$env:GITHUB_REPOSITORY/releases/assets/$($input.AssetId)"
    & curl.exe --fail --location --retry 3 --retry-delay 2 --silent --show-error `
        --header 'Accept: application/octet-stream' `
        --header "Authorization: Bearer $env:GITHUB_TOKEN" `
        --header 'X-GitHub-Api-Version: 2022-11-28' `
        --output $apk $assetUri
    if ($LASTEXITCODE -ne 0) { throw "Could not download authenticated draft asset $($input.AssetId) for $($input.Label)." }

    $actualHash = (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $input.SHA256) {
        throw "$($input.Label) APK SHA-256 mismatch. Expected $($input.SHA256), got $actualHash"
    }
    $reportLines.Add("$($input.Label)_APK_SHA256=$actualHash")
    $reportLines.Add("$($input.Label)_APK_BYTES=$((Get-Item -LiteralPath $apk).Length)")
    Write-Host "$($input.Label)_APK_HASH=PASS"

    $decoded = Join-Path $decodedRoot $input.Label
    & java -jar $apktool d -f -r $apk -o $decoded
    if ($LASTEXITCODE -ne 0) { throw "Apktool failed to decode $($input.Label) APK." }

    $classFiles = @(Get-ChildItem -LiteralPath $decoded -Filter 'aqhw.smali' -File -Recurse |
        Where-Object { $_.Directory.Name -eq 'smali_classes4' })
    if ($classFiles.Count -ne 1) {
        throw "$($input.Label): expected exactly one aqhw.smali in smali_classes4; found $($classFiles.Count)."
    }

    $classText = [System.IO.File]::ReadAllText($classFiles[0].FullName)
    $methodMatches = [regex]::Matches(
        $classText,
        '(?ms)^\.method\b[^\r\n]*\bonAudioFocusChange\(I\)V[^\r\n]*\r?\n.*?^\.end method'
    )
    if ($methodMatches.Count -ne 1) {
        throw "$($input.Label): expected exactly one aqhw.onAudioFocusChange(I)V method; found $($methodMatches.Count)."
    }

    $methodText = $methodMatches[0].Value.TrimEnd()
    $methods[$input.Label] = $methodText
    $methodPaths[$input.Label] = $classFiles[0].FullName
    $methodHash = [Convert]::ToHexString(
        [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($methodText))
    ).ToLowerInvariant()
    $hasPauseHook = $methodText.Contains('PauseOnAudioInterruptPatch;->overrideAudioFocusChange(I)I')
    $hasMoveResultP1 = $methodText -match '(?m)^\s*move-result(?:-object|-wide)?\s+p1\s*$'

    $reportLines.Add("$($input.Label)_CLASS_PATH=classes4.dex!/aqhw.smali")
    $reportLines.Add("$($input.Label)_METHOD_SHA256=$methodHash")
    $reportLines.Add("$($input.Label)_PAUSE_ON_AUDIO_INTERRUPT_CALL_PRESENT=$hasPauseHook")
    $reportLines.Add("$($input.Label)_MOVE_RESULT_P1_PRESENT=$hasMoveResultP1")
    $reportLines.Add('')
    $reportLines.Add("===== $($input.Label): aqhw.onAudioFocusChange(I)V =====")
    $reportLines.Add($methodText)
    $reportLines.Add('')
    Write-Host "$($input.Label)_METHOD_EXTRACT=PASS"
    Write-Host "$($input.Label)_PAUSE_ON_AUDIO_INTERRUPT_CALL_PRESENT=$hasPauseHook"
}

$referenceLines = @($methods['v9976'] -split '\r?\n')
$comparisonLines = @($methods['v9978'] -split '\r?\n')
$diff = @(Compare-Object -ReferenceObject $referenceLines -DifferenceObject $comparisonLines)
$reportLines.Add('===== METHOD DIFF (v9976 reference / v9978 comparison) =====')
if ($diff.Count -eq 0) {
    $reportLines.Add('METHOD_DIFF=IDENTICAL')
} else {
    foreach ($entry in $diff) {
        $side = if ($entry.SideIndicator -eq '<=') { 'V9976_ONLY' } else { 'V9978_ONLY' }
        $reportLines.Add("$side | $($entry.InputObject)")
    }
}
$reportLines.Add('')
$reportLines.Add('NOTE=Static DEX comparison only; Android ART runtime verification still requires real-device testing.')

$reportPath = Join-Path $env:GITHUB_WORKSPACE 'audiofocus-dex-comparison-v9976-v9978.txt'
[System.IO.File]::WriteAllText(
    $reportPath,
    ($reportLines -join [Environment]::NewLine) + [Environment]::NewLine,
    [System.Text.UTF8Encoding]::new($false)
)
Write-Host 'AUDIOFOCUS_DEX_COMPARISON=PASS'
Write-Host "AUDIOFOCUS_DEX_REPORT=$reportPath"
Write-Host "AUDIOFOCUS_DEX_REPORT_BYTES=$((Get-Item -LiteralPath $reportPath).Length)"
