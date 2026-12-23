@file:Suppress("SpellCheckingInspection")

package app.revanced.patches.youtube.layout.miniplayer

import app.revanced.patcher.*
import app.revanced.patcher.ClassDefComposing
import app.revanced.patcher.extensions.addInstruction
import app.revanced.patcher.extensions.addInstructions
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.patch.BytecodePatchContext
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.shared.misc.mapping.ResourceType
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.util.*
import com.android.tools.smali.dexlib2.AccessFlags
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.builder.MutableMethodImplementation
import com.android.tools.smali.dexlib2.iface.ClassDef
import com.android.tools.smali.dexlib2.iface.instruction.FiveRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.immutable.ImmutableMethod
import com.android.tools.smali.dexlib2.immutable.ImmutableMethodParameter

private const val MINIMAL_EXTENSION_CLASS =
    "Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch;"
private const val MINIMAL_BOUNDS_INTERFACE =
    "Lapp/revanced/extension/youtube/patches/MinimalMiniplayerPatch\$MiniplayerBoundsController;"

internal val BytecodePatchContext.miniplayerLegacyControlsMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.CONSTRUCTOR)
    returnType("V")
    instructions(
        ResourceType.ID("controls_layout"),
        afterAtMost(5, allOf(Opcode.CHECK_CAST(), type("Landroid/view/ViewGroup;"))),
    )
}

internal val ClassDef.miniplayerLegacyControlsVisibilityMethodMatch by
    ClassDefComposing.composingFirstMethod {
        accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
        returnType("V")
        parameterTypes("L")
        instructions(
            method { toString() == "Landroid/view/ViewGroup;->getLayoutParams()Landroid/view/ViewGroup\$LayoutParams;" },
            afterAtMost(6, 8L()),
            after(method { toString() == "Landroid/view/ViewGroup;->setVisibility(I)V" }),
        )
    }

internal val BytecodePatchContext.miniplayerRectDragFieldsNameMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("Landroid/graphics/Rect;")
    parameterTypes("I", "I")
    opcodes(
        Opcode.IF_GEZ,
        Opcode.IGET_OBJECT,
        Opcode.INVOKE_VIRTUAL,
        Opcode.MOVE_RESULT,
        Opcode.NEG_INT,
        Opcode.GOTO,
        Opcode.IGET,
    )
}

internal val ClassDef.miniplayerHorizontalRepositionMethodMatch by
    ClassDefComposing.composingFirstMethod {
        accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
        returnType("V")
        parameterTypes("Landroid/graphics/Rect;")
        instructions(
            allOf(
                Opcode.IGET(),
                field {
                    definingClass == "Landroid/graphics/Rect;" &&
                        type == "I" &&
                        name == "left"
                },
            ),
        )
    }

internal val ClassDef.miniplayerOffscreenHandlerMethodMatch by
    ClassDefComposing.composingFirstMethod {
        accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
        returnType("V")
        parameterTypes("I", "I", "I", "I")
        instructions(
            allOf(
                Opcode.IGET_OBJECT(),
                field { type == "Landroid/graphics/Rect;" },
            ),
            after(method { toString() == "Landroid/graphics/Rect;->set(IIII)V" }),
        )
    }

/**
 * Restores the old horizontal Minimal 1 bar on top of YouTube's surviving
 * Modern 4 miniplayer. The user-facing type selector is added by Miniplayer.
 */
@Suppress("unused")
val minimalMiniplayerPatch = bytecodePatch(
    name = "Minimal miniplayer",
    description = "Restores the compact horizontal Minimal 1 miniplayer type.",
) {
    dependsOn(
        miniplayerPatch,
        sharedExtensionPatch,
    )

    compatibleWith(
        "com.google.android.youtube"("21.39.525"),
    )

    apply {
        // Make the hidden legacy controls container available to the extension.
        miniplayerLegacyControlsMethodMatch.let { match ->
            match.method.apply {
                val index = match[-1]
                val register = getInstruction<OneRegisterInstruction>(index).registerA
                addInstruction(
                    index + 1,
                    "invoke-static { v$register }, $MINIMAL_EXTENSION_CLASS->setLegacyControls(Landroid/view/ViewGroup;)V",
                )
            }

            val visibilityMatch =
                ClassDef::miniplayerLegacyControlsVisibilityMethodMatch.get(match.classDef)
            visibilityMatch.method.apply {
                val index = visibilityMatch[1]
                val register = getInstruction<OneRegisterInstruction>(index).registerA
                addInstructions(
                    index + 1,
                    """
                        invoke-static { v$register }, $MINIMAL_EXTENSION_CLASS->getLegacyControlsVisibility(I)I
                        move-result v$register
                    """,
                )
            }
        }

        // Expose YouTube's bounds setter through a small stable interface.
        val rectFieldsMatch = miniplayerRectDragFieldsNameMethodMatch
        val repositionMatch =
            ClassDef::miniplayerHorizontalRepositionMethodMatch.get(rectFieldsMatch.classDef)
        repositionMatch.classDef.apply {
            interfaces.add(MINIMAL_BOUNDS_INTERFACE)
            val setBounds = ImmutableMethod(
                type,
                "patch_setBounds",
                listOf(
                    ImmutableMethodParameter(
                        "Landroid/graphics/Rect;",
                        null,
                        "bounds",
                    ),
                ),
                "V",
                AccessFlags.PUBLIC.value or AccessFlags.FINAL.value,
                null,
                null,
                MutableMethodImplementation(2),
            ).toMutable()

            setBounds.addInstructions(
                0,
                """
                    invoke-virtual { p0, p1 }, ${repositionMatch.method}
                    return-void
                """,
            )
            methods.add(setBounds)
        }

        repositionMatch.method.addInstruction(
            0,
            "invoke-static { p0 }, $MINIMAL_EXTENSION_CLASS->setBoundsController($MINIMAL_BOUNDS_INTERFACE)V",
        )

        // Recalculate the bar bounds before YouTube compares or lays out its Rect.
        repositionMatch.method.addInstructionsAtControlFlowLabel(
            repositionMatch[0],
            """
                invoke-static { p1 }, $MINIMAL_EXTENSION_CLASS->getMinimalBarBounds(Landroid/graphics/Rect;)Landroid/graphics/Rect;
                move-result-object p1
            """,
        )

        // Crop the video rectangle to the 16:9 thumbnail at the start of Minimal 1.
        repositionMatch.method.findInstructionIndicesReversedOrThrow(
            methodCall(
                opcode = Opcode.INVOKE_STATIC,
                parameters = listOf(
                    "F",
                    "Landroid/graphics/Rect;",
                    "Landroid/graphics/Rect;",
                ),
                returnType = "V",
            ),
        ).forEach { index ->
            val videoRectRegister = repositionMatch.method
                .getInstruction<FiveRegisterInstruction>(index).registerE
            repositionMatch.method.addInstruction(
                index + 1,
                "invoke-static { v$videoRectRegister }, $MINIMAL_EXTENSION_CLASS->applyVideoRect(Landroid/graphics/Rect;)V",
            )
        }

        // Pass the modified bounds to YouTube's internal off-screen handler.
        val offscreenHandler =
            ClassDef::miniplayerOffscreenHandlerMethodMatch.get(rectFieldsMatch.classDef)
        offscreenHandler.method.addInstructions(
            0,
            """
                invoke-static { p1, p2, p3, p4 }, $MINIMAL_EXTENSION_CLASS->getMiniplayerBounds(IIII)Landroid/graphics/Rect;
                move-result-object v0
                iget p1, v0, Landroid/graphics/Rect;->left:I
                iget p2, v0, Landroid/graphics/Rect;->top:I
                iget p3, v0, Landroid/graphics/Rect;->right:I
                iget p4, v0, Landroid/graphics/Rect;->bottom:I
            """,
        )

        // Keep the custom play/pause icon synchronized with YouTube's state.
        miniplayerSetIconsMethod.addInstruction(
            miniplayerSetIconsMethod.instructionMatches.first().index + 1,
            "invoke-static { p2 }, $MINIMAL_EXTENSION_CLASS->setPlaybackIcon(I)V",
        )
    }
}
