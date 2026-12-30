package app.revanced.patches.youtube.video.quality

import app.revanced.patcher.extensions.*
import app.revanced.patcher.firstClassDef
import app.revanced.patcher.immutableClassDef
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.youtube.misc.playservice.is_20_19_or_greater
import app.revanced.patches.youtube.misc.playservice.is_20_20_or_greater
import app.revanced.patches.youtube.video.information.getSetVideoQualityMethod
import app.revanced.patches.youtube.video.information.videoInformationPatch
import app.revanced.patches.youtube.video.information.videoQualityLegacyMethod
import app.revanced.patches.youtube.video.information.videoQualityMethod
import app.revanced.patches.youtube.video.information.videoQualitySetterMethod
import com.android.tools.smali.dexlib2.AccessFlags
import com.android.tools.smali.dexlib2.immutable.ImmutableMethod
import com.android.tools.smali.dexlib2.immutable.ImmutableMethodParameter
import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction
import com.android.tools.smali.dexlib2.mutable.MutableMethodImplementation
import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableMethod.Companion.toMutable

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/VideoInformation;"
private const val VIDEO_QUALITY_INTERFACE_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/VideoInformation\$VideoQualityInterface;"
private const val VIDEO_QUALITY_MENU_INTERFACE_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/VideoInformation\$VideoQualityMenuInterface;"

/**
 * Optional Video-quality-only DEX integration.
 *
 * This must not be part of VideoInformationPatch: player-information users such
 * as Tap to seek do not require the quality interfaces or quality setter hook.
 * Keeping the instrumentation behind RememberVideoQualityPatch prevents an
 * unsupported quality patch from breaking application startup.
 */
val videoQualityInstrumentationPatch = bytecodePatch {
    dependsOn(videoInformationPatch)

    apply {
        val videoQualityClassType : String
        (if (is_20_19_or_greater) videoQualityMethod else videoQualityLegacyMethod).apply {
            videoQualityClassType = immutableClassDef.type

            // Fix bad data used by YouTube.
            val nameRegister = if (is_20_20_or_greater) "p3" else "p2"
            addInstructions(
                0,
                """
                    invoke-static { $nameRegister, p1 }, $EXTENSION_CLASS_DESCRIPTOR->fixVideoQualityResolution(Ljava/lang/String;I)I    
                    move-result p1
                """,
            )

            // Add methods to access obfuscated quality fields.
            classDef.apply {
                // Add interface and helper methods to allow extension code to call obfuscated methods.
                interfaces.add(VIDEO_QUALITY_INTERFACE_DESCRIPTOR)

                methods.add(
                    ImmutableMethod(
                        type,
                        "patch_getQualityName",
                        listOf(),
                        "Ljava/lang/String;",
                        AccessFlags.PUBLIC.value or AccessFlags.FINAL.value,
                        null,
                        null,
                        MutableMethodImplementation(2),
                    ).toMutable().apply {
                        // Only one string field.
                        val qualityNameField = fields.single { field ->
                            field.type == "Ljava/lang/String;"
                        }

                        addInstructions(
                            0,
                            """
                                iget-object v0, p0, $qualityNameField
                                return-object v0
                            """,
                        )
                    },
                )

                methods.add(
                    ImmutableMethod(
                        type,
                        "patch_getResolution",
                        listOf(),
                        "I",
                        AccessFlags.PUBLIC.value or AccessFlags.FINAL.value,
                        null,
                        null,
                        MutableMethodImplementation(2),
                    ).toMutable().apply {
                        val resolutionField = fields.single { field ->
                            field.type == "I"
                        }

                        addInstructions(
                            0,
                            """
                                iget v0, p0, $resolutionField
                                return v0
                            """,
                        )
                    },
                )
            }
        }

        // Detect video quality changes and override the current quality.
        videoQualitySetterMethod.immutableClassDef.getSetVideoQualityMethod().let {
            // This instruction refers to the field with the type that contains the setQuality method.
            val onItemClickListenerClassReference =
                it.getInstruction<ReferenceInstruction>(0).reference
            val setQualityFieldReference =
                it.getInstruction<ReferenceInstruction>(1).fieldReference!!

            firstClassDef(setQualityFieldReference.type).apply {
                // Add interface and helper methods to allow extension code to call obfuscated methods.
                interfaces.add(VIDEO_QUALITY_MENU_INTERFACE_DESCRIPTOR)

                methods.add(
                    ImmutableMethod(
                        type,
                        "patch_setQuality",
                        listOf(
                            ImmutableMethodParameter(VIDEO_QUALITY_INTERFACE_DESCRIPTOR, null, null),
                        ),
                        "V",
                        AccessFlags.PUBLIC.value or AccessFlags.FINAL.value,
                        null,
                        null,
                        MutableMethodImplementation(2),
                    ).toMutable().apply {
                        val setQualityMenuIndexMethod = methods.single { method ->
                            method.parameterTypes.firstOrNull() == videoQualityClassType
                        }

                        addInstructions(
                            0,
                            """
                                check-cast p1, $videoQualityClassType
                                invoke-virtual { p0, p1 }, $setQualityMenuIndexMethod
                                return-void
                            """,
                        )
                    },
                )
            }

            videoQualitySetterMethod.addInstructions(
                0,
                """
                    # Get object instance to invoke setQuality method.
                    iget-object v0, p0, $onItemClickListenerClassReference
                    iget-object v0, v0, $setQualityFieldReference
                    
                    invoke-static { p1, v0, p2 }, $EXTENSION_CLASS_DESCRIPTOR->setVideoQuality([$VIDEO_QUALITY_INTERFACE_DESCRIPTOR${VIDEO_QUALITY_MENU_INTERFACE_DESCRIPTOR}I)I
                    move-result p2
                """,
            )
        }
    }
}
