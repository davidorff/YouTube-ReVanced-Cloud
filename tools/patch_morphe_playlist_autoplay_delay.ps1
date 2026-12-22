param(
    [Parameter(Mandatory = $true)]
    [string]$DecodedApk
)

$ErrorActionPreference = "Stop"
$nl = [string][char]10

if (!(Test-Path -LiteralPath $DecodedApk -PathType Container)) {
    throw "Decoded APK directory does not exist: $DecodedApk"
}

function Read-Utf8Text([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required decoded APK file is missing: $Path"
    }
    return [IO.File]::ReadAllText($Path).Replace(([string][char]13 + [string][char]10), [string][char]10)
}

function Write-Utf8Text([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Replace-ExactlyOnce([string]$Text, [string]$Old, [string]$New, [string]$Description) {
    $first = $Text.IndexOf($Old, [StringComparison]::Ordinal)
    if ($first -lt 0) { throw "Patch anchor not found: $Description" }
    if ($Text.IndexOf($Old, $first + $Old.Length, [StringComparison]::Ordinal) -ge 0) {
        throw "Patch anchor is not unique: $Description"
    }
    return $Text.Substring(0, $first) + $New + $Text.Substring($first + $Old.Length)
}

$settingsPath = Join-Path $DecodedApk "smali_classes14\app\morphe\extension\youtube\settings\Settings.smali"
$settings = Read-Utf8Text $settingsPath

$fieldAnchor = ".field public static final AUTOPLAY_MODE:Lapp/morphe/extension/shared/settings/EnumSetting;"
$fieldReplacement = $fieldAnchor + $nl + ".field public static final PLAYLIST_AUTOPLAY_DELAY:Lapp/morphe/extension/shared/settings/BooleanSetting;"
$settings = Replace-ExactlyOnce $settings $fieldAnchor $fieldReplacement "Settings.PLAYLIST_AUTOPLAY_DELAY field"

$initializerAnchor = @'
    sput-object v11, Lapp/morphe/extension/youtube/settings/Settings;->DISABLE_PLAYLIST_AUTOPLAY:Lapp/morphe/extension/shared/settings/BooleanSetting;

    .line 540
'@
$initializerAnchor = $initializerAnchor.Replace(([string][char]13 + [string][char]10), [string][char]10)

$initializerReplacement = @'
    sput-object v11, Lapp/morphe/extension/youtube/settings/Settings;->DISABLE_PLAYLIST_AUTOPLAY:Lapp/morphe/extension/shared/settings/BooleanSetting;

    new-instance v11, Lapp/morphe/extension/shared/settings/BooleanSetting;

    const-string v12, "morphe_playlist_autoplay_delay"

    invoke-direct {v11, v12, v1}, Lapp/morphe/extension/shared/settings/BooleanSetting;-><init>(Ljava/lang/String;Ljava/lang/Boolean;)V

    sput-object v11, Lapp/morphe/extension/youtube/settings/Settings;->PLAYLIST_AUTOPLAY_DELAY:Lapp/morphe/extension/shared/settings/BooleanSetting;

    .line 540
'@
$initializerReplacement = $initializerReplacement.Replace(([string][char]13 + [string][char]10), [string][char]10)
$settings = Replace-ExactlyOnce $settings $initializerAnchor $initializerReplacement "Settings static initializer registration"
Write-Utf8Text $settingsPath $settings

$preferenceAnchor = '<app.morphe.extension.shared.settings.preference.BooleanSettingPreference android:title="@string/morphe_disable_playlist_autoplay_title" android:key="morphe_disable_playlist_autoplay" android:summary="@string/morphe_disable_playlist_autoplay_summary" />'
$preferenceLine = '                <app.morphe.extension.shared.settings.preference.BooleanSettingPreference android:title="@string/morphe_playlist_autoplay_delay_title" android:key="morphe_playlist_autoplay_delay" android:summary="@string/morphe_playlist_autoplay_delay_summary" />'

foreach ($relativePath in @("res\xml\morphe_prefs.xml", "res\xml\morphe_prefs_icons.xml", "res\xml\morphe_prefs_icons_bold.xml")) {
    $targetPath = Join-Path $DecodedApk $relativePath
    $xml = Read-Utf8Text $targetPath
    $xml = Replace-ExactlyOnce $xml $preferenceAnchor ($preferenceAnchor + $nl + $preferenceLine) $relativePath
    Write-Utf8Text $targetPath $xml
}

$stringsPath = Join-Path $DecodedApk "res\values\strings.xml"
$strings = Read-Utf8Text $stringsPath
$stringAnchor = '<string name="morphe_disable_playlist_autoplay_summary">Prevents playlists from automatically advancing to the next video</string>'
$stringReplacement = $stringAnchor + $nl +
    '    <string name="morphe_playlist_autoplay_delay_title">Delay playlist autoplay by 1 second</string>' + $nl +
    '    <string name="morphe_playlist_autoplay_delay_summary">Wait one second before the next video in a playlist starts. Manual next/previous, suggested videos and Shorts are not delayed.</string>'
$strings = Replace-ExactlyOnce $strings $stringAnchor $stringReplacement "playlist autoplay string resources"
Write-Utf8Text $stringsPath $strings

$callbackTargets = @(
    @{ Path = "smali_classes10\arcr.smali"; Locals = 4 },
    @{ Path = "smali_classes12\ohk.smali"; Locals = 9 },
    @{ Path = "smali_classes12\ohs.smali"; Locals = 1 }
)
foreach ($target in $callbackTargets) {
    $callbackPath = Join-Path $DecodedApk $target.Path
    $source = Read-Utf8Text $callbackPath
    $anchor = ".method public final e(Larbk;)V" + $nl + "    .locals $($target.Locals)" + $nl
    $replacement = $anchor + @'
    
    invoke-static {p0, p1}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->intercept(Ljava/lang/Object;Larbk;)Z

    move-result v0

    if-eqz v0, :morphe_playlist_delay_continue

    return-void

    :morphe_playlist_delay_continue
'@
    $source = Replace-ExactlyOnce $source $anchor $replacement "$($target.Path) navigation callback"
    Write-Utf8Text $callbackPath $source
}

$patchDir = Join-Path $DecodedApk "smali_classes14\app\morphe\extension\youtube\patches"
New-Item -ItemType Directory -Force -Path $patchDir | Out-Null

$delayPatch = @'
.class public final Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;
.super Ljava/lang/Object;
.source "PlaylistAutoplayDelayPatch.java"

.field private static handler:Landroid/os/Handler;
.field private static pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;
.field private static resuming:Z

.method private constructor <init>()V
    .locals 0

    invoke-direct {p0}, Ljava/lang/Object;-><init>()V

    return-void
.end method

.method private static declared-synchronized getHandler()Landroid/os/Handler;
    .locals 2

    sget-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->handler:Landroid/os/Handler;

    if-nez v0, :handler_ready

    invoke-static {}, Landroid/os/Looper;->getMainLooper()Landroid/os/Looper;

    move-result-object v1

    if-eqz v1, :handler_unavailable

    new-instance v0, Landroid/os/Handler;

    invoke-direct {v0, v1}, Landroid/os/Handler;-><init>(Landroid/os/Looper;)V

    sput-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->handler:Landroid/os/Handler;

    :handler_ready
    return-object v0

    :handler_unavailable
    const/4 v0, 0x0

    return-object v0
.end method

.method private static declared-synchronized cancelPending()V
    .locals 2

    sget-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    if-eqz v0, :cancel_done

    invoke-static {}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->getHandler()Landroid/os/Handler;

    move-result-object v1

    if-eqz v1, :cancel_clear

    invoke-virtual {v1, v0}, Landroid/os/Handler;->removeCallbacks(Ljava/lang/Runnable;)V

    :cancel_clear
    const/4 v0, 0x0

    sput-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    :cancel_done
    return-void
.end method

.method public static declared-synchronized intercept(Ljava/lang/Object;Larbk;)Z
    .locals 3

    sget-boolean v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->resuming:Z

    if-nez v0, :intercept_false

    iget-object v0, p1, Larbk;->e:Larbj;

    if-eqz v0, :cancel_non_autoplay

    invoke-virtual {v0}, Ljava/lang/Enum;->name()Ljava/lang/String;

    move-result-object v0

    const-string v1, "AUTOPLAY"

    invoke-virtual {v1, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z

    move-result v0

    if-nez v0, :is_autoplay

    :cancel_non_autoplay
    invoke-static {}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->cancelPending()V

    goto :intercept_false

    :is_autoplay
    sget-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    if-eqz v0, :check_setting

    iget-object v1, v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;->event:Larbk;

    if-ne v1, p1, :replace_pending

    const/4 v0, 0x1

    return v0

    :replace_pending
    invoke-static {}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->cancelPending()V

    :check_setting
    sget-object v0, Lapp/morphe/extension/youtube/settings/Settings;->PLAYLIST_AUTOPLAY_DELAY:Lapp/morphe/extension/shared/settings/BooleanSetting;

    invoke-virtual {v0}, Lapp/morphe/extension/shared/settings/BooleanSetting;->get()Ljava/lang/Boolean;

    move-result-object v0

    invoke-virtual {v0}, Ljava/lang/Boolean;->booleanValue()Z

    move-result v0

    if-eqz v0, :intercept_false

    invoke-static {}, Lapp/morphe/extension/youtube/patches/VideoInformation;->lastPlayerResponseIsShort()Z

    move-result v0

    if-nez v0, :intercept_false

    invoke-static {}, Lapp/morphe/extension/youtube/patches/VideoInformation;->lastVideoIdIsShort()Z

    move-result v0

    if-nez v0, :intercept_false

    invoke-static {}, Lapp/morphe/extension/youtube/patches/VideoInformation;->isShortsPlayerInFront()Z

    move-result v0

    if-nez v0, :intercept_false

    invoke-static {}, Lapp/morphe/extension/youtube/patches/VideoInformation;->getPlaylistId()Ljava/lang/String;

    move-result-object v0

    if-eqz v0, :check_repeat

    invoke-virtual {v0}, Ljava/lang/String;->isEmpty()Z

    move-result v1

    if-nez v1, :check_repeat

    const-string v1, "RD"

    invoke-virtual {v0, v1}, Ljava/lang/String;->startsWith(Ljava/lang/String;)Z

    move-result v1

    if-nez v1, :check_repeat

    goto :eligible_playlist

    :check_repeat
    invoke-static {}, Lapp/morphe/extension/youtube/patches/DisablePlaylistAutoplayPatch;->isRepeatingVideo()Z

    move-result v0

    if-nez v0, :eligible_playlist

    goto :intercept_false

    :eligible_playlist
    invoke-static {}, Lapp/morphe/extension/youtube/patches/LocalQueuePatch;->hasQueuedVideos()Z

    move-result v0

    if-nez v0, :intercept_false

    invoke-static {}, Lapp/morphe/extension/youtube/patches/queue/NativePlaylistQueuePatch;->isQueuePlaying()Z

    move-result v0

    if-nez v0, :intercept_false

    new-instance v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    invoke-direct {v0, p0, p1}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;-><init>(Ljava/lang/Object;Larbk;)V

    sput-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    invoke-static {}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->getHandler()Landroid/os/Handler;

    move-result-object v1

    if-eqz v1, :schedule_failed

    const-wide/16 v2, 0x3e8

    invoke-virtual {v1, v0, v2, v3}, Landroid/os/Handler;->postDelayed(Ljava/lang/Runnable;J)Z

    move-result v1

    if-eqz v1, :schedule_failed

    const/4 v0, 0x1

    return v0

    :schedule_failed
    const/4 v0, 0x0

    sput-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    :intercept_false
    const/4 v0, 0x0

    return v0
.end method

.method public static declared-synchronized beginResume(Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;)Z
    .locals 1

    sget-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    if-ne v0, p0, :resume_not_current

    const/4 v0, 0x0

    sput-object v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->pending:Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;

    const/4 v0, 0x1

    sput-boolean v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->resuming:Z

    return v0

    :resume_not_current
    const/4 v0, 0x0

    return v0
.end method

.method public static declared-synchronized endResume()V
    .locals 1

    const/4 v0, 0x0

    sput-boolean v0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->resuming:Z

    return-void
.end method
'@

$resumePatch = @'
.class public final Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;
.super Ljava/lang/Object;
.implements Ljava/lang/Runnable;

.field public final target:Ljava/lang/Object;
.field public final event:Larbk;

.method public constructor <init>(Ljava/lang/Object;Larbk;)V
    .locals 0

    invoke-direct {p0}, Ljava/lang/Object;-><init>()V

    iput-object p1, p0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;->target:Ljava/lang/Object;

    iput-object p2, p0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;->event:Larbk;

    return-void
.end method

.method public final run()V
    .locals 3

    invoke-static {p0}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->beginResume(Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;)Z

    move-result v0

    if-eqz v0, :resume_done

    iget-object v0, p0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;->target:Ljava/lang/Object;

    iget-object v1, p0, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch$Resume;->event:Larbk;

    :try_start_0
    instance-of v2, v0, Larcr;

    if-eqz v2, :resume_ohk

    check-cast v0, Larcr;

    invoke-virtual {v0, v1}, Larcr;->e(Larbk;)V

    goto :resume_try_end

    :resume_ohk
    instance-of v2, v0, Lohk;

    if-eqz v2, :resume_ohs

    check-cast v0, Lohk;

    invoke-virtual {v0, v1}, Lohk;->e(Larbk;)V

    goto :resume_try_end

    :resume_ohs
    instance-of v2, v0, Lohs;

    if-eqz v2, :resume_try_end

    check-cast v0, Lohs;

    invoke-virtual {v0, v1}, Lohs;->e(Larbk;)V

    :resume_try_end
    :try_end_0
    .catchall {:try_start_0 .. :try_end_0} :resume_catchall

    invoke-static {}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->endResume()V

    :resume_done
    return-void

    :resume_catchall
    move-exception v0

    invoke-static {}, Lapp/morphe/extension/youtube/patches/PlaylistAutoplayDelayPatch;->endResume()V

    throw v0
.end method
'@

Write-Utf8Text (Join-Path $patchDir "PlaylistAutoplayDelayPatch.smali") ($delayPatch.Replace(([string][char]13 + [string][char]10), [string][char]10))
Write-Utf8Text (Join-Path $patchDir 'PlaylistAutoplayDelayPatch$Resume.smali') ($resumePatch.Replace(([string][char]13 + [string][char]10), [string][char]10))

Write-Host "MORPHE_PLAYLIST_AUTOPLAY_PATCH=APPLIED"
Write-Host "MORPHE_PATCH_CALLBACKS=3"
Write-Host "MORPHE_PATCH_SETTINGS=4"
Write-Host "MORPHE_PATCH_ASYNC_DELAY_MS=1000"
