#!/usr/bin/env python3
"""Verify the YouTube 21.39.525 VideoInformation time hook targets the progress-data constructor."""
from __future__ import annotations

import re
import sys
from pathlib import Path

EXTENSION_CALL = (
    "Lapp/revanced/extension/youtube/patches/VideoInformation;"
    "->setVideoTime(J)V"
)
TIME_CONSTRUCTOR = "<init>(JJJJJJJZLjava/lang/String;)V"


def read_smali_class(root: Path, descriptor: str) -> str:
    matches = []
    for path in root.glob("smali*/**/*.smali"):
        try:
            source = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if re.search(r"(?m)^\.class\b[^\r\n]*\s" + re.escape(descriptor) + r"\s*$", source):
            matches.append((path, source))
    if len(matches) != 1:
        raise RuntimeError(f"Expected exactly one {descriptor} class; found {len(matches)}")
    return matches[0][1]


def method_block(source: str, signature: str, *, owner: str) -> str:
    starts = []
    lines = source.splitlines()
    for index, line in enumerate(lines):
        if line.startswith(".method ") and signature in line:
            starts.append(index)
    if len(starts) != 1:
        raise RuntimeError(f"Expected exactly one {owner} method containing {signature}; found {len(starts)}")
    start = starts[0]
    end = next((i for i in range(start + 1, len(lines)) if lines[i].strip() == ".end method"), None)
    if end is None:
        raise RuntimeError(f"Missing .end method for {owner}->{signature}")
    return "\n".join(lines[start : end + 1])


def main() -> int:
    if len(sys.argv) != 2:
        print("Usage: verify_video_time_hook_target.py <apktool-decoded-root>", file=sys.stderr)
        return 2

    root = Path(sys.argv[1])
    if not root.is_dir():
        print(f"Decoded APK directory does not exist: {root}", file=sys.stderr)
        return 2

    try:
        ascd = read_smali_class(root, "Lascd;")
        bq = method_block(ascd, "bQ()Z", owner="Lascd;")
        if EXTENSION_CALL in bq:
            raise RuntimeError("The invalid setVideoTime hook is still injected into no-argument ascd.bQ()Z")

        progress_data = read_smali_class(root, "Laqmj;")
        constructor = method_block(progress_data, TIME_CONSTRUCTOR, owner="Laqmj;")
        calls = re.findall(
            r"(?m)^\s*invoke-static/range\s+\{\s*p1\s*\.\.\s*p2\s*\},\s*"
            + re.escape(EXTENSION_CALL)
            + r"\s*$",
            constructor,
        )
        if len(calls) != 1:
            raise RuntimeError(
                "Expected exactly one range-safe p1,p2 wide-time hook in "
                f"Laqmj;->{TIME_CONSTRUCTOR}; found {len(calls)}"
            )

        all_calls = sum(
            len(re.findall(re.escape(EXTENSION_CALL), path.read_text(encoding="utf-8", errors="replace")))
            for path in root.glob("smali*/**/*.smali")
        )
        if all_calls != 1:
            raise RuntimeError(f"Expected exactly one setVideoTime(J)V hook in the final DEX; found {all_calls}")

        print("VIDEO_TIME_HOOK_TARGET=Laqmj;->" + TIME_CONSTRUCTOR)
        print("VIDEO_TIME_HOOK_ARGUMENTS=p1,p2")
        print("INVALID_ASCD_BQ_HOOK=ABSENT")
        print("VIDEO_TIME_HOOK_CALL_COUNT=1")
        print("VIDEO_TIME_HOOK_TARGET_VALIDATION=PASS")
        return 0
    except Exception as exc:
        print(f"VIDEO_TIME_HOOK_TARGET_VALIDATION=FAIL: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
