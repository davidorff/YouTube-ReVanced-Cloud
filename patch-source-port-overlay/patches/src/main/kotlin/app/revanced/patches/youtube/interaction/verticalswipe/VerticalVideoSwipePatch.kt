package app.revanced.patches.youtube.interaction.verticalswipe

import app.revanced.patcher.accessFlags
import app.revanced.patcher.definingClass
import app.revanced.patcher.gettingFirstMethodDeclaratively
import app.revanced.patcher.name
import app.revanced.patcher.parameterTypes
import app.revanced.patcher.patch.BytecodePatchContext
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patcher.patch.resourcePatch
import app.revanced.patcher.extensions.addInstructionsWithLabels
import app.revanced.patcher.returnType
import app.revanced.patches.all.misc.packagename.changePackageNamePatch
import app.revanced.patches.all.misc.packagename.setOrGetFallbackPackageName
import app.revanced.patches.all.misc.resources.addResources
import app.revanced.patches.all.misc.resources.addResourcesPatch
import app.revanced.patches.shared.misc.settings.preference.SwitchPreference
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.settings.PreferenceScreen
import app.revanced.patches.youtube.misc.settings.settingsPatch
import app.revanced.patches.youtube.shared.YOUTUBE_MAIN_ACTIVITY_CLASS_TYPE
import app.revanced.util.*
import com.android.tools.smali.dexlib2.AccessFlags

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController;"


private const val STOCK_YOUTUBE_PACKAGE_NAME = "com.google.android.youtube"
private const val INDEPENDENT_YOUTUBE_PACKAGE_NAME = "app.revanced.android.youtube"

/**
 * Keep every app-owned Manifest identity isolated even when the generic official
 * package patch is applied with different option combinations. YouTube declares an
 * app-owned C2D_MESSAGE permission and package-scoped provider authorities. Rename
 * their declarations and references so the independent APK does not claim stock IDs.
 *
 * This intentionally does not enable GmsCore bytecode hooks or alter Google-owned
 * permissions. It isolates only permissions declared by the stock YouTube package.
 */
private val independentAppPermissionIdentityPatch = resourcePatch(
    name = "Update app-owned permission identity",
    description = "Rename app-owned manifest permissions for independent installation.",
) {
    dependsOn(changePackageNamePatch)

    compatibleWith(
        STOCK_YOUTUBE_PACKAGE_NAME(
            "21.39.525",
        ),
    )

    apply {
        val newPackageName = setOrGetFallbackPackageName(INDEPENDENT_YOUTUBE_PACKAGE_NAME)

        document("AndroidManifest.xml").use { document ->
            val appPermissions = mutableSetOf<String>()

            // Collect and rename permissions declared by the original YouTube package.
            document.getElementsByTagName("permission").asSequence().forEach { node ->
                node.attributes.getNamedItem("android:name")?.apply {
                    val originalPermissionName = textContent
                    if (originalPermissionName.startsWith("$STOCK_YOUTUBE_PACKAGE_NAME.")) {
                        appPermissions += originalPermissionName
                        textContent = originalPermissionName.replaceFirst(
                            STOCK_YOUTUBE_PACKAGE_NAME,
                            newPackageName,
                        )
                    }
                }
            }

            // Provider authorities are global Android identifiers. Rename only
            // authorities owned by the stock YouTube package; keep third-party
            // authorities such as androidx.car.app.connection unchanged.
            document.getElementsByTagName("provider").asSequence().forEach { node ->
                node.attributes.getNamedItem("android:authorities")?.apply {
                    textContent = textContent.split(';').joinToString(";") { authority ->
                        if (authority.startsWith("$STOCK_YOUTUBE_PACKAGE_NAME.")) {
                            authority.replaceFirst(STOCK_YOUTUBE_PACKAGE_NAME, newPackageName)
                        } else {
                            authority
                        }
                    }
                }
            }

            // Rewrite permission requests and component permission attributes.
            document.getElementsByTagName("*").asSequence().forEach { node ->
                val permissionAttributeNames = when (node.nodeName) {
                    "uses-permission",
                    "uses-permission-sdk-23",
                    "uses-permission-sdk-m",
                        -> arrayOf("android:name")
                    else -> arrayOf("android:permission", "android:readPermission", "android:writePermission")
                }

                permissionAttributeNames.forEach { attributeName ->
                    node.attributes.getNamedItem(attributeName)?.apply {
                        if (textContent in appPermissions) {
                            textContent = textContent.replaceFirst(
                                STOCK_YOUTUBE_PACKAGE_NAME,
                                newPackageName,
                            )
                        }
                    }
                }
            }
        }
    }
}

private val verticalVideoSwipeResourcePatch = resourcePatch {
    dependsOn(
        settingsPatch,
        addResourcesPatch,
        independentAppPermissionIdentityPatch,
    )

    apply {
        addResources("youtube", "interaction.verticalswipe.verticalVideoSwipeResourcePatch")

        PreferenceScreen.SWIPE_CONTROLS.addPreferences(
            SwitchPreference("revanced_swipe_change_video_vertical"),
        )
    }
}

private val BytecodePatchContext.playerNavigationCallbacksConstructor by gettingFirstMethodDeclaratively {
    name("<init>")
    definingClass("Locf;")
    returnType("V")
}

private val BytecodePatchContext.mainActivityDispatchTouchEventMethod by gettingFirstMethodDeclaratively {
    name("dispatchTouchEvent")
    definingClass(YOUTUBE_MAIN_ACTIVITY_CLASS_TYPE)
    // SwipeControlsPatch makes MainActivity methods non-final so its host
    // superclass can override lifecycle and touch dispatch behavior. The
    // dispatch fingerprint must remain valid after that earlier patch runs.
    accessFlags(AccessFlags.PUBLIC)
    returnType("Z")
    parameterTypes("Landroid/view/MotionEvent;")
}

private val BytecodePatchContext.primesIndependentPackageAllowlistMethod by gettingFirstMethodDeclaratively {
    name("a")
    definingClass("Lzqx;")
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("Z")
    parameterTypes()
}

@Suppress("unused")
val verticalVideoSwipePatch = bytecodePatch(
    name = "Vertical video swipe",
    description = "Adds vertical next/previous navigation to the YouTube watch page.",
) {
    dependsOn(
        sharedExtensionPatch,
        verticalVideoSwipeResourcePatch,
    )

    compatibleWith(
        "com.google.android.youtube"(
            "21.39.525",
        ),
    )

    apply {
        // The stock Primes CrashOnBadPrimesConfiguration package allowlist does
        // not include our independent app ID. When Android reports an Activity
        // destroy before Primes observed its matching Activity-created event,
        // that guard throws and terminates the app. Explicitly recognize only
        // this ReVanced package; leave every original Google package rule intact.
        primesIndependentPackageAllowlistMethod.addInstructionsWithLabels(
            0,
            """
                const-string v0, "app.revanced.android.youtube"
                move-object/from16 v2, p0
                iget-object v1, v2, Lzqx;->a:Ljava/lang/Object;
                invoke-virtual {v0, v1}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
                move-result v0
                if-eqz v0, :revanced_primes_allowlist_continue
                const/4 v0, 0x1
                return v0
                :revanced_primes_allowlist_continue
                nop
            """,
        )

        // Locf(Loby, ...) retains the exact callback list used by the stock
        // next/previous button listeners. Register its Loby argument (p1).
        playerNavigationCallbacksConstructor.addInstructionsWithLabels(
            0,
            """
                invoke-static { p1 }, $EXTENSION_CLASS_DESCRIPTOR->registerNavigationCallbacks(Ljava/lang/Object;)V
            """,
        )

        mainActivityDispatchTouchEventMethod.apply {
            // Do not borrow an original local register for the Boolean result.
            // The controller returns the original MotionEvent when it did not
            // consume the gesture, and null when it did. Replacing p1 with the
            // same event preserves the native path; only the consumed branch
            // writes v0 and immediately returns, so it cannot leak a Boolean
            // type into the original method body.
            addInstructionsWithLabels(
                0,
                """
                    invoke-static { p0, p1 }, $EXTENSION_CLASS_DESCRIPTOR->dispatchTouchEventOrContinue(Landroid/app/Activity;Landroid/view/MotionEvent;)Landroid/view/MotionEvent;
                    move-result-object p1
                    if-nez p1, :revanced_vertical_video_swipe_continue
                    const/4 v0, 0x1
                    return v0
                    :revanced_vertical_video_swipe_continue
                    nop
                """,
            )
        }
    }
}
