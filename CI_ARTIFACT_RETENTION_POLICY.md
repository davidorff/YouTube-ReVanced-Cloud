# GitHub Actions Artifact Retention Policy

This policy applies to every build and validation workflow in this repository.

## Storage rules

1. Test-only build outputs use GitHub Actions Artifacts for **1 day by default**. A specific test that genuinely needs a longer handoff may use 2 or 3 days; never exceed 3 days.
2. Final, validated distribution files belong in **GitHub Releases**. Use a draft Release when human review is required, then publish it after approval.
3. Do not upload intermediate build directories, dependency caches, downloaded toolchains, temporary source trees, duplicate ZIPs, raw logs, debug dumps, APK/RVP intermediates, or files already included in a Release.
4. An Artifact should contain only the minimum files needed for the stated test or handoff. Prefer one small package/report bundle per run. Do not encode files as Base64 in Actions logs to bypass Artifact quota.
5. Before uploading a new test build, remove superseded Artifacts for the same project/version when the old build is no longer needed. Never delete GitHub Release assets as part of Artifact cleanup.
6. A daily repository cleanup workflow deletes any remaining Actions Artifact older than 3 days. Workflow-level `retention-days` must still be set to 1 (or at most 3); the janitor is a safety net, not a replacement for the setting.

## Required workflow configuration

- Grant only `actions: write` to workflows that delete Artifacts.
- Set `retention-days: 1` on normal test uploads. Use 2 or 3 only with a documented reason.
- Upload only the explicitly staged files; never use broad workspace or output-directory globs.
- Keep final binaries and source packages in Releases, not long-lived Actions Artifacts.
- Keep compiler outputs, build logs, SDK/tool archives, downloaded dependencies, temporary source copies, and diagnostic traces under `RUNNER_TEMP` and do not upload them.

## Storage guard

The repository janitor runs daily and on manual dispatch. It deletes only Actions Artifacts older than 3 days. It does not touch Releases, source files, caches outside GitHub Actions Artifacts, or user data.
