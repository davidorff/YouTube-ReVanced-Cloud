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

# Repair one known missing array separator in the existing Minimal 1 DEX verifier.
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
if ($missingCommaCount -eq 1 -and $fixedCommaCount -eq 0) {
    $source = $source.Replace($missingCommaAnchor,$fixedCommaAnchor)
    Write-Host 'MINIMAL_1_VERIFIER_ARRAY_SEPARATOR=REPAIRED_COUNT=1'
} elseif ($missingCommaCount -eq 0 -and $fixedCommaCount -eq 1) {
    Write-Host 'MINIMAL_1_VERIFIER_ARRAY_SEPARATOR=ALREADY_REPAIRED_COUNT=1'
} else {
    throw "Minimal 1 verifier array separators unexpected: missing=$missingCommaCount fixed=$fixedCommaCount; refusing broad edits."
}

$readyMarkers = @(
    "'Hide Shorts components',",
    "FINAL_DEX_HIDE_SHORTS_COMPONENTS=VERIFIED",
    "revanced_hide_shorts_home_title"
)
$readyCount = @($readyMarkers | Where-Object { $source.Contains($_) }).Count
if ($readyCount -eq $readyMarkers.Count) {
    Write-Host 'HIDE_SHORTS_COMPONENTS_BUILD_SCRIPT=ALREADY_PREPARED'
    exit 0
}
$selectorReadyMarkers = @(
    "    'Open Shorts in regular player',",
    "    'Open videos fullscreen',",
    "FINAL_DEX_SHORTS_PLAYER_TYPE_SELECTOR=VERIFIED",
    "FINAL_DEX_SHORTS_REGULAR_PLAYER_FULLSCREEN_OVERRIDE=VERIFIED",
    'revanced_shorts_player_type'
)
$selectorReadyCount = @($selectorReadyMarkers | Where-Object { $source.Contains($_) }).Count
if ($readyCount -ne 0 -or
    ($source.Contains('Open Shorts in regular player') -and $selectorReadyCount -ne $selectorReadyMarkers.Count)) {
    throw 'Build verifier contains partial Shorts component or Shorts player-selector edits; refusing ambiguous rewrite.'
}

$oldCandidate = @'
    'Hide info cards',
'@
$newCandidate = @'
    'Hide info cards',
    'Hide Shorts components',
'@
$source = Replace-ExactlyOnce $source $oldCandidate $newCandidate 'Add Hide Shorts components to independent patcher candidates'

$oldFailFast = @'
if ($playerPatchName -in @('Spoof app version','Miniplayer','Tap to seek','Disable player popup panels','Video quality','Disable video codecs') -and
'@
$newFailFast = @'
if ($playerPatchName -in @('Spoof app version','Miniplayer','Tap to seek','Disable player popup panels','Hide Shorts components','Video quality','Disable video codecs') -and
'@
$source = Replace-ExactlyOnce $source $oldFailFast $newFailFast 'Make Hide Shorts components probe fail-fast'

$legacyRequired = @'
$requiredUserPlayerPatches = @('Miniplayer','Tap to seek','Disable player popup panels')
'@
$selectorRequired = @'
$requiredUserPlayerPatches = @('Miniplayer','Tap to seek','Disable player popup panels','Open videos fullscreen','Open Shorts in regular player')
'@
$preparedRequired = @'
$requiredUserPlayerPatches = @('Miniplayer','Tap to seek','Disable player popup panels','Open videos fullscreen','Open Shorts in regular player','Hide Shorts components')
'@
$oldRequiredCount = ([regex]::Matches($source,[regex]::Escape($legacyRequired))).Count
$selectorRequiredCount = ([regex]::Matches($source,[regex]::Escape($selectorRequired))).Count
$preparedRequiredCount = ([regex]::Matches($source,[regex]::Escape($preparedRequired))).Count
if ($oldRequiredCount -eq 1 -and $selectorRequiredCount -eq 0 -and $preparedRequiredCount -eq 0) {
    $source = $source.Replace($legacyRequired,$preparedRequired)
    Write-Host 'SHORTS_COMPONENTS_REQUIRED_PLAYER_PATCHES=LEGACY_EXTENDED'
} elseif ($oldRequiredCount -eq 0 -and $selectorRequiredCount -eq 1 -and $preparedRequiredCount -eq 0) {
    $source = $source.Replace($selectorRequired,$preparedRequired)
    Write-Host 'SHORTS_COMPONENTS_REQUIRED_PLAYER_PATCHES=V10007_EXTENDED'
} elseif ($oldRequiredCount -eq 0 -and $selectorRequiredCount -eq 0 -and $preparedRequiredCount -eq 1) {
    Write-Host 'SHORTS_COMPONENTS_REQUIRED_PLAYER_PATCHES=ALREADY_PREPARED'
} else {
    throw "Required player patch list is ambiguous: legacy=$oldRequiredCount selector=$selectorRequiredCount prepared=$preparedRequiredCount"
}

$legacyMessage = @'
Refusing to build or release an APK without Miniplayer (Default/Minimal 1), standalone Tap to seek, and the required playlist panel suppression patch.
'@
$selectorMessage = @'
Refusing to build or release an APK without Miniplayer (Default/Minimal 1), standalone Tap to seek, playlist panel suppression, Open videos fullscreen, and the Shorts regular-player selector.
'@
$preparedMessage = @'
Refusing to build or release an APK without Miniplayer (Default/Minimal 1), standalone Tap to seek, required playlist panel suppression, Open videos fullscreen, Shorts regular-player selector, and full Hide Shorts components.
'@
$legacyMessageCount = ([regex]::Matches($source,[regex]::Escape($legacyMessage))).Count
$selectorMessageCount = ([regex]::Matches($source,[regex]::Escape($selectorMessage))).Count
$preparedMessageCount = ([regex]::Matches($source,[regex]::Escape($preparedMessage))).Count
if ($legacyMessageCount -eq 1 -and $selectorMessageCount -eq 0 -and $preparedMessageCount -eq 0) {
    $source = $source.Replace($legacyMessage,$preparedMessage)
    Write-Host 'SHORTS_COMPONENTS_FAILURE_MESSAGE=LEGACY_EXTENDED'
} elseif ($legacyMessageCount -eq 0 -and $selectorMessageCount -eq 1 -and $preparedMessageCount -eq 0) {
    $source = $source.Replace($selectorMessage,$preparedMessage)
    Write-Host 'SHORTS_COMPONENTS_FAILURE_MESSAGE=V10007_EXTENDED'
} elseif ($legacyMessageCount -eq 0 -and $selectorMessageCount -eq 0 -and $preparedMessageCount -eq 1) {
    Write-Host 'SHORTS_COMPONENTS_FAILURE_MESSAGE=ALREADY_PREPARED'
} else {
    throw "Required player feature failure message is ambiguous: legacy=$legacyMessageCount selector=$selectorMessageCount prepared=$preparedMessageCount"
}

$resourceAnchor = @'
    'revanced_break_reminder_toast'
)
if ($playerPatchNames.Contains('Settings file backup')) {
'@
$resourceReplacement = @'
    'revanced_break_reminder_toast'
)
if ($playerPatchNames.Contains('Hide Shorts components')) {
    $expectedFeatureResourceKeys += @(
        'revanced_shorts_player_screen_title',
        'revanced_shorts_player_screen_summary',
        'revanced_hide_shorts_channel_title',
        'revanced_hide_shorts_channel_summary_on',
        'revanced_hide_shorts_channel_summary_off',
        'revanced_hide_shorts_home_title',
        'revanced_hide_shorts_home_summary_on',
        'revanced_hide_shorts_home_summary_off',
        'revanced_hide_shorts_search_title',
        'revanced_hide_shorts_search_summary_on',
        'revanced_hide_shorts_search_summary_off',
        'revanced_hide_shorts_subscriptions_title',
        'revanced_hide_shorts_subscriptions_summary_on',
        'revanced_hide_shorts_subscriptions_summary_off',
        'revanced_hide_shorts_video_description_title',
        'revanced_hide_shorts_video_description_summary_on',
        'revanced_hide_shorts_video_description_summary_off',
        'revanced_hide_shorts_history_title',
        'revanced_hide_shorts_history_summary_on',
        'revanced_hide_shorts_history_summary_off',
        'revanced_hide_shorts_ai_button_title',
        'revanced_hide_shorts_ai_button_summary_on',
        'revanced_hide_shorts_ai_button_summary_off',
        'revanced_hide_shorts_auto_dubbed_label_title',
        'revanced_hide_shorts_auto_dubbed_label_summary_on',
        'revanced_hide_shorts_auto_dubbed_label_summary_off',
        'revanced_hide_shorts_super_thanks_button_title',
        'revanced_hide_shorts_super_thanks_button_summary_on',
        'revanced_hide_shorts_super_thanks_button_summary_off',
        'revanced_hide_shorts_effect_button_title',
        'revanced_hide_shorts_effect_button_summary_on',
        'revanced_hide_shorts_effect_button_summary_off',
        'revanced_hide_shorts_green_screen_button_title',
        'revanced_hide_shorts_green_screen_button_summary_on',
        'revanced_hide_shorts_green_screen_button_summary_off',
        'revanced_hide_shorts_hashtag_button_title',
        'revanced_hide_shorts_hashtag_button_summary_on',
        'revanced_hide_shorts_hashtag_button_summary_off',
        'revanced_hide_shorts_join_button_title',
        'revanced_hide_shorts_join_button_summary_on',
        'revanced_hide_shorts_join_button_summary_off',
        'revanced_hide_shorts_live_preview_title',
        'revanced_hide_shorts_live_preview_summary_on',
        'revanced_hide_shorts_live_preview_summary_off',
        'revanced_hide_shorts_location_label_title',
        'revanced_hide_shorts_location_label_summary_on',
        'revanced_hide_shorts_location_label_summary_off',
        'revanced_hide_shorts_new_posts_button_title',
        'revanced_hide_shorts_new_posts_button_summary_on',
        'revanced_hide_shorts_new_posts_button_summary_off',
        'revanced_hide_shorts_paused_overlay_buttons_title',
        'revanced_hide_shorts_paused_overlay_buttons_summary_on',
        'revanced_hide_shorts_paused_overlay_buttons_summary_off',
        'revanced_hide_shorts_preview_comment_title',
        'revanced_hide_shorts_preview_comment_summary_on',
        'revanced_hide_shorts_preview_comment_summary_off',
        'revanced_hide_shorts_save_sound_button_title',
        'revanced_hide_shorts_save_sound_button_summary_on',
        'revanced_hide_shorts_save_sound_button_summary_off',
        'revanced_hide_shorts_search_suggestions_title',
        'revanced_hide_shorts_search_suggestions_summary_on',
        'revanced_hide_shorts_search_suggestions_summary_off',
        'revanced_hide_shorts_shop_button_title',
        'revanced_hide_shorts_shop_button_summary_on',
        'revanced_hide_shorts_shop_button_summary_off',
        'revanced_hide_shorts_stickers_title',
        'revanced_hide_shorts_stickers_summary_on',
        'revanced_hide_shorts_stickers_summary_off',
        'revanced_hide_shorts_subscribe_button_title',
        'revanced_hide_shorts_subscribe_button_summary_on',
        'revanced_hide_shorts_subscribe_button_summary_off',
        'revanced_hide_shorts_tagged_products_title',
        'revanced_hide_shorts_tagged_products_summary_on',
        'revanced_hide_shorts_tagged_products_summary_off',
        'revanced_hide_shorts_upcoming_button_title',
        'revanced_hide_shorts_upcoming_button_summary_on',
        'revanced_hide_shorts_upcoming_button_summary_off',
        'revanced_hide_shorts_use_sound_button_title',
        'revanced_hide_shorts_use_sound_button_summary_on',
        'revanced_hide_shorts_use_sound_button_summary_off',
        'revanced_hide_shorts_use_template_button_title',
        'revanced_hide_shorts_use_template_button_summary_on',
        'revanced_hide_shorts_use_template_button_summary_off',
        'revanced_hide_shorts_like_fountain_title',
        'revanced_hide_shorts_like_fountain_summary_on',
        'revanced_hide_shorts_like_fountain_summary_off',
        'revanced_hide_shorts_like_button_title',
        'revanced_hide_shorts_like_button_summary_on',
        'revanced_hide_shorts_like_button_summary_off',
        'revanced_hide_shorts_dislike_button_title',
        'revanced_hide_shorts_dislike_button_summary_on',
        'revanced_hide_shorts_dislike_button_summary_off',
        'revanced_hide_shorts_comments_button_title',
        'revanced_hide_shorts_comments_button_summary_on',
        'revanced_hide_shorts_comments_button_summary_off',
        'revanced_hide_shorts_share_button_title',
        'revanced_hide_shorts_share_button_summary_on',
        'revanced_hide_shorts_share_button_summary_off',
        'revanced_hide_shorts_remix_button_title',
        'revanced_hide_shorts_remix_button_summary_on',
        'revanced_hide_shorts_remix_button_summary_off',
        'revanced_hide_shorts_sound_button_title',
        'revanced_hide_shorts_sound_button_summary_on',
        'revanced_hide_shorts_sound_button_summary_off',
        'revanced_hide_shorts_info_panel_title',
        'revanced_hide_shorts_info_panel_summary_on',
        'revanced_hide_shorts_info_panel_summary_off',
        'revanced_hide_shorts_channel_bar_title',
        'revanced_hide_shorts_channel_bar_summary_on',
        'revanced_hide_shorts_channel_bar_summary_off',
        'revanced_hide_shorts_video_title_title',
        'revanced_hide_shorts_video_title_summary_on',
        'revanced_hide_shorts_video_title_summary_off',
        'revanced_hide_shorts_sound_metadata_label_title',
        'revanced_hide_shorts_sound_metadata_label_summary_on',
        'revanced_hide_shorts_sound_metadata_label_summary_off',
        'revanced_hide_shorts_full_video_link_label_title',
        'revanced_hide_shorts_full_video_link_label_summary_on',
        'revanced_hide_shorts_full_video_link_label_summary_off',
        'revanced_hide_shorts_navigation_bar_title',
        'revanced_hide_shorts_navigation_bar_summary_on',
        'revanced_hide_shorts_navigation_bar_summary_off'
    )
}
if ($playerPatchNames.Contains('Settings file backup')) {
'@
$source = Replace-ExactlyOnce $source $resourceAnchor $resourceReplacement 'Add all Hide Shorts component setting strings to final APK requirements'

$shortsSelectorResourceAnchor = @'
if ($playerPatchNames.Contains('Settings file backup')) {
'@
$shortsSelectorResourceReplacement = @'
$expectedFeatureResourceKeys += @(
    'revanced_shorts_player_type_title',
    'revanced_shorts_player_type_shorts',
    'revanced_shorts_player_type_regular_player',
    'revanced_shorts_player_type_regular_player_fullscreen'
)
if ($playerPatchNames.Contains('Settings file backup')) {
'@
$source = Replace-ExactlyOnce $source $shortsSelectorResourceAnchor $shortsSelectorResourceReplacement 'Require all three Shorts player selector setting labels'

$verification = @'
# Verify the full Hide Shorts components implementation in the final APK.
if ($playerPatchNames.Contains('Hide Shorts components')) {
    $shortsFilterClasses = @(Get-ChildItem -LiteralPath $dexDecodeRoot -Filter 'ShortsFilter.smali' -File -Recurse)
    if ($shortsFilterClasses.Count -ne 1) {
        throw "Expected exactly one ShortsFilter DEX class; found $($shortsFilterClasses.Count)."
    }
    $shortsFilterDexText = [IO.File]::ReadAllText($shortsFilterClasses[0].FullName)
    foreach ($method in @(
        'hideActionButtons(Ljava/lang/StringBuilder;Ljava/util/List;)V',
        'setNavigationBar(Lcom/google/android/libraries/youtube/rendering/ui/pivotbar/PivotBar;)V',
        'hideNavigationBar(Ljava/lang/String;)V',
        'getNavigationBarHeight(I)I'
    )) {
        if (-not $shortsFilterDexText.Contains($method)) {
            throw "Final ShortsFilter DEX is missing required method: $method"
        }
    }

    $shortsHookMarkers = @(
        'ShortsFilter;->hideActionButtons(Ljava/lang/StringBuilder;Ljava/util/List;)V',
        'ShortsFilter;->setNavigationBar(Lcom/google/android/libraries/youtube/rendering/ui/pivotbar/PivotBar;)V',
        'ShortsFilter;->hideNavigationBar(Ljava/lang/String;)V',
        'ShortsFilter;->getNavigationBarHeight(I)I'
    )
    foreach ($marker in $shortsHookMarkers) {
        $count = ([regex]::Matches($updateSmaliText,[regex]::Escape($marker))).Count
        if ($count -ne 1) {
            throw "Expected exactly one final DEX Shorts component hook for '$marker'; found $count."
        }
    }

    $settingsClasses = @($updateSmaliFiles | Where-Object {
        $_.Name -eq 'Settings.smali' -and
        $_.FullName -match 'app[\\/]revanced[\\/]extension[\\/]youtube[\\/]settings'
    })
    if ($settingsClasses.Count -ne 1) {
        throw "Expected exactly one YouTube Settings DEX class for Shorts components; found $($settingsClasses.Count)."
    }
    $shortsSettingsDexText = [IO.File]::ReadAllText($settingsClasses[0].FullName)
    foreach ($field in @(
        'HIDE_SHORTS_AI_BUTTON',
        'HIDE_SHORTS_AUTO_DUBBED_LABEL',
        'HIDE_SHORTS_CHANNEL',
        'HIDE_SHORTS_CHANNEL_BAR',
        'HIDE_SHORTS_COMMENTS_BUTTON',
        'HIDE_SHORTS_DISLIKE_BUTTON',
        'HIDE_SHORTS_FULL_VIDEO_LINK_LABEL',
        'HIDE_SHORTS_EFFECT_BUTTON',
        'HIDE_SHORTS_GREEN_SCREEN_BUTTON',
        'HIDE_SHORTS_NEW_POSTS_BUTTON',
        'HIDE_SHORTS_HASHTAG_BUTTON',
        'HIDE_SHORTS_HISTORY',
        'HIDE_SHORTS_HOME',
        'HIDE_SHORTS_INFO_PANEL',
        'HIDE_SHORTS_JOIN_BUTTON',
        'HIDE_SHORTS_LIKE_BUTTON',
        'HIDE_SHORTS_LIKE_FOUNTAIN',
        'HIDE_SHORTS_LIVE_PREVIEW',
        'HIDE_SHORTS_LOCATION_LABEL',
        'HIDE_SHORTS_NAVIGATION_BAR',
        'HIDE_SHORTS_PAUSED_OVERLAY_BUTTONS',
        'HIDE_SHORTS_PREVIEW_COMMENT',
        'HIDE_SHORTS_REMIX_BUTTON',
        'HIDE_SHORTS_SAVE_SOUND_BUTTON',
        'HIDE_SHORTS_SEARCH',
        'HIDE_SHORTS_SEARCH_SUGGESTIONS',
        'HIDE_SHORTS_SHARE_BUTTON',
        'HIDE_SHORTS_SHOP_BUTTON',
        'HIDE_SHORTS_SOUND_BUTTON',
        'HIDE_SHORTS_SOUND_METADATA_LABEL',
        'HIDE_SHORTS_STICKERS',
        'HIDE_SHORTS_SUBSCRIBE_BUTTON',
        'HIDE_SHORTS_SUBSCRIPTIONS',
        'HIDE_SHORTS_SUPER_THANKS_BUTTON',
        'HIDE_SHORTS_TAGGED_PRODUCTS',
        'HIDE_SHORTS_UPCOMING_BUTTON',
        'HIDE_SHORTS_USE_SOUND_BUTTON',
        'HIDE_SHORTS_USE_TEMPLATE_BUTTON',
        'HIDE_SHORTS_VIDEO_DESCRIPTION',
        'HIDE_SHORTS_VIDEO_TITLE'
    )) {
        $marker = $field + ':Lapp/revanced/extension/shared/settings/BooleanSetting;'
        if (-not $shortsSettingsDexText.Contains($marker)) {
            throw "Final YouTube Settings DEX is missing Shorts component setting: $field"
        }
    }

    Add-Report 'FINAL_DEX_SHORTS_FILTER_CLASS=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_ACTION_BUTTONS_LITHO_HOOK=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_NAVIGATION_PIVOTBAR_HOOK=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_NAVIGATION_RENDER_HOOK=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_BOTTOM_BAR_HEIGHT_HOOK=VERIFIED'
    Add-Report 'FINAL_DEX_SHORTS_INDIVIDUAL_SETTINGS=VERIFIED'
    Add-Report 'FINAL_DEX_HIDE_SHORTS_COMPONENTS=VERIFIED'
}

'@

$source = Replace-ExactlyOnce $source "# Verify the independent ReVanced break reminder feature in the final APK." ($verification + "# Verify the independent ReVanced break reminder feature in the final APK.") 'Insert final Hide Shorts components DEX verification'

[IO.File]::WriteAllText($BuildScriptPath,$source,(New-Object System.Text.UTF8Encoding($false)))
$verified = [IO.File]::ReadAllText($BuildScriptPath)
foreach ($marker in $readyMarkers) {
    if (-not $verified.Contains($marker)) { throw "Hide Shorts components preparation did not pass post-write validation: $marker" }
}
$verifiedSelectorMarkers = @(
    "    'Open Shorts in regular player',",
    "    'Open videos fullscreen',",
    'FINAL_DEX_SHORTS_PLAYER_TYPE_SELECTOR=VERIFIED',
    'FINAL_DEX_SHORTS_REGULAR_PLAYER_FULLSCREEN_OVERRIDE=VERIFIED',
    'revanced_shorts_player_type_title',
    'revanced_shorts_player_type_regular_player_fullscreen'
)
$verifiedSelectorCount = @($verifiedSelectorMarkers | Where-Object { $verified.Contains($_) }).Count
if ($verifiedSelectorCount -ne $verifiedSelectorMarkers.Count) {
    throw 'Shorts player selector DEX/resource verification requirements are incomplete after preparation.'
}
Write-Host 'HIDE_SHORTS_COMPONENTS_BUILD_SCRIPT=PREPARED'
