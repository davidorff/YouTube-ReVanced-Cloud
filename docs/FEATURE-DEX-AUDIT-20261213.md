# YouTube 21.39.525 — Feature DEX Fingerprint Audit

The `revanced-21.39.525-feature-dex-audit` workflow inspects the exact pinned stock APK (`versionCode 1561299928`, SHA-256 `6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807`) and publishes a report-only artifact.

It scans four official top-level feature families from `jleider/revanced-patches@5590017e457db37e5eddd69c8f8efc465da87155`:

- `Playback speed`: speed-array generation, `menu_item_playback_speed`, DecimalFormat, speed limiter values and related method candidates.
- `Video quality`: quality menu resource anchors, bottom-sheet fragment markers, format-string anchors and list callbacks.
- `Seekbar`: touch-event methods, Point/Optional allocation patterns, seek gesture feature flags and slide-to-seek markers.
- `Theme`: Litho color callback, Paint/Path field patterns, seekbar resource identifiers and gradient candidates.

The Python extractor uses scoring to rank candidates and emits a JSON plus Markdown report. It does not patch code, widen compatibility lists, or mark any candidate as compatible. A port still requires manual review against the pinned official implementation, target-specific fingerprints/resources, isolated patch application, decoded DEX/resource validation and device regression testing.

Local validation:

```bash
python3 -m py_compile tools/inspect_youtube_feature_fingerprints.py
python3 -m unittest discover -s tools/tests -p 'test_inspect_youtube_feature_fingerprints.py' -v
```

Workflow artifacts are report-only. No stock APK, patched APK, signing key or app data is uploaded.
