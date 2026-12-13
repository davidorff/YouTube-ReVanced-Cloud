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
            score, reasons = audit.score_playback(methods[0])
            self.assertGreaterEqual(score, 3)
            self.assertIn("menu_item_playback_speed", reasons)

    def test_seekbar_candidate_requires_multiple_anchors(self):
        method = audit.Method(
            owner="Lcom/example/Seekbar;",
            path="smali/com/example/Seekbar.smali",
            declaration=".method public final onTouchEvent(Landroid/view/MotionEvent;)Z",
            flags="public final",
            name="onTouchEvent",
            descriptor="(Landroid/view/MotionEvent;)Z",
            body=[
                ".method public final onTouchEvent(Landroid/view/MotionEvent;)Z",
                "    new-instance v0, Landroid/graphics/Point;",
                "    invoke-static {}, Lj$/util/Optional;->empty()Lj$/util/Optional;",
                "    return v0",
                ".end method",
            ],
        )
        score, reasons = audit.score_seekbar(method)
        self.assertGreaterEqual(score, 3)
        self.assertIn("touch event method", reasons)
        self.assertIn("Point allocation/reference", reasons)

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


if __name__ == "__main__":
    unittest.main(verbosity=2)
