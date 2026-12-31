@file:Suppress("SpellCheckingInspection")

package app.revanced.patches.youtube.layout.miniplayer

import app.revanced.patcher.*
import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableMethod.Companion.toMutable
import app.revanced.patcher.ClassDefComposing
import app.revanced.patcher.extensions.addInstruction
import app.revanced.patcher.extensions.addInstructions
import app.revanced.patcher.extensions.getInstruction
import app.revanced.patcher.extensions.methodReference
import app.revanced.patcher.patch.BytecodePatchContext
import app.revanced.patches.shared.misc.mapping.ResourceType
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

// YouTube 21.17+ changed the miniplayer play/pause icon path. Match the
// method which calculates the shadowed drawable pair, then the sibling method
// which applies it through ImageView.setImageDrawable. The removed
// yt_fill_pause_white_36 resource is not present on YouTube 21.29+.
internal val BytecodePatchContext.miniplayerModernSetIconsParentMethodMatch by composingFirstMethod {
    accessFlags(AccessFlags.PUBLIC, AccessFlags.FINAL)
    returnType("Landroid/graphics/drawable/Drawable;")
    instructions(
        ResourceType.DIMEN("shadow_icon_offset_x"),
        ResourceType.DIMEN("shadow_icon_offset_y"),
    )
}

internal val ClassDef.miniplayerModernSetIconsMethodMatch by
    ClassDefComposing.composingFirstMethod {
        returnType("V")
        parameterTypes("Landroid/graphics/drawable/Drawable;", "I")
        instructions(
            method {
                toString() ==
                    "Landroid/widget/ImageView;->setImageDrawable(Landroid/graphics/drawable/Drawable;)V"
            },
        )
    }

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
 * Adds the Morphe-informed Minimal 1 hooks at the end of the official
 * Miniplayer patch. Keeping this in the same patch preserves instruction
 * ordering for the shared miniplayer bounds and icon methods.
 */
internal fun BytecodePatchContext.applyMinimalMiniplayerPatch() {
    // Restore YouTube's hidden legacy controls layout as the actual Minimal 1 bar.
    val legacyControlsMatch = miniplayerLegacyControlsMethodMatch
    legacyControlsMatch.method.apply {
        val index = legacyControlsMatch[-1]
        val register = getInstruction<OneRegisterInstruction>(index).registerA
        addInstruction(
            index + 1,
            "invoke-static { v$register }, $MINIMAL_EXTENSION_CLASS->setLegacyControls(Landroid/view/ViewGroup;)V",
        )
    }

    // YouTube unconditionally sets controls_layout to GONE on 21.39.
    // Restore its visibility only while the Minimal 1 bar is active.
    ClassDef::miniplayerLegacyControlsVisibilityMethodMatch.get(legacyControlsMatch.classDef).let { match ->
        match.method.apply {
            val index = match[1]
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
    repositionMatch.method.findInstructionIndicesReversedOrThrow {
        val reference = methodReference
        opcode == Opcode.INVOKE_STATIC &&
            reference?.parameterTypes == listOf(
                "F",
                "Landroid/graphics/Rect;",
                "Landroid/graphics/Rect;",
            ) &&
            reference.returnType == "V"
    }.forEach { index ->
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

    // Keep the Minimal 1 play/pause icon synchronized with YouTube's
    // content-description state using the modern Drawable setter path.
    val iconParentMatch = miniplayerModernSetIconsParentMethodMatch
    val iconSetterMatch =
        ClassDef::miniplayerModernSetIconsMethodMatch.get(iconParentMatch.classDef)
    iconSetterMatch.method.addInstruction(
        iconSetterMatch[0] + 1,
        "invoke-static { p2 }, $MINIMAL_EXTENSION_CLASS->setPlaybackIcon(I)V",
    )

    println("MINIMAL_1_BOUNDS_HOOKS=APPLIED")
}
