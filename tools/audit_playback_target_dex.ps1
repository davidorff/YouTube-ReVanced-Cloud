param(
    [Parameter(Mandatory = $true)][string]$WorkRoot,
    [Parameter(Mandatory = $true)][string]$JavaPath,
    [Parameter(Mandatory = $true)][string]$ReportPath
)

$ErrorActionPreference = "Stop"
$stockAssetId = 781462510
$stockRepository = "davidorff/youtube-apk-compare"
$expectedStockSize = 204622029L
$expectedStockHash = "6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807"

New-Item -ItemType Directory -Force -Path $WorkRoot | Out-Null
$stockApk = Join-Path $WorkRoot "youtube-21.39.525-original.apk"
$apktoolJar = Join-Path $WorkRoot "apktool_2.11.1.jar"
$decodeRoot = Join-Path $WorkRoot "decoded-stock"

$token = [Environment]::GetEnvironmentVariable("GH_TOKEN")
if ([string]::IsNullOrWhiteSpace($token)) { throw "GH_TOKEN is required to read the pinned APK repository." }
$headers = @{
    Authorization = "Bearer $token"
    Accept = "application/vnd.github+json"
    "X-GitHub-Api-Version" = "2022-11-28"
    "User-Agent" = "ReVanced-Playback-DEX-Audit"
}
$assetUri = "https://api.github.com/repos/$stockRepository/releases/assets/$stockAssetId"
$metadata = Invoke-RestMethod -Uri $assetUri -Headers $headers -Method Get
if ($metadata.id -ne $stockAssetId -or $metadata.state -ne "uploaded" -or
    [long]$metadata.size -ne $expectedStockSize -or $metadata.digest -ne "sha256:$expectedStockHash") {
    throw "Pinned stock APK metadata did not match the expected release asset."
}
$downloadHeaders = @{
    Authorization = "Bearer $token"
    Accept = "application/octet-stream"
    "X-GitHub-Api-Version" = "2022-11-28"
    "User-Agent" = "ReVanced-Playback-DEX-Audit"
}
Invoke-WebRequest -Uri $assetUri -Headers $downloadHeaders -OutFile $stockApk
$actualHash = (Get-FileHash -LiteralPath $stockApk -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualHash -ne $expectedStockHash) { throw "Pinned stock APK SHA-256 mismatch: $actualHash" }
Write-Host "STOCK_APK_SIZE=$((Get-Item -LiteralPath $stockApk).Length)"
Write-Host "STOCK_APK_SHA256=$actualHash"

Invoke-WebRequest -Uri "https://github.com/iBotPeaches/Apktool/releases/download/v2.11.1/apktool_2.11.1.jar" -OutFile $apktoolJar
if ((Get-Item -LiteralPath $apktoolJar).Length -lt 1000000) { throw "Apktool download is unexpectedly small." }

if (Test-Path -LiteralPath $decodeRoot) { Remove-Item -LiteralPath $decodeRoot -Recurse -Force }
$decodeArgs = @("-jar", $apktoolJar, "d", "-f", "-o", $decodeRoot, $stockApk)
& $JavaPath @decodeArgs
if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $decodeRoot -PathType Container)) {
    throw "Apktool could not decode the pinned stock APK."
}

$report = [System.Collections.Generic.List[string]]::new()
$report.Add("PLAYBACK_TARGET_DEX_AUDIT=1")
$report.Add("TARGET=YouTube 21.39.525")
$report.Add("PACKAGE=app.revanced.android.youtube")
$report.Add("STOCK_APK_SHA256=$actualHash")

$smaliFiles = @(Get-ChildItem -LiteralPath $decodeRoot -Filter "*.smali" -File -Recurse)
if ($smaliFiles.Count -eq 0) { throw "No Smali files found in decoded stock APK." }
$report.Add("SMALI_FILE_COUNT=$($smaliFiles.Count)")

$loggedFlagIds = [long[]]@(
    45376413, 45830298, 45659612, 461056499, 45752719,
    45398507, 45735140, 45638960, 45759954, 45665455
)
$flagCalls = [System.Collections.Generic.List[object]]::new()
$descriptorLocations = [System.Collections.Generic.List[string]]::new()
$cronetBuilderLocations = [System.Collections.Generic.List[string]]::new()
$callbackLocations = [System.Collections.Generic.List[string]]::new()
$mediaConstructorLocations = [System.Collections.Generic.List[string]]::new()
$readLocations = [System.Collections.Generic.List[string]]::new()
$statusAwareCallbacks = [System.Collections.Generic.List[string]]::new()
$playbackDescriptorXrefs = [System.Collections.Generic.List[string]]::new()
$mediaSignatureCandidates = [System.Collections.Generic.List[string]]::new()
$builderInstructionCounts = [System.Collections.Generic.List[string]]::new()

foreach ($file in $smaliFiles) {
    $source = [IO.File]::ReadAllText($file.FullName)
    $classMatch = [regex]::Match($source, '(?m)^\s*\.class\s+.*?\s(?<type>L[^\s;]+;)\s*$')
    $classType = if ($classMatch.Success) { $classMatch.Groups["type"].Value } else { "<unknown>" }

    $methodMatches = [regex]::Matches($source, '(?ms)^\s*\.method[^\r\n]*\r?\n.*?^\s*\.end method\s*$')
    foreach ($methodMatch in $methodMatches) {
        $block = $methodMatch.Value
        $header = ($block -split "\r?\n", 2)[0].Trim()
        $headerMatch = [regex]::Match($header, '^\.method\s+(?<flags>.*?)\s+(?<name>[^\s(]+)(?<proto>\(.*)$')
        if (!$headerMatch.Success) { continue }

        $methodName = $headerMatch.Groups["name"].Value
        $proto = $headerMatch.Groups["proto"].Value.Trim()
        $methodLabel = "$classType->$methodName$proto"

        if ($block.Contains("PlaybackStartDescriptor:")) {
            $descriptorLocations.Add($methodLabel)
        }
        if ($block.Contains("Lorg/chromium/net/CronetEngine;->newUrlRequestBuilder")) {
            $cronetBuilderLocations.Add($methodLabel)
        }
        if ($block.Contains("Lorg/chromium/net/UrlRequest;->read(Ljava/nio/ByteBuffer;)V")) {
            $readLocations.Add($methodLabel)
        }
        if ($proto -match 'Landroid/net/Uri;JI\[BLjava/util/Map;JJLjava/lang/String;ILjava/lang/Object;') {
            $mediaConstructorLocations.Add($methodLabel)
        }

        $wideConstants = @{}
        foreach ($line in ($block -split "\r?\n")) {
            if ($line -match '^\s*const-wide(?:/(?:16|32|high16))?\s+(?<reg>[vp]\d+),\s*(?<value>-?0x[0-9a-fA-F]+|-?\d+)') {
                $reg = $Matches["reg"]
                $literalText = $Matches["value"]
                try {
                    if ($literalText -match '^-?0x') {
                        $negative = $literalText.StartsWith("-")
                        $hexText = $literalText.TrimStart("-").Substring(2)
                        $literal = [Convert]::ToInt64($hexText, 16)
                        if ($negative) { $literal = -$literal }
                    } else {
                        $literal = [long]::Parse($literalText, [Globalization.CultureInfo]::InvariantCulture)
                    }
                    $wideConstants[$reg] = $literal
                } catch {
                    # An unrepresentable high16 literal is not a feature-ID candidate.
                }
                continue
            }

            if ($line -match '^\s*move-wide(?:/from16)?\s+(?<dst>[vp]\d+),\s*(?<src>[vp]\d+)') {
                if ($wideConstants.ContainsKey($Matches["src"])) {
                    $wideConstants[$Matches["dst"]] = $wideConstants[$Matches["src"]]
                }
                continue
            }

            if ($line -match '^\s*invoke-virtual(?:/range)?\s+\{(?<regs>[^}]+)\},\s*Lxig;->w\(JZ\)Z') {
                $registerText = $Matches["regs"].Trim()
                $longRegister = $null
                if ($registerText -match '^([vp])(\d+)\s*\.\.\s*[vp]\d+$') {
                    $longRegister = $Matches[1] + ([int]$Matches[2] + 1)
                } else {
                    $registers = @($registerText -split '\s*,\s*')
                    if ($registers.Count -ge 2) { $longRegister = $registers[1].Trim() }
                }

                if ($longRegister -and $wideConstants.ContainsKey($longRegister)) {
                    $flagCalls.Add([pscustomobject]@{
                        Id = [long]$wideConstants[$longRegister]
                        Class = $classType
                        Method = $methodLabel
                        NoArgBoolean = ($proto -eq "()Z")
                        File = $file.Name
                    })
                }
            }
        }

        if ($block -match 'Lorg/chromium/net/UrlRequest\$Callback;|Lorg/chromium/net/UrlRequest\$Exception;|Lorg/chromium/net/UrlResponseInfo;') {
            if ($methodName -match '^(onRedirectReceived|onResponseStarted|onReadCompleted|onSucceeded|onFailed|onCanceled)$') {
                $callbackLocations.Add($methodLabel)
            }
        }
    }

    if ($source -match 'Lorg/chromium/net/UrlRequest\$Callback;') {
        $superLine = [regex]::Match($source, '(?m)^\s*\.super\s+(?<type>L[^\s;]+;)\s*$')
        if ($superLine.Success) {
            $report.Add("URLREQUEST_CALLBACK_REFERENCE class=$classType super=$($superLine.Groups["type"].Value)")
        } else {
            $report.Add("URLREQUEST_CALLBACK_REFERENCE class=$classType")
        }
    }
}

$uniqueFlagCalls = @($flagCalls | Sort-Object Id, Class, Method -Unique)
$noArgBooleanFlags = @($uniqueFlagCalls | Where-Object { $_.NoArgBoolean })
$report.Add("BOOLEAN_FLAG_CALLSITE_COUNT=$($uniqueFlagCalls.Count)")
$report.Add("NO_ARGUMENT_BOOLEAN_FLAG_GETTER_COUNT=$($noArgBooleanFlags.Count)")

foreach ($flagId in $loggedFlagIds) {
    $hits = @($uniqueFlagCalls | Where-Object { $_.Id -eq $flagId })
    if ($hits.Count -eq 0) {
        $report.Add("LOGGED_FLAG_ID_DEX_MATCH id=$flagId result=not_found_as_literal_to_Lxig_w")
    } else {
        foreach ($hit in $hits) {
            $report.Add("LOGGED_FLAG_ID_DEX_MATCH id=$flagId no_arg_boolean=$($hit.NoArgBoolean) method=$($hit.Method)")
            if ($flagId -eq 45665455) {
                $report.Add("PLAYBACK_START_FLAG_CALLSITE id=$flagId class=$($hit.Class) file=$($hit.File) method=$($hit.Method) no_arg_boolean=$($hit.NoArgBoolean)")
            }
        }
    }
}

foreach ($hit in ($noArgBooleanFlags | Sort-Object Id)) {
    $report.Add("NOARG_BOOLEAN_FLAG_GETTER id=$($hit.Id) method=$($hit.Method)")
}
$descriptorLocations | Sort-Object -Unique | ForEach-Object {
    $report.Add("PLAYBACK_START_DESCRIPTOR_STRING_METHOD $_")
}
$cronetBuilderLocations | Sort-Object -Unique | ForEach-Object {
    $report.Add("CRONET_NEW_URL_REQUEST_BUILDER_METHOD $_")
}
$callbackLocations | Sort-Object -Unique | ForEach-Object {
    $report.Add("CRONET_CALLBACK_METHOD $_")
}
$mediaConstructorLocations | Sort-Object -Unique | ForEach-Object {
    $report.Add("MEDIA_DATA_SOURCE_CONSTRUCTOR $_")
}
$readLocations | Sort-Object -Unique | ForEach-Object {
    $report.Add("CRONET_URLREQUEST_READ_METHOD $_")
}
$statusAwareCallbacks | Sort-Object -Unique | ForEach-Object {
    $report.Add("CRONET_STATUS_AWARE_CALLBACK_METHOD $_")
}
$playbackDescriptorXrefs | Sort-Object -Unique | ForEach-Object {
    $report.Add("PLAYBACK_DESCRIPTOR_TO_STRING_XREF $_")
}
$mediaSignatureCandidates | Sort-Object -Unique | ForEach-Object {
    $report.Add("MEDIA_DATA_SOURCE_SIGNATURE_CANDIDATE $_")
}
$builderInstructionCounts | Sort-Object -Unique | ForEach-Object {
    $report.Add("CRONET_BUILDER_INSTRUCTION_COUNT $_")
}

$report.Add("PLAYBACK_START_LEGACY_FLAG_45665455_MATCH_COUNT=$(@($uniqueFlagCalls | Where-Object { $_.Id -eq 45665455 }).Count)")
$report.Add("LOGGED_FLAG_ID_MATCH_COUNT=$(@($uniqueFlagCalls | Where-Object { $loggedFlagIds -contains $_.Id }).Count)")
$report.Add("AUDIT_COMPLETE=True")

$report | Set-Content -LiteralPath $ReportPath -Encoding utf8
Write-Host "PLAYBACK_TARGET_DEX_AUDIT_REPORT=$ReportPath"
Write-Host "PLAYBACK_TARGET_DEX_AUDIT_COMPLETE=True"
