package app.revanced.patches.youtube.video.information

import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableClassDef
import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableMethod
import app.revanced.com.android.tools.smali.dexlib2.mutable.MutableMethod.Companion.toMutable
import app.revanced.patcher.classDef
import app.revanced.patcher.extensions.*
import app.revanced.patcher.firstClassDef
import app.revanced.patcher.immutableClassDef
import app.revanced.patcher.patch.bytecodePatch
import app.revanced.patches.youtube.misc.extension.sharedExtensionPatch
import app.revanced.patches.youtube.misc.playservice.is_20_19_or_greater
import app.revanced.patches.youtube.misc.playservice.is_20_20_or_greater
import app.revanced.patches.youtube.misc.playservice.is_20_49_or_greater
import app.revanced.patches.youtube.misc.playservice.versionCheckPatch
import app.revanced.patches.youtube.shared.videoQualityChangedMethodMatch
import app.revanced.patches.youtube.video.playerresponse.Hook
import app.revanced.patches.youtube.video.playerresponse.addPlayerResponseMethodHook
import app.revanced.patches.youtube.video.playerresponse.playerResponseMethodHookPatch
import app.revanced.patches.youtube.video.videoid.hookBackgroundPlayVideoId
import app.revanced.patches.youtube.video.videoid.hookPlayerResponseVideoId
import app.revanced.patches.youtube.video.videoid.hookVideoId
import app.revanced.patches.youtube.video.videoid.videoIdPatch
import app.revanced.util.addInstructionsAtControlFlowLabel
import app.revanced.util.addStaticFieldToExtension
import app.revanced.util.indexOfFirstInstructionOrThrow
import app.revanced.patcher.patch.PatchException
import com.android.tools.smali.dexlib2.AccessFlags
import com.android.tools.smali.dexlib2.Opcode
import com.android.tools.smali.dexlib2.builder.MutableMethodImplementation
import com.android.tools.smali.dexlib2.iface.ClassDef
import com.android.tools.smali.dexlib2.iface.Method
import com.android.tools.smali.dexlib2.iface.instruction.FiveRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.OneRegisterInstruction
import com.android.tools.smali.dexlib2.iface.instruction.ReferenceInstruction
import com.android.tools.smali.dexlib2.iface.instruction.TwoRegisterInstruction
import com.android.tools.smali.dexlib2.iface.reference.FieldReference
import com.android.tools.smali.dexlib2.iface.reference.MethodReference
import com.android.tools.smali.dexlib2.immutable.ImmutableMethod
import com.android.tools.smali.dexlib2.immutable.ImmutableMethodImplementation
import com.android.tools.smali.dexlib2.immutable.ImmutableMethodParameter
import com.android.tools.smali.dexlib2.util.MethodUtil

private const val EXTENSION_CLASS_DESCRIPTOR =
    "Lapp/revanced/extension/youtube/patches/VideoInformation;"
private const val EXTENSION_PLAYER_INTERFACE =
    $$"Lapp/revanced/extension/youtube/patches/VideoInformation$PlaybackController;"
private const val EXTENSION_VIDEO_QUALITY_MENU_INTERFACE =
    $$"Lapp/revanced/extension/youtube/patches/VideoInformation$VideoQualityMenuInterface;"
internal const val EXTENSION_VIDEO_QUALITY_INTERFACE =
    $$"Lapp/revanced/extension/youtube/patches/VideoInformation$VideoQualityInterface;"

private lateinit var playerInitMethod: MutableMethod
private var playerInitInsertIndex = -1
private var playerInitInsertRegister = -1

private lateinit var mdxInitMethod: MutableMethod
private var mdxInitInsertIndex = -1
private var mdxInitInsertRegister = -1

private lateinit var timeMethod: MutableMethod
private var timeInitInsertIndex = 2

// Old speed menu, where speeds are entries in a list. Method is also used by the player speed button.
private lateinit var legacySpeedSelectionInsertMethod: MutableMethod
private var legacySpeedSelectionInsertIndex = -1
private var legacySpeedSelectionValueRegister = -1

// New speed menu, with preset buttons and 0.05x fine adjustments buttons.
private lateinit var speedSelectionInsertMethod: MutableMethod
private var speedSelectionInsertIndex = -1
private var speedSelectionValueRegister = -1

// Change playback speed method.
private lateinit var setPlaybackSpeedMethod: MutableMethod
private var setPlaybackSpeedMethodIndex = -1

internal lateinit var playerStatusMethod: MutableMethod

// Used by other patches.
internal lateinit var setPlaybackSpeedContainerClassFieldReference: FieldReference
    private set
internal lateinit var setPlaybackSpeedContainerClassFieldReferenceClassType: ClassDef
    private set
internal lateinit var setPlaybackSpeedClassFieldReference: FieldReference
    private set
internal lateinit var setPlaybackSpeedMethodReference: MethodReference
    private set

val videoInformationPatch = bytecodePatch(
    description = "Hooks YouTube to get information about the current playing video.",
) {
    dependsOn(
        sharedExtensionPatch,
        videoIdPatch,
        playerResponseMethodHookPatch,
        versionCheckPatch,
    )

    apply {
        with(playVideoCheckVideoStreamingDataResponseMethod) {
            playerInitMethod = classDef.methods.first { MethodUtil.isConstructor(it) }

            // Find the location of the first invoke-direct call
            // and extract the register storing the 'this' object reference.
            val initThisIndex = playerInitMethod.indexOfFirstInstructionOrThrow {
                opcode == Opcode.INVOKE_DIRECT && methodReference?.name == "<init>"
            }
            playerInitInsertRegister =
                playerInitMethod.getInstruction<FiveRegisterInstruction>(initThisIndex).registerC
            playerInitInsertIndex = initThisIndex + 1

            // Create extension interface methods.
            addSeekInterfaceMethods(
                playerInitMethod.classDef,
                classDef.getSeekMethod(),
                classDef.getSeekRelativeMethod(),
            )
        }

        with(mdxPlayerDirectorSetVideoStageMethod) {
            mdxInitMethod = classDef.methods.first { MethodUtil.isConstructor(it) }

            val initThisIndex = mdxInitMethod.indexOfFirstInstructionOrThrow {
                opcode == Opcode.INVOKE_DIRECT && methodReference?.name == "<init>"
            }
            mdxInitInsertRegister =
                mdxInitMethod.getInstruction<FiveRegisterInstruction>(initThisIndex).registerC
            mdxInitInsertIndex = initThisIndex + 1

            // Hook the MDX director for use through the extension.
            onCreateHookMDX(EXTENSION_CLASS_DESCRIPTOR, "initializeMDX")

            addSeekInterfaceMethods(
                classDef,
                classDef.getMdxSeekMethod(),
                classDef.getMdxSeekRelativeMethod(),
            )
        }

        with(createVideoPlayerSeekbarMethod) {
            // The 21.39.525 seekbar calculates its full timeline span through Larcm.hb().
            // Resolve that exact long-returning call in the class containing timed_markers_width.
            // Do not use the old 12-opcode fingerprint: its nearest ordered matches have
            // incompatible register types at the upstream injection offset.
            val videoLengthMethodCandidates = classDef.methods.filter { candidate ->
                val instructions = candidate.implementation?.instructions ?: return@filter false
                candidate.returnType == "V" &&
                        candidate.parameterTypes.isEmpty() &&
                        instructions.any { instruction ->
                            val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                            instruction.opcode == Opcode.INVOKE_VIRTUAL &&
                                    reference != null &&
                                    reference.definingClass == "Larcm;" &&
                                    reference.name == "hb" &&
                                    reference.parameterTypes.isEmpty() &&
                                    reference.returnType == "J"
                        }
            }

            if (videoLengthMethodCandidates.size != 1) {
                throw PatchException(
                    "Expected exactly one seekbar method calling Larcm;->hb()J; " +
                            "found ${videoLengthMethodCandidates.size}.",
                )
            }

            val videoLengthMethod = videoLengthMethodCandidates.single()
            val videoLengthImplementation = videoLengthMethod.implementation
                ?: throw PatchException("Seekbar timeline method has no implementation.")

            val videoLengthInstructions = videoLengthImplementation.instructions.toList()
            val videoLengthInvokeIndices = videoLengthInstructions.mapIndexedNotNull { index, instruction ->
                val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
                if (
                    instruction.opcode == Opcode.INVOKE_VIRTUAL &&
                    reference != null &&
                    reference.definingClass == "Larcm;" &&
                    reference.name == "hb" &&
                    reference.parameterTypes.isEmpty() &&
                    reference.returnType == "J"
                ) {
                    index
                } else {
                    null
                }
            }

            if (videoLengthInvokeIndices.size != 1) {
                throw PatchException(
                    "Expected exactly one Larcm;->hb()J call in the seekbar timeline method; " +
                            "found ${videoLengthInvokeIndices.size}.",
                )
            }

            val moveResultIndex = videoLengthInvokeIndices.single() + 1
            val moveResultInstruction = videoLengthInstructions.getOrNull(moveResultIndex)
            if (moveResultInstruction?.opcode != Opcode.MOVE_RESULT_WIDE ||
                moveResultInstruction !is OneRegisterInstruction
            ) {
                throw PatchException(
                    "Larcm;->hb()J in the seekbar timeline method is not immediately followed by move-result-wide.",
                )
            }

            val videoLengthRegister = moveResultInstruction.registerA
            val dummyRegisterForLong = videoLengthRegister + 1
            if (dummyRegisterForLong >= videoLengthImplementation.registerCount) {
                throw PatchException(
                    "Seekbar timeline wide result register pair is outside the method register frame.",
                )
            }

            // Insert after move-result-wide, preserving the following Rect.width()/move-result pair.
            videoLengthMethod.addInstruction(
                moveResultIndex + 1,
                "invoke-static/range {v$videoLengthRegister .. v$dummyRegisterForLong}, " +
                        "$EXTENSION_CLASS_DESCRIPTOR->setVideoLength(J)V",
            )
        }

        playerStatusMethod = playerInitMethod.immutableClassDef.getPlayerStatusMethod()

        /*
         * Inject call for video IDs
         */
        val videoIdMethodDescriptor = "$EXTENSION_CLASS_DESCRIPTOR->setVideoId(Ljava/lang/String;)V"
        hookVideoId(videoIdMethodDescriptor)
        hookBackgroundPlayVideoId(videoIdMethodDescriptor)
        hookPlayerResponseVideoId(
            "$EXTENSION_CLASS_DESCRIPTOR->setPlayerResponseVideoId(Ljava/lang/String;Z)V",
        )
        // Call before any other video ID hooks,
        // so they can use VideoInformation and check if the video ID is for a Short.
        addPlayerResponseMethodHook(
            Hook.ProtoBufferParameterBeforeVideoId(
                "$EXTENSION_CLASS_DESCRIPTOR->" +
                        "newPlayerResponseSignature(Ljava/lang/String;Ljava/lang/String;Z)Ljava/lang/String;",
            ),
        )

        /*
         * Set the video time method
         */
        // The marker method reports progress through a wide-range constructor call.
        // Resolve the called constructor itself, not the marker method or its unrelated
        // zero-argument bQ()Z helper. videoTimeHook expects p1,p2 to be a long value.
        val timeReferenceMethod = playerControllerSetTimeReferenceMethodOrNull
            ?: throw PatchException(
                "Could not find the unique YouTube 21.39.525 media-progress marker method.",
            )
        val timeReferenceImplementation = timeReferenceMethod.implementation
            ?: throw PatchException("The matched media-progress marker method has no implementation.")
        val expectedTimeMethodParameters = listOf(
            "J", "J", "J", "J", "J", "J", "J", "Z", "Ljava/lang/String;",
        )
        val timeReferenceCallIndices = timeReferenceImplementation.instructions.mapIndexedNotNull { index, instruction ->
            val reference = (instruction as? ReferenceInstruction)?.reference as? MethodReference
            if (
                instruction.opcode == Opcode.INVOKE_DIRECT_RANGE &&
                reference != null &&
                reference.definingClass == "Laqmj;" &&
                reference.name == "<init>" &&
                reference.parameterTypes == expectedTimeMethodParameters &&
                reference.returnType == "V"
            ) {
                index
            } else {
                null
            }
        }
        if (timeReferenceCallIndices.size != 1) {
            throw PatchException(
                "Expected exactly one Laqmj.<init>(JJJJJJJZLjava/lang/String;)V progress-data call; " +
                    "found ${timeReferenceCallIndices.size}.",
            )
        }
        val timeReferenceInstruction =
            timeReferenceImplementation.instructions.elementAt(timeReferenceCallIndices.single()) as ReferenceInstruction
        val timeMethodReference = timeReferenceInstruction.reference as MethodReference
        val timeMethodClass = firstClassDef(timeMethodReference.definingClass)
        val timeMethodCandidates = timeMethodClass.methods.filter { candidate ->
            candidate.name == timeMethodReference.name &&
                candidate.parameterTypes == timeMethodReference.parameterTypes &&
                candidate.returnType == timeMethodReference.returnType
        }
        if (timeMethodCandidates.size != 1) {
            throw PatchException(
                "Expected exactly one resolved video-time target method; found ${timeMethodCandidates.size}.",
            )
        }
        timeMethod = timeMethodCandidates.single()
        if (
            timeMethod.parameterTypes.firstOrNull() != "J" ||
            (timeMethod.accessFlags and AccessFlags.STATIC.value) != 0
        ) {
            throw PatchException(
                "Resolved video-time target does not expose its first long parameter as p1,p2.",
            )
        }
        println(
            "VIDEO_INFORMATION_TIME_HOOK_TARGET=${timeMethod.definingClass}->${timeMethod.name}" +
                "(JJJJJJJZLjava/lang/String;)V",
        )

        /*
         * Hook the methods which set the time
         */
        timeMethod.addInstruction(
            timeInitInsertIndex++,
            "invoke-static/range { p1 .. p2 }, $EXTENSION_CLASS_DESCRIPTOR->setVideoTime(J)V",
        )

        // Resolve the audited factory by its full DEX descriptor and class shape.
        // Do not rely on the declarative instructions() matcher here: the stock
        // DEX audit proves the exact method, but the matcher returned null in CLI.
        val playbackSpeedFactoryClass = firstClassDef("Lqjf;")
        val playbackSpeedFactoryCandidates = playbackSpeedFactoryClass.methods.filter {
            it.name == "aW"
        }
        val playbackSpeedFactoryClassMethodCount = playbackSpeedFactoryClass.methods.count()
        val playbackSpeedFactoryHasOnItemClick = playbackSpeedFactoryClass.methods.any {
            it.name == "onItemClick"
        }

        fun playbackSpeedFactoryReturnObjectCount(method: Method) =
            method.implementation?.instructions?.count {
                it.opcode == Opcode.RETURN_OBJECT
            } ?: 0

        val playbackSpeedFactoryCandidatesMatching = playbackSpeedFactoryCandidates.filter { method ->
            method.definingClass == "Lqjf;" &&
                (method.accessFlags and AccessFlags.PUBLIC.value) != 0 &&
                (method.accessFlags and AccessFlags.STATIC.value) != 0 &&
                method.returnType == "Lqjf;" &&
                method.parameterTypes == listOf("Lcf;", "Ljava/lang/String;") &&
                playbackSpeedFactoryReturnObjectCount(method) == 2 &&
                playbackSpeedFactoryClassMethodCount == 8 &&
                playbackSpeedFactoryHasOnItemClick
        }

        if (playbackSpeedFactoryCandidatesMatching.size != 1) {
            val candidateDiagnostics = playbackSpeedFactoryCandidates.joinToString(" | ") { method ->
                "owner=${method.definingClass}, flags=0x${method.accessFlags.toString(16)}, " +
                    "public=${(method.accessFlags and AccessFlags.PUBLIC.value) != 0}, " +
                    "static=${(method.accessFlags and AccessFlags.STATIC.value) != 0}, " +
                    "return=${method.returnType}, parameters=${method.parameterTypes}, " +
                    "returnObjectCount=${playbackSpeedFactoryReturnObjectCount(method)}"
            }.ifEmpty { "<no method named aW in Lqjf;>" }

            throw PatchException(
                "Expected exactly one audited Lqjf.aW(Lcf;Ljava/lang/String;)Lqjf; factory; " +
                    "found ${playbackSpeedFactoryCandidatesMatching.size}. " +
                    "classMethodCount=$playbackSpeedFactoryClassMethodCount, " +
                    "hasOnItemClick=$playbackSpeedFactoryHasOnItemClick. " +
                    "DEX candidate diagnostics: $candidateDiagnostics",
            )
        }

        playbackSpeedFactoryCandidatesMatching.single().apply {
            val playbackSpeedClass = returnType
            val returnObjectIndices = instructions.mapIndexedNotNull { index, instruction ->
                index.takeIf { instruction.opcode == Opcode.RETURN_OBJECT }
            }
            // Both audited factory return paths must be patched: existing fragment and new fragment.
            if (returnObjectIndices.size != 2) {
                throw PatchException(
                    "Expected exactly two Lqjf playback-speed factory return paths, found ${returnObjectIndices.size}.",
                )
            }
            returnObjectIndices.asReversed().forEach { index ->
                val register = getInstruction<OneRegisterInstruction>(index).registerA
                addInstructionsAtControlFlowLabel(
                    index,
                    "sput-object v$register, $EXTENSION_CLASS_DESCRIPTOR->playbackSpeedClass:$playbackSpeedClass",
                )
            }

            val smaliInstructions =
                """
                    if-eqz v0, :ignore
                    invoke-virtual {v0, p0}, $playbackSpeedClass->overridePlaybackSpeed(F)V
                    return-void
                    :ignore
                    nop
                """

            addStaticFieldToExtension(
                EXTENSION_CLASS_DESCRIPTOR,
                "overridePlaybackSpeed",
                "playbackSpeedClass",
                playbackSpeedClass,
                smaliInstructions,
            )
        }


        /*
         * Hook the user playback speed selection.
         */
        onPlaybackSpeedItemClickParentMethod.immutableClassDef.getOnPlaybackSpeedItemClickMethod().apply {
            val speedSelectionValueInstructionIndex = indexOfFirstInstructionOrThrow(Opcode.IGET)

            legacySpeedSelectionInsertMethod = this
            legacySpeedSelectionInsertIndex = speedSelectionValueInstructionIndex + 1
            legacySpeedSelectionValueRegister =
                getInstruction<TwoRegisterInstruction>(speedSelectionValueInstructionIndex).registerA

            setPlaybackSpeedMethodReference = getInstruction<ReferenceInstruction>(
                indexOfFirstInstructionOrThrow(speedSelectionValueInstructionIndex) {
                    val reference = methodReference
                    reference?.parameterTypes?.size == 1 && reference.parameterTypes.first() == "F"
                }
            ).reference as MethodReference

            setPlaybackSpeedContainerClassFieldReference = getInstruction<ReferenceInstruction>(
                indexOfFirstInstructionOrThrow(Opcode.IF_EQZ) - 1
            ).reference as FieldReference

            if (is_20_49_or_greater) {
                // Only one class implements the interface. Patcher currently does not have a
                // 'first' accessor for looking up classes, so do it ourselves to verify
                // we're using the expected class type.
                var fieldReferenceType: ClassDef? = null
                classDefs.forEach { classDef ->
                    if (classDef.interfaces.contains(setPlaybackSpeedContainerClassFieldReference.type)) {
                        if (fieldReferenceType != null) {
                            throw PatchException("Found more than one playback speed interface: $classDef")
                        }
                        fieldReferenceType = classDef
                    }
                }
                setPlaybackSpeedContainerClassFieldReferenceClassType = fieldReferenceType!!
            } else {
                setPlaybackSpeedContainerClassFieldReferenceClassType =
                    classDefs[setPlaybackSpeedContainerClassFieldReference.type]!!
            }

            setPlaybackSpeedClassFieldReference = getInstruction<ReferenceInstruction>(
                indexOfFirstInstructionOrThrow(speedSelectionValueInstructionIndex) {
                    fieldReference?.type?.startsWith("L") == true
                }
            ).reference as FieldReference

            setPlaybackSpeedMethod = firstClassDef(
                setPlaybackSpeedMethodReference.definingClass
            ).methods.first { it.name == setPlaybackSpeedMethodReference.name }
            setPlaybackSpeedMethodIndex = 0

            // Add override playback speed method.
            classDef.methods.add(
                ImmutableMethod(
                    definingClass,
                    "overridePlaybackSpeed",
                    listOf(ImmutableMethodParameter("F", annotations, null)),
                    "V",
                    AccessFlags.PUBLIC.value or AccessFlags.PUBLIC.value,
                    annotations,
                    null,
                    ImmutableMethodImplementation(
                        4,
                        """
                            # Check if the playback speed is not auto (-2.0f)
                            const/4 v0, 0x0
                            cmpg-float v0, v3, v0
                            if-lez v0, :ignore
                            
                            # Get the container class field.
                            iget-object v0, v2, $setPlaybackSpeedContainerClassFieldReference
                            
                            # For some reason, in YouTube 19.44.39 this value is sometimes null.
                            if-eqz v0, :ignore
                            
                            # Required cast for 20.49+
                            check-cast v0, $setPlaybackSpeedContainerClassFieldReferenceClassType

                            # Get the field from its class.
                            iget-object v1, v0, $setPlaybackSpeedClassFieldReference
                            
                            # Invoke setPlaybackSpeed on that class.
                            invoke-virtual { v1, v3 }, $setPlaybackSpeedMethodReference

                            :ignore
                            return-void
                        """.toInstructions(),
                        null,
                        null,
                    ),
                ).toMutable(),
            )
        }

        // Handle new playback speed menu.
        videoQualityChangedMethodMatch.immutableClassDef.playbackSpeedMenuSpeedChangedMethodMatch.let {
            it.method.apply {
                val index = it[0]

                speedSelectionInsertMethod = this
                speedSelectionInsertIndex = index + 1
                speedSelectionValueRegister =
                    getInstruction<TwoRegisterInstruction>(index).registerA
            }
        }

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
                interfaces.add(EXTENSION_VIDEO_QUALITY_INTERFACE)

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
                interfaces.add(EXTENSION_VIDEO_QUALITY_MENU_INTERFACE)

                methods.add(
                    ImmutableMethod(
                        type,
                        "patch_setQuality",
                        listOf(
                            ImmutableMethodParameter(EXTENSION_VIDEO_QUALITY_INTERFACE, null, null),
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
                    
                    invoke-static { p1, v0, p2 }, $EXTENSION_CLASS_DESCRIPTOR->setVideoQuality([$EXTENSION_VIDEO_QUALITY_INTERFACE${EXTENSION_VIDEO_QUALITY_MENU_INTERFACE}I)I
                    move-result p2
                """,
            )
        }

        onCreateHook(EXTENSION_CLASS_DESCRIPTOR, "initialize")
        videoSpeedChangedHook(EXTENSION_CLASS_DESCRIPTOR, "videoSpeedChanged")
        userSelectedPlaybackSpeedHook(EXTENSION_CLASS_DESCRIPTOR, "userSelectedPlaybackSpeed")
    }
}

private fun addSeekInterfaceMethods(
    targetClass: MutableClassDef,
    seekToMethod: Method,
    seekToRelativeMethod: Method
) {
    // Add the interface and methods that extension calls.
    targetClass.interfaces.add(EXTENSION_PLAYER_INTERFACE)

    arrayOf(
        Triple(seekToMethod, "patch_seekTo", true),
        Triple(seekToRelativeMethod, "patch_seekToRelative", false),
    ).forEach { (method, name, returnsBoolean) ->
        // Add interface method.
        // Get enum type for the seek helper method.
        val seekSourceEnumType = method.parameterTypes[1].toString()

        val interfaceImplementation = ImmutableMethod(
            targetClass.type,
            name,
            listOf(ImmutableMethodParameter("J", null, "time")),
            if (returnsBoolean) "Z" else "V",
            AccessFlags.PUBLIC.value or AccessFlags.FINAL.value,
            null,
            null,
            MutableMethodImplementation(4),
        ).toMutable()

        var instructions = """
            # First enum (field a) is SEEK_SOURCE_UNKNOWN.
            sget-object v0, $seekSourceEnumType->a:$seekSourceEnumType
            invoke-virtual { p0, p1, p2, v0 }, $method
        """

        instructions += if (returnsBoolean) {
            """
                move-result p1
                return p1                
            """
        } else {
            "return-void"
        }

        // Insert helper method instructions.
        interfaceImplementation.addInstructions(
            0,
            instructions,
        )

        targetClass.methods.add(interfaceImplementation)
    }
}

private fun MutableMethod.insert(insertIndex: Int, register: String, descriptor: String) =
    addInstruction(insertIndex, "invoke-static { $register }, $descriptor")

private fun MutableMethod.insertTimeHook(insertIndex: Int, descriptor: String) =
    insert(insertIndex, "p1, p2", descriptor)

/**
 * Hook the player controller. Called when a video is opened or the current video is changed.
 *
 * Note: This hook is called very early and is called before the video ID, video time, video length,
 * and many other data fields are set.
 *
 * @param targetMethodClass The descriptor for the class to invoke when the player controller is created.
 * @param targetMethodName The name of the static method to invoke when the player controller is created.
 */
internal fun onCreateHook(targetMethodClass: String, targetMethodName: String) =
    playerInitMethod.insert(
        playerInitInsertIndex++,
        "v$playerInitInsertRegister",
        "$targetMethodClass->$targetMethodName($EXTENSION_PLAYER_INTERFACE)V",
    )

/**
 * Hook the MDX player director. Called when playing videos while casting to a big screen device.
 *
 * @param targetMethodClass The descriptor for the class to invoke when the player controller is created.
 * @param targetMethodName The name of the static method to invoke when the player controller is created.
 */
internal fun onCreateHookMDX(targetMethodClass: String, targetMethodName: String) =
    mdxInitMethod.insert(
        mdxInitInsertIndex++,
        "v$mdxInitInsertRegister",
        "$targetMethodClass->$targetMethodName($EXTENSION_PLAYER_INTERFACE)V",
    )

/**
 * Hook the video time.
 * The hook is usually called once per second.
 *
 * @param targetMethodClass The descriptor for the static method to invoke when the player controller is created.
 * @param targetMethodName The name of the static method to invoke when the player controller is created.
 */
fun videoTimeHook(targetMethodClass: String, targetMethodName: String) = timeMethod.insertTimeHook(
    timeInitInsertIndex++,
    "$targetMethodClass->$targetMethodName(J)V",
)

/**
 * Hook when the video speed is changed for any reason _except when the user manually selects a new speed_.
 */
fun videoSpeedChangedHook(targetMethodClass: String, targetMethodName: String) =
    setPlaybackSpeedMethod.addInstruction(
        setPlaybackSpeedMethodIndex++,
        "invoke-static { p1 }, $targetMethodClass->$targetMethodName(F)V",
    )

/**
 * Hook the video speed selected by the user.
 */
fun userSelectedPlaybackSpeedHook(targetMethodClass: String, targetMethodName: String) {
    legacySpeedSelectionInsertMethod.addInstruction(
        legacySpeedSelectionInsertIndex++,
        "invoke-static { v$legacySpeedSelectionValueRegister }, $targetMethodClass->$targetMethodName(F)V",
    )

    speedSelectionInsertMethod.addInstruction(
        speedSelectionInsertIndex++,
        "invoke-static { v$speedSelectionValueRegister }, $targetMethodClass->$targetMethodName(F)V",
    )
}
