import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS_ROOT))
import inspect_youtube_feature_fingerprints as audit  # noqa: E402


class FeatureFingerprintAuditTests(unittest.TestCase):
    def test_parse_methods_and_playback_candidate(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            smali = root / "smali" / "com" / "example" / "Player.smali"
            smali.parent.mkdir(parents=True)
            smali.write_text(
                "\n".join([
                    ".class public Lcom/example/Player;",
                    ".super Ljava/lang/Object;",
                    ".method public static makeSpeeds()V",
                    '    const-string v0, "menu_item_playback_speed"',
                    "    new-instance v1, Ljava/text/DecimalFormat;",
                    '    const-string v2, "0.0#"',
                    "    new-array v3, v4, [F",
                    "    return-void",
                    ".end method",
                ]),
                encoding="utf-8",
            )
            methods = list(audit.parse_methods(root))
            self.assertEqual(len(methods), 1)
            self.assertEqual(methods[0].owner, "Lcom/example/Player;")
            points, reasons = audit.score(methods[0], "playback_speed")
            self.assertGreaterEqual(points, 3)
            self.assertIn("speed menu resource", reasons)

    def test_youtube_redirect_candidate_requires_redirect_and_uri_evidence(self):
        method = audit.Method(
            owner="Lexample/ShareLinkHandler;",
            path="smali/example/ShareLinkHandler.smali",
            declaration=".method public final openRedirect(Ljava/lang/String;)Landroid/net/Uri;",
            flags="public final",
            name="openRedirect",
            descriptor="(Ljava/lang/String;)Landroid/net/Uri;",
            lines=[
                ".method public final openRedirect(Ljava/lang/String;)Landroid/net/Uri;",
                '    const-string v0, "https://www.youtube.com/redirect"',
                '    const-string v1, "redir_token"',
                "    invoke-static {p1}, Landroid/net/Uri;->parse(Ljava/lang/String;)Landroid/net/Uri;",
                "    move-result-object v2",
                '    const-string v3, "q"',
                "    invoke-virtual {v2, v3}, Landroid/net/Uri;->getQueryParameter(Ljava/lang/String;)Ljava/lang/String;",
                "    move-result-object v4",
                "    return-object v2",
                ".end method",
            ],
        )
        candidate = audit.url_redirect_candidate(method)
        self.assertIsNotNone(candidate)
        self.assertIn("redirect-related string literal", candidate["evidence"])
        self.assertIn("Uri.getQueryParameter(String)", candidate["evidence"])
        self.assertGreaterEqual(candidate["score"], 12)

    def test_redirect_pattern_owner_and_callsite_inventory(self):
        methods = [
            audit.Method(
                owner="Lbrpx;",
                path="smali/brpx.smali",
                declaration=".method public static isRedirect(Ljava/lang/String;)Z",
                flags="public static",
                name="isRedirect",
                descriptor="(Ljava/lang/String;)Z",
                lines=[
                    ".method public static isRedirect(Ljava/lang/String;)Z",
                    "    sget-object v0, Lbrpx;->c:[Ljava/util/regex/Pattern;",
                    "    return v0",
                    ".end method",
                ],
            ),
            audit.Method(
                owner="Lexample/Share;",
                path="smali/example/Share.smali",
                declaration=".method public share(Ljava/lang/String;)V",
                flags="public",
                name="share",
                descriptor="(Ljava/lang/String;)V",
                lines=[
                    ".method public share(Ljava/lang/String;)V",
                    "    invoke-static {p1}, Lbrpx;->isRedirect(Ljava/lang/String;)Z",
                    "    move-result v0",
                    "    return-void",
                    ".end method",
                ],
            ),
        ]
        owner_methods = [m for m in methods if m.owner == "Lbrpx;"]
        call_sites = [
            (m.owner, m.declaration, line.strip())
            for m in methods
            for line in m.lines
            if "Lbrpx;->" in line
        ]
        self.assertEqual(len(owner_methods), 1)
        self.assertEqual(owner_methods[0].name, "isRedirect")
        self.assertEqual(len(call_sites), 2)
        self.assertEqual(call_sites[1][0], "Lexample/Share;")
        self.assertIn("isRedirect", call_sites[1][2])

    def test_generic_uri_parser_is_not_misclassified_as_redirect(self):
        method = audit.Method(
            owner="Lexample/AccountUriHandler;",
            path="smali/example/AccountUriHandler.smali",
            declaration=".method public final parseAccount(Ljava/lang/String;)Landroid/net/Uri;",
            flags="public final",
            name="parseAccount",
            descriptor="(Ljava/lang/String;)Landroid/net/Uri;",
            lines=[
                ".method public final parseAccount(Ljava/lang/String;)Landroid/net/Uri;",
                "    invoke-static {p1}, Landroid/net/Uri;->parse(Ljava/lang/String;)Landroid/net/Uri;",
                "    move-result-object v0",
                "    return-object v0",
                ".end method",
            ],
        )
        self.assertIsNone(audit.url_redirect_candidate(method))

    def test_seekbar_candidate_requires_multiple_anchors(self):
        method = audit.Method(
            owner="Lcom/example/Seekbar;",
            path="smali/com/example/Seekbar.smali",
            declaration=".method public final onTouchEvent(Landroid/view/MotionEvent;)Z",
            flags="public final",
            name="onTouchEvent",
            descriptor="(Landroid/view/MotionEvent;)Z",
            lines=[
                ".method public final onTouchEvent(Landroid/view/MotionEvent;)Z",
                "    new-instance v0, Landroid/graphics/Point;",
                "    invoke-static {}, Lj$/util/Optional;->empty()Lj$/util/Optional;",
                "    return v0",
                ".end method",
            ],
        )
        points, reasons = audit.score(method, "seekbar")
        self.assertGreaterEqual(points, 3)
        self.assertIn("touch handler", reasons)
        self.assertIn("Point allocation", reasons)

    def test_upstream_speed_array_fingerprint_matcher(self):
        method = audit.Method(
            owner="Lexample/Speeds;",
            path="smali/example/Speeds.smali",
            declaration=".method public static makeSpeeds(Lexample/Config;)[Lexample/Speed;",
            flags="public static",
            name="makeSpeeds",
            descriptor="(Lexample/Config;)[Lexample/Speed;",
            lines=[
                ".method public static makeSpeeds(Lexample/Config;)[Lexample/Speed;",
                "    invoke-interface {p0}, Ljava/util/List;->size()I",
                "    new-instance v0, Ljava/text/DecimalFormat;",
                '    const-string v1, "0.0#"',
                "    const/4 v2, 0x7",
                "    new-array v3, v3, [F",
                "    sput-object v3, Lexample/Speeds;->speeds:[F",
                ".end method",
            ],
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Playback speed / speedArrayGeneratorMethodMatch", labels)

    def test_upstream_speed_limiter_fingerprint_matcher(self):
        method = audit.Method(
            owner="Lexample/Player;",
            path="smali/example/Player.smali",
            declaration=".method public final setRate(FLexample/Context;)V",
            flags="public final",
            name="setRate",
            descriptor="(FLexample/Context;)V",
            lines=[
                ".method public final setRate(FLexample/Context;)V",
                '    const-string v0, "setPlaybackRate"',
                "    const/high16 v1, 0x3e800000",
                "    const/high16 v2, 0x40800000",
                ".end method",
            ],
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Playback speed / speedLimiterMethod", labels)

    def test_litho_converter_buffer_flag_fingerprint(self):
        method = audit.Method(
            owner="Lexample/LithoFlags;",
            path="smali/example/LithoFlags.smali",
            declaration=".method public final upbFlag()Ljava/lang/Object;",
            flags="public final",
            name="upbFlag",
            descriptor="()Ljava/lang/Object;",
            lines=[
                ".method public final upbFlag()Ljava/lang/Object;",
                "    const-wide/32 v0, 0x2b50c53",
                "    return-object v1",
                ".end method",
            ],
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Litho dependency / lithoConverterBufferUpbFeatureFlagMethodMatch", labels)

    def test_litho_color_fingerprint_requires_path_paint_same_owner(self):
        method = audit.Method(
            owner="Lexample/Bar;",
            path="smali/example/Bar.smali",
            declaration=".method protected final onBoundsChange(Landroid/graphics/Rect;)V",
            flags="protected final",
            name="onBoundsChange",
            descriptor="(Landroid/graphics/Rect;)V",
            lines=[
                ".method protected final onBoundsChange(Landroid/graphics/Rect;)V",
                "    iput-object v0, p0, Lexample/Bar;->path:Landroid/graphics/Path;",
                "    iget-object v1, p0, Lexample/Bar;->paint:Landroid/graphics/Paint;",
                "    invoke-virtual {v1, p1}, Landroid/graphics/Paint;->setColor(I)V",
                ".end method",
            ],
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Theme / lithoOnBoundsChangeMethodMatch", labels)

    def test_r_class_resource_symbols_are_indexed(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            rclass = root / "smali" / "com" / "google" / "android" / "youtube" / "R$string.smali"
            rclass.parent.mkdir(parents=True)
            rclass.write_text(
                ".class public final Lcom/google/android/youtube/R$string;\n"
                ".field public static final video_quality_quick_menu_advanced_menu_description:I = 0x7f141006\n",
                encoding="utf-8",
            )
            resources = audit.parse_r_class_resources(root)
            self.assertEqual(resources["string"]["video_quality_quick_menu_advanced_menu_description"], "0x7f141006")

    def test_public_resource_ids_are_indexed(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            values = root / "res" / "values"
            values.mkdir(parents=True)
            (values / "public.xml").write_text(
                '<resources><public type="string" name="menu_item_playback_speed" id="0x7f120001"/></resources>',
                encoding="utf-8",
            )
            resources = audit.parse_public_resources(root)
            self.assertEqual(resources["string"]["menu_item_playback_speed"], "0x7f120001")


    def test_video_length_method_matcher_is_scoped_to_seekbar_parent_class(self):
        parent = audit.Method(
            owner="Lexample/Seekbar;",
            path="smali/example/Seekbar.smali",
            declaration=".method public final createSeekbar()V",
            flags="public final",
            name="createSeekbar",
            descriptor="()V",
            lines=[
                ".method public final createSeekbar()V",
                '    const-string v0, "timed_markers_width"',
                "    return-void",
                ".end method",
            ],
            class_method_count=3,
        )
        matched = audit.Method(
            owner="Lexample/Seekbar;",
            path="smali/example/Seekbar.smali",
            declaration=".method public final updateVideoLength(J)V",
            flags="public final",
            name="updateVideoLength",
            descriptor="(J)V",
            lines=[
                ".method public final updateVideoLength(J)V",
                "    move-result-wide v0",
                "    cmp-long v1, v0, v2",
                "    if-lez v1, :cond_0",
                "    iget-object v3, p0, Lexample/Seekbar;->a:Ljava/lang/Object;",
                "    check-cast v3, Lexample/Length;",
                "    invoke-virtual {v3}, Lexample/Length;->get()J",
                "    move-result-wide v0",
                "    goto :goto_0",
                "    invoke-virtual {v3}, Lexample/Length;->getFallback()J",
                "    move-result-wide v0",
                "    const/4 v1, 0x0",
                "    invoke-virtual {v3, v1}, Lexample/Length;->finish(I)V",
                "    return-void",
                ".end method",
            ],
            class_method_count=3,
        )
        unrelated = audit.Method(
            owner="Lexample/Other;",
            path="smali/example/Other.smali",
            declaration=".method public final unrelated()V",
            flags="public final",
            name="unrelated",
            descriptor="()V",
            lines=matched.lines,
            class_method_count=2,
        )
        report = audit.find_video_length_method_candidates([parent, matched, unrelated])
        self.assertEqual(report["parent_owner_classes"], ["Lexample/Seekbar;"])
        self.assertEqual(report["candidate_count"], 1)
        self.assertEqual(
            report["candidates_same_parent_owner"][0]["declaration"],
            matched.declaration,
        )

    def test_video_id_parent_method_fingerprint(self):
        method = audit.Method(
            owner="Lexample/PlayerResponse;",
            path="smali/example/PlayerResponse.smali",
            declaration=".method public final getResponse(Lexample/Request;)[Lexample/Entry;",
            flags="public final",
            name="getResponse",
            descriptor="(Lexample/Request;)[Lexample/Entry;",
            lines=[
                ".method public final getResponse(Lexample/Request;)[Lexample/Entry;",
                "    const-wide/32 v0, 0x80000",
                "    return-object v1",
                ".end method",
            ],
            class_method_count=16,
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Video ID / videoIdParentMethodMatch", labels)

    def test_video_id_child_method_fingerprint(self):
        method = audit.Method(
            owner="Lexample/PlayerResponse;",
            path="smali/example/PlayerResponse.smali",
            declaration=".method public final storeVideoId(Lexample/Response;)V",
            flags="public final",
            name="storeVideoId",
            descriptor="(Lexample/Response;)V",
            lines=[
                ".method public final storeVideoId(Lexample/Response;)V",
                "    invoke-interface {v0}, Lexample/Response;->videoId()Ljava/lang/String;",
                "    move-result-object v1",
                "    invoke-interface {v2, v3, v1}, Ljava/util/Map;->put(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
                "    move-result-object v0",
                "    return-void",
                ".end method",
            ],
            class_method_count=16,
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Video ID / getVideoIdMethodMatch", labels)

    def test_video_id_target_current_state_method_fingerprint(self):
        method = audit.Method(
            owner="Larca;",
            path="smali_classes2/arca.smali",
            declaration=".method public final j(Laqmi;)V",
            flags="public final",
            name="j",
            descriptor="(Laqmi;)V",
            lines=[
                ".method public final j(Laqmi;)V",
                "    invoke-interface {v0}, Laknl;->M()Ljava/lang/String;",
                "    move-result-object v1",
                "    iput-object v1, p0, Larca;->g:Ljava/lang/String;",
                "    invoke-virtual {p0, v1, p2}, Larca;->q(Ljava/lang/String;Lasdb;)V",
                "    return-void",
                ".end method",
            ],
            class_method_count=26,
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Video ID / getVideoIdMethodMatch 21.39.525 current-ID state", labels)

    def test_video_id_target_background_method_fingerprint(self):
        method = audit.Method(
            owner="Ljmo;",
            path="smali/jmo.smali",
            declaration=".method public final declared-synchronized h(Laqmi;)V",
            flags="public final declared-synchronized",
            name="h",
            descriptor="(Laqmi;)V",
            lines=[
                ".method public final declared-synchronized h(Laqmi;)V",
                "    invoke-interface {p1}, Laknl;->M()Ljava/lang/String;",
                "    move-result-object p1",
                "    iput-object p1, p0, Ljmo;->h:Ljava/lang/String;",
                "    monitor-exit p0",
                "    return-void",
                "    monitor-exit p0",
                "    return-void",
                ".end method",
            ],
            class_method_count=16,
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Video ID / videoIdBackgroundPlayMethodMatch 21.39.525", labels)

    def test_player_parameter_builder_method_fingerprint(self):
        parameters = (
            "Ljava/lang/String;[BLjava/lang/String;Ljava/lang/String;IZI"
            "Lexample/PlayerParameters;Ljava/util/Set;Ljava/lang/String;"
            "Ljava/lang/String;Lexample/PlayerState;ZZZLj$/time/Duration;"
        )
        method = audit.Method(
            owner="Lexample/PlayerResponseBuilder;",
            path="smali/example/PlayerResponseBuilder.smali",
            declaration=".method public final buildPlayerParameters" + parameters + "Lexample/Result;",
            flags="public final",
            name="buildPlayerParameters",
            descriptor="(" + parameters + ")Lexample/Result;",
            lines=[
                ".method public final buildPlayerParameters" + parameters + "Lexample/Result;",
                "    return-object v0",
                ".end method",
            ],
            class_method_count=16,
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Player response / playerParameterBuilderMethod 20.46+", labels)

    def test_video_id_background_play_fingerprint(self):
        method = audit.Method(
            owner="Lexample/PlayerResponse;",
            path="smali/example/PlayerResponse.smali",
            declaration=".method public final declared-synchronized updateBackgroundId(Lexample/Request;)V",
            flags="public final declared-synchronized",
            name="updateBackgroundId",
            descriptor="(Lexample/Request;)V",
            lines=[
                ".method public final declared-synchronized updateBackgroundId(Lexample/Request;)V",
                "    invoke-virtual {v0}, Lexample/Request;->videoId()Ljava/lang/String;",
                "    move-result-object v1",
                "    iput-object v1, p0, Lexample/PlayerResponse;->videoId:Ljava/lang/String;",
                "    monitor-exit v2",
                "    return-void",
                "    monitor-exit v2",
                "    return-void",
                ".end method",
            ],
            class_method_count=16,
        )
        labels = audit.exact_fingerprint_labels(method, {})
        self.assertIn("Video ID / videoIdBackgroundPlayMethodMatch", labels)


    def test_video_length_near_match_reports_exact_injection_register_context(self):
        parent = audit.Method(
            owner="Lexample/Seekbar;",
            path="smali/example/Seekbar.smali",
            declaration=".method public final parent()V",
            flags="public final",
            name="parent",
            descriptor="()V",
            lines=[
                ".method public final parent()V",
                '    const-string v0, "timed_markers_width"',
                "    return-void",
                ".end method",
            ],
        )
        child_lines = [
            ".method public final duration()V",
            "    move-result-wide v0",
            "    cmp-long v1, v0, v2",
            "    if-lez v1, :cond_0",
            "    iget-object v3, p0, Lexample/Seekbar;->a:Ljava/lang/Object;",
            "    check-cast v3, Lexample/Timeline;",
            "    invoke-virtual {v3}, Lexample/Timeline;->a()J",
            "    move-result-wide v0",
            "    goto :goto_0",
            "    invoke-virtual {v3}, Lexample/Timeline;->b()J",
            "    move-result-wide v0",
            "    const/4 v4, 0x1",
            "    invoke-virtual {v3}, Lexample/Timeline;->c()J",
            "    return-void",
            ".end method",
        ]
        child = audit.Method(
            owner="Lexample/Seekbar;",
            path="smali/example/Seekbar.smali",
            declaration=child_lines[0],
            flags="public final",
            name="duration",
            descriptor="()V",
            lines=child_lines,
        )
        report = audit.find_video_length_method_candidates([parent, child])
        candidate = report["near_matches_same_parent_owner"][0]
        self.assertEqual(candidate["matched_opcode_count"], 12)
        self.assertEqual(candidate["injection_register_instruction"], "move-result-wide v0")
        self.assertEqual(len(candidate["matched_contexts"]), 12)
        self.assertTrue(candidate["final_match_instruction_window"])

    def test_video_length_near_match_dependency_definitions_are_resolved(self):
        caller = audit.Method(
            owner="Lexample/Seekbar;",
            path="smali/example/Seekbar.smali",
            declaration=".method protected final gX()V",
            flags="protected final",
            name="gX",
            descriptor="()V",
            lines=[
                ".method protected final gX()V",
                "    invoke-virtual {v0}, Lexample/Base;->hb()J",
                "    move-result-wide v1",
                "    invoke-virtual {v0}, Lexample/Base;->isReady()Z",
                "    move-result v2",
                "    return-void",
                ".end method",
            ],
        )
        long_target = audit.Method(
            owner="Lexample/Base;",
            path="smali/example/Base.smali",
            declaration=".method protected final hb()J",
            flags="protected final",
            name="hb",
            descriptor="()J",
            lines=[
                ".method protected final hb()J",
                "    iget-wide v0, p0, Lexample/Base;->duration:J",
                "    return-wide v0",
                ".end method",
            ],
        )
        bool_target = audit.Method(
            owner="Lexample/Base;",
            path="smali/example/Base.smali",
            declaration=".method public final isReady()Z",
            flags="public final",
            name="isReady",
            descriptor="()Z",
            lines=[
                ".method public final isReady()Z",
                "    const/4 v0, 0x1",
                "    return v0",
                ".end method",
            ],
        )
        report = {
            "near_matches_same_parent_owner": [{
                "owner": caller.owner,
                "declaration": caller.declaration,
            }],
        }
        result = audit.find_video_length_dependency_methods(
            [caller, long_target, bool_target], report, Path("/nonexistent")
        )
        targets = {row["target"]: row for row in result["referenced_method_definitions"]}
        self.assertEqual(targets["Lexample/Base;->hb()J"]["definition_count"], 1)
        self.assertEqual(targets["Lexample/Base;->isReady()Z"]["definition_count"], 1)
        self.assertTrue(any("return-wide v0" in line for line in targets["Lexample/Base;->hb()J"]["definitions"][0]["snippet"]))


    def test_video_length_interface_methods_resolve_to_concrete_implementations(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            implementation_path = root / "smali" / "example" / "TimelineImpl.smali"
            implementation_path.parent.mkdir(parents=True)
            implementation_path.write_text(
                ".class public final Lexample/TimelineImpl;\n"
                ".super Ljava/lang/Object;\n"
                ".implements Lexample/Timeline;\n"
                ".method public final e()J\n"
                "    iget-wide v0, p0, Lexample/TimelineImpl;->end:J\n"
                "    return-wide v0\n"
                ".end method\n",
                encoding="utf-8",
            )
            implementation = audit.Method(
                owner="Lexample/TimelineImpl;",
                path="smali/example/TimelineImpl.smali",
                declaration=".method public final e()J",
                flags="public final",
                name="e",
                descriptor="()J",
                lines=[
                    ".method public final e()J",
                    "    iget-wide v0, p0, Lexample/TimelineImpl;->end:J",
                    "    return-wide v0",
                    ".end method",
                ],
            )
            dependency_report = {
                "referenced_owner_metadata": {
                    "Lexample/Timeline;": {
                        "class_header_and_fields": [
                            ".class public interface abstract Lexample/Timeline;"
                        ]
                    }
                },
                "referenced_method_definitions": [{
                    "target": "Lexample/Base;->duration()J",
                    "definitions": [{
                        "declaration": ".method protected final duration()J",
                        "snippet": [
                            ".method protected final duration()J",
                            "    invoke-interface {v0}, Lexample/Timeline;->e()J",
                            "    move-result-wide v0",
                            "    return-wide v0",
                            ".end method",
                        ],
                    }],
                }],
            }
            result = audit.find_video_length_interface_implementations(
                [implementation], dependency_report, root
            )
            rows = result["referenced_interface_methods"]
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["interface_target"], "Lexample/Timeline;->e()J")
            self.assertEqual(rows[0]["implementer_classes"], ["Lexample/TimelineImpl;"])
            self.assertEqual(rows[0]["implementation_count"], 1)
            self.assertTrue(any("return-wide v0" in line for line in rows[0]["implementations"][0]["snippet"]))


    def test_video_length_context_tracks_long_result_and_larco_field_access(self):
        seekbar = audit.Method(
            owner="Ljol;",
            path="smali/jol.smali",
            declaration=".method protected final gX()V",
            flags="protected final",
            name="gX",
            descriptor="()V",
            lines=[
                ".method protected final gX()V",
                "    invoke-virtual {v0}, Larcm;->m()J",
                "    move-result-wide v4",
                "    add-long/2addr v4, v6",
                "    iget-wide v8, v1, Larco;->a:J",
                "    cmp-long v2, v4, v8",
                "    return-void",
                ".end method",
            ],
        )
        seekbar_long = audit.Method(
            owner="Ljol;",
            path="smali/jol.smali",
            declaration=".method public final b()J",
            flags="public final",
            name="b",
            descriptor="()J",
            lines=[
                ".method public final b()J",
                "    invoke-virtual {v0}, Larcm;->hb()J",
                "    move-result-wide v0",
                "    return-wide v0",
                ".end method",
            ],
        )
        other = audit.Method(
            owner="Lexample/Updater;",
            path="smali/example/Updater.smali",
            declaration=".method public final setTimeline(J)V",
            flags="public final",
            name="setTimeline",
            descriptor="(J)V",
            lines=[
                ".method public final setTimeline(J)V",
                "    iput-wide p1, p0, Larco;->a:J",
                "    return-void",
                ".end method",
            ],
        )
        mutator = audit.Method(
            owner="Larco;",
            path="smali/arco.smali",
            declaration=".method public final m(JJJJ)V",
            flags="public final",
            name="m",
            descriptor="(JJJJ)V",
            lines=[
                ".method public final m(JJJJ)V",
                "    iput-wide p1, p0, Larco;->c:J",
                "    iput-wide p3, p0, Larco;->e:J",
                "    iput-wide p5, p0, Larco;->a:J",
                "    iput-wide p7, p0, Larco;->b:J",
                "    return-void",
                ".end method",
            ],
        )
        mutator_caller = audit.Method(
            owner="Ljno;",
            path="smali/jno.smali",
            declaration=".method public o(JJJJJ)V",
            flags="public",
            name="o",
            descriptor="(JJJJJ)V",
            lines=[
                ".method public o(JJJJJ)V",
                "    invoke-virtual {v0, p1, p3, p5, p7}, Larco;->m(JJJJ)V",
                "    return-void",
                ".end method",
            ],
        )
        report = audit.find_video_length_context_report(
            [seekbar, seekbar_long, other, mutator, mutator_caller], Path("/nonexistent")
        )
        self.assertEqual(report["seekbar_owner_method_count"], 2)
        self.assertEqual(report["seekbar_methods_with_traced_calls"][seekbar.declaration], 1)
        call = report["relevant_call_sites"][0]
        self.assertEqual(call["target"], "Larcm;->m()J")
        self.assertEqual(call["result_instruction"], "move-result-wide v4")
        self.assertEqual(call["result_register"], "v4")
        self.assertIn("add-long/2addr v4, v6", call["result_register_uses"])
        field = next(row for row in report["timeline_field_usage"] if row["owner"] == "Larco;" and row["field"] == "a")
        self.assertEqual(field["read_count"], 1)
        self.assertEqual(field["write_count"], 2)
        self.assertEqual(len(field["samples"]), 3)
        self.assertEqual(len(report["seekbar_long_return_method_definitions"]), 1)
        self.assertEqual(
            report["seekbar_long_return_method_definitions"][0]["declaration"],
            seekbar_long.declaration,
        )
        mutator_rows = {
            row["target"]: row for row in report["timeline_field_mutators"]
        }
        self.assertIn("Larco;->m(JJJJ)V", mutator_rows)
        self.assertEqual(
            len(mutator_rows["Larco;->m(JJJJ)V"]["write_instructions"]), 4
        )
        call_sites = report["timeline_field_mutator_call_sites"]["Larco;->m(JJJJ)V"]
        self.assertEqual(len(call_sites), 1)
        self.assertEqual(call_sites[0]["caller_owner"], "Ljno;")


if __name__ == "__main__":
    unittest.main(verbosity=2)
