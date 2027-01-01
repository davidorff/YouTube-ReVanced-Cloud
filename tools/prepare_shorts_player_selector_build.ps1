param(
    [Parameter(Mandatory=$true)]
    [string]$BuildScriptPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $BuildScriptPath -PathType Leaf)) {
    throw "Independent package build script not found: $BuildScriptPath"
}

function Replace-ExactlyOnce {
    param([string]$Text,[string]$Old,[string]$New,[string]$Label)
    $count = ([regex]::Matches($Text,[regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label expected exactly one source anchor; found $count." }
    return $Text.Replace($Old,$New)
}

$source = [IO.File]::ReadAllText($BuildScriptPath)

# Repair the pre-existing missing array separator in the Minimal 1 DEX verifier.
# This is required before PowerShell can parse the large build script.
$missingCommaAnchor = @'
    'Landroid/view/View;->addOnLayoutChangeListener(Landroid/view/View$OnLayoutChangeListener;)V'
    'VideoInformation;->setChannelId(Ljava/lang/String;)V',
'@
$fixedCommaAnchor = @'
    'Landroid/view/View;->addOnLayoutChangeListener(Landroid/view/View$OnLayoutChangeListener;)V',
    'VideoInformation;->setChannelId(Ljava/lang/String;)V',
'@
$missingCommaCount = ([regex]::Matches($source,[regex]::Escape($missingCommaAnchor))).Count
$fixedCommaCount = ([regex]::Matches($source,[regex]::Escape($fixedCommaAnchor))).Count
if ($missingCommaCount -eq 5 -and $fixedCommaCount -eq 0) {
    $source = $source.Replace($missingCommaAnchor,$fixedCommaAnchor)
    Write-Host 'MINIMAL_1_VERIFIER_ARRAY_SEPARATOR=REPAIRED_COUNT=5'
} elseif ($missingCommaCount -eq 0 -and $fixedCommaCount -eq 5) {
    Write-Host 'MINIMAL_1_VERIFIER_ARRAY_SEPARATOR=ALREADY_REPAIRED_COUNT=5'
} else {
    throw "Minimal 1 verifier array separators unexpected: missing=$missingCommaCount fixed=$fixedCommaCount; refusing a broad build-script edit."
}
$readyMarkers = @(
    "'Open Shorts in regular player',",
    "FINAL_DEX_SHORTS_PLAYER_TYPE_SELECTOR=VERIFIED",
    "revanced_shorts_player_type_title"
)
$readyCount = @($readyMarkers | Where-Object { $source.Contains($_) }).Count
if ($readyCount -eq $readyMarkers.Count) {
    Write-Host 'SHORTS_PLAYER_SELECTOR_BUILD_SCRIPT=ALREADY_PREPARED'
    exit 0
}
if ($readyCount -ne 0) {
    throw 'Independent package build script contains a partial Shorts selector edit; refusing ambiguous rewrite.'
}

$old = @'
    'Open videos fullscreen',
'@
$new = @'
    'Open videos fullscreen',
    'Open Shorts in regular player',
'@
$source = Replace-ExactlyOnce $source $old $new 'Add Shorts selector to independent patcher probes'

$old = @'
if ($playerPatchName -in @('Spoof app version','Miniplayer','Tap to seek','Disable player popup panels','Video quality','Disable video codecs') -and
'@
$new = @'
if ($playerPatchName -in @('Spoof app version','Miniplayer','Tap to seek','Disable player popup panels','Open Shorts in regular player','Video quality','Disable video codecs') -and
'@
$source = Replace-ExactlyOnce $source $old $new 'Make Shorts selector probe fail-fast'

$old = @'
$requiredUserPlayerPatches = @('Miniplayer','Tap to seek','Disable player popup panels')
'@
$new = @'
$requiredUserPlayerPatches = @('Miniplayer','Tap to seek','Disable player popup panels','Open Shorts in regular player')
'@
$source = Replace-ExactlyOnce $source $old $new 'Require Shorts player selector'

$old = @'
Refusing to build or release an APK without Miniplayer (Default/Minimal 1), standalone Tap to seek, and the required playlist panel suppression patch.
'@
$new = @'
Refusing to build or release an APK without Miniplayer (Default/Minimal 1), standalone Tap to seek, playlist panel suppression, and Shorts player type selection.
'@
$source = Replace-ExactlyOnce $source $old $new 'Update mandatory player patch failure message'

$old = @'
    'revanced_break_reminder_toast'
)
if ($playerPatchNames.Contains('Settings file backup')) {
'@
$new = @'
    'revanced_break_reminder_toast'
)
if ($playerPatchNames.Contains('Open Shorts in regular player')) {
    $expectedFeatureResourceKeys += @(
        'revanced_shorts_player_type_title',
        'revanced_shorts_player_type_shorts',
        'revanced_shorts_player_type_regular_player',
        'revanced_shorts_player_type_regular_player_fullscreen'
    )
}
if ($playerPatchNames.Contains('Settings file backup')) {
'@
$source = Replace-ExactlyOnce $source $old $new 'Add Shorts selector strings to final APK verification'

$verification = @'
# Verify the Shorts player type menu and native routing in the final APK.
if ($playerPatchNames.Contains('Open Shorts in regular player')) {
    $shortsArrayFiles = @(Get-ChildItem -LiteralPath (Join-Path $dexDecodeRoot 'res') -Filter 'arrays.xml' -File -Recurse)
    if ($shortsArrayFiles.Count -eq 0) { throw 'Final Shorts player selector has no decoded arrays.xml resources.' }
    $shortsArrayText = ($shortsArrayFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join [Environment]::NewLine
    foreach ($key in @(
        'revanced_shorts_player_type_entries',
        'revanced_shorts_player_type_entry_values',
        '<item>SHORTS_PLAYER</item>',
        '<item>REGULAR_PLAYER</item>',
        '<item>REGULAR_PLAYER_FULLSCREEN</item>'
    )) {
        if (-not $shortsArrayText.Contains($key)) {
            throw "Final APK is missing Shorts player selection array item: $key"
        }
    }

    $shortsPlayerClasses = @($updateSmaliFiles | Where-Object { $_.Name -eq 'OpenShortsInRegularPlayerPatch.smali' })
    if ($shortsPlayerClasses.Count -ne 1) {
        throw "Expected exactly one OpenShortsInRegularPlayerPatch DEX class; found $($shortsPlayerClasses.Count)."
    }
    $shortsPlayerDexText = [IO.File]::ReadAllText($shortsPlayerClasses[0].FullName)
    $openShortMethodPattern = '(?ms)^\s*\.method public static openShort\(Ljava/lang/String;\)Z\s*(.*?)^\s*\.end method\s*$'
    $openShortMethodMatch = [regex]::Match($shortsPlayerDexText, $openShortMethodPattern)
    if (-not $openShortMethodMatch.Success) {
        throw 'Final Shorts player selector is missing openShort(String)Z.'
    }
    foreach ($marker in @(
        'SHORTS_PLAYER_TYPE',
        'REGULAR_PLAYER',
        'REGULAR_PLAYER_FULLSCREEN',
        'OpenVideosFullscreenHookPatch;->setOpenNextVideoFullscreen(Ljava/lang/Boolean;)V',
        'startActivity(Landroid/content/Intent;)V'
    )) {
        if (-not $openShortMethodMatch.Groups[1].Value.Contains($marker)) {
            throw "Final Shorts player selector DEX is missing required route: $marker"
        }
    }

    $shortsEnumClasses = @($updateSmaliFiles | Where-Object { $_.Name -eq 'OpenShortsInRegularPlayerPatch$ShortsPlayerType.smali' })
    if ($shortsEnumClasses.Count -ne 1) {
        throw "Expected exactly one ShortsPlayerType enum DEX class; found $($shortsEnumClasses.Count)."
    }
    $shortsEnumText = [IO.File]::ReadAllText($shortsEnumClasses[0].FullName)
    foreach ($value in @('SHORTS_PLAYER','REGULAR_PLAYER','REGULAR_PLAYER_FULLSCREEN')) {
        if (-not $shortsEnumText.Contains($value)) {
            throw "Final ShortsPlayerType enum is missing option: $value"
        }
    }

    $mainActivityHook = 'OpenShortsInRegularPlayerPatch;->setMainActivity(Landroid/app/Activity;)V'
    $shortsIntentHook = 'OpenShortsInRegularPlayerPatch;->openShort(Ljava/lang/String;)Z'
    $mainActivityHookCount = ([regex]::Matches($updateSmaliText,[regex]::Escape($mainActivityHook))).Count
    $shortsIntentHookCount = ([regex]::Matches($updateSmaliText,[regex]::Escape($shortsIntentHook))).Count
    if ($mainActivityHookCount -ne 1 -or $shortsIntentHookCount -ne 1) {
        throw "Shorts player selector DEX hook count mismatch: MainActivity=$mainActivityHookCount playbackStart=$shortsIntentHookCount."
    }

    if (-not $updateSmaliText.Contains('SHORTS_PLAYER_TYPE:Lapp/revanced/extension/shared/settings/EnumSetting;')) {
        throw 'Final Shorts player selector setting was not registered in Settings.'
    }
    $settingsClasses = @($updateSmaliFiles | Where-Object { $_.Name -eq 'Settings.smali' -and $_.FullName -match 'app[\\/]revanced[\\/]extension[\\/]youtube[\\/]settings' })
    if ($settingsClasses.Count -ne 1) {
        throw "Expected exactly one YouTube Settings DEX class; found $($settingsClasses.Count)."
    }
    $settingsDexText = [IO.File]::ReadAllText($settingsClasses[0].FullName)
    if (-not $settingsDexText.Contains('OpenShortsInRegularPlayerPatch$ShortsPlayerType;->SHORTS_PLAYER')) {
        throw 'Final Shorts player selector no longer defaults to the native Shorts player.'
    }

    Add-Report 'FINAL_DEX_SHORTS_PLAYER_TYPE_SELECTOR=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_PLAYER_TYPE_CHOICES=SHORTS_PLAYER;REGULAR_PLAYER;REGULAR_PLAYER_FULLSCREEN'
    Add-Report 'FINAL_RESOURCES_SHORTS_PLAYER_TYPE_MENU=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_PLAYER_TYPE_MAIN_ACTIVITY_AND_PLAYBACK_HOOKS=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_PLAYER_TYPE_DEFAULT=SHORTS_PLAYER'
}

'@

$old = @'
# Verify the independent ReVanced break reminder feature in the final APK.
'@
$new = $verification + $old
$source = Replace-ExactlyOnce $source $old $new 'Insert final Shorts player selector verification'

[IO.File]::WriteAllText($BuildScriptPath,$source,(New-Object System.Text.UTF8Encoding($false)))
$verified = [IO.File]::ReadAllText($BuildScriptPath)
foreach ($marker in $readyMarkers) {
    if (-not $verified.Contains($marker)) { throw "Shorts selector build-script verification failed: $marker" }
}
Write-Host 'SHORTS_PLAYER_SELECTOR_BUILD_SCRIPT=PREPARED'
