# YouTube ReVanced 21.39.525 — 무료 Cloud Runner 설정

이 저장소는 기존 private 저장소의 대량 분석 자료를 옮기지 않고, YouTube 21.39.525 현재 빌드에 필요한 최소 workflow·PowerShell 스크립트·세로 스와이프 소스만 유지합니다. Ubuntu 이식 작업 브랜치는 `cloud/revanced-ubuntu24-port-20261211`이며, `main` 브랜치와 구분해 검증합니다.

## Runner 및 비용 정책

- 표준 GitHub-hosted `ubuntu-24.04`만 사용합니다.
- Larger Runner, self-hosted Runner, Codespaces, Actions cache 및 Actions Artifact는 사용하지 않습니다.
- Ubuntu 이식 사전검증은 해당 migration branch push 시 실행하며, 실제 APK/RVP 빌드는 `workflow_dispatch` 수동 실행만 허용합니다.
- 최종 APK/RVP/검증 보고서는 SHA-256 manifest와 함께 Draft GitHub Release에만 게시합니다.
- 필수 입력이나 검증 단계가 누락되면 fail-closed로 빌드를 중단합니다.

## 새 공개 저장소에 복사할 항목

- `.github/workflows/revanced-21.39.525-cloud-build.yml`
- `tools/recover_official_source_and_build_gmscore_rvp.ps1`
- `tools/apply_and_build_vertical_video_swipe_source.ps1`
- `tools/build_independent_package_test.ps1`
- `migration-inputs/official-revanced-extension-gradle-environment.txt`

이 외의 `.analysis`, `analysis-output`, 과거 APK 검사 산출물, 과거 branch history 및 불필요한 워크플로는 이 공개 전환에 포함하지 않습니다.

## 공개 저장소에 필요한 입력 파일

`migration-inputs/official-revanced-extension-gradle-environment.txt`는 기존 21.39.525 공식 ReVanced source worktree의 사용자 수정 파일 5개를 복원하기 위한 현재 빌드 입력입니다.

- 원본 위치(사용자 PC): `D:\BuildFarm\Logs\ReVanced-Only-21.39.525\reference-audit\official-revanced-extension-gradle-environment.txt`
- 기대 SHA-256: `4236d7cc6c0987f4fb70fbafdf411bfb3b9f5698d73794ca7898779299530cd0`
- 특히 사용자 수정 `AutoCaptionsPatch.kt`의 SHA-256은 `7997df5f4750283f1726b329d337b71ad38001444b0b313c3336c13cd4600722`로 복원 후 검사합니다.

이 파일은 현재 빌드 입력이므로 과거 분석 자료로 취급해 버리면 안 됩니다. 다만 공개 저장소에 넣기 전에 파일 내용에 토큰, 인증정보, 개인 로그가 섞이지 않았는지 확인해야 합니다.

## GitHub Actions Secrets / Variables

새 cloud repository의 Settings → Secrets and variables → Actions에서 설정합니다.

### Required secret: REVANCED_SIGNING_KEY_B64

기존 서명키 파일을 Base64로 인코딩하여 secret 값으로 저장합니다. 기존 키를 재생성하거나 교체하면 안 됩니다.

사용자 PC PowerShell:
```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes('D:\BuildFarm\Backup\ReVanced-Only-21.39.525\youtube-revanced-21.39.525-signing.keystore')) | Set-Clipboard
```

복사한 Base64 문자열을 `REVANCED_SIGNING_KEY_B64` secret에 붙여넣습니다. Workflow는 복원된 파일의 SHA-256이 다음 값과 일치하는지 검사합니다.

`e5bde87c35f22d6ae38e7a20febfc6025a02fad1c4be3afcb0aa518bdfa03e3f`

키 파일 자체를 공개 저장소, commit, Release, Actions Artifact에 넣지 않습니다.

### Required secret for a separate private stock APK repository: REVANCED_SOURCE_READ_TOKEN

원본 YouTube 21.39.525 APK는 기존 private 저장소의 Release asset ID `781462510`에 있습니다. Fine-grained PAT를 만들고 해당 private source repository의 Contents: Read 권한만 부여한 뒤 `REVANCED_SOURCE_READ_TOKEN` secret에 저장합니다. 토큰을 소스 파일이나 workflow에 직접 기록하지 않습니다.

### Optional variable: REVANCED_STOCK_APK_REPOSITORY

기본값은 `davidorff/youtube-apk-compare`입니다. 원본 APK 저장소를 바꿔야 하는 경우에만 repository variable `REVANCED_STOCK_APK_REPOSITORY`를 지정합니다. 기존 `REVANCED_SOURCE_REPOSITORY` 변수는 현재 워크플로에서 더 이상 사용하지 않습니다.

### Required migration input: vertical swipe source overlay — migrated

세로 스와이프 구현에 필요한 세 파일은 기존 저장소의 고정 브랜치에서 새 cloud 저장소로 직접 복사했습니다. 사용자 PC에서 다시 ZIP을 만들거나 업로드할 필요가 없습니다.

원본 저장소/브랜치:
- `davidorff/youtube-apk-compare`
- `work/revanced-21.39.525-gmscore-launch-gate-20261210`
- 원본 HEAD: `440ff5d042f86b7172adef2559d309696ac0af6c`

새 cloud 저장소에 복사된 파일과 Git blob SHA-1:
- `patch-source-port-overlay/extensions/youtube/src/main/java/app/revanced/extension/youtube/swipecontrols/VerticalVideoSwipeController.java` — `37b622b46b63764f0a61cecf1635f84a2a8b27de`
- `patch-source-port-overlay/patches/src/main/kotlin/app/revanced/patches/youtube/interaction/verticalswipe/VerticalVideoSwipePatch.kt` — `0de80d9ba3e171067c35cd91e6f3918cd47fcacc`
- `patch-source-port-overlay/resources/addresources/vertical-video-swipe-strings.xml` — `cb29d578c8a2138fb04f21894741c87551a2c3c6`

새 저장소에서 세 파일을 다시 읽어 원본 Git blob SHA-1과 모두 일치하는 것을 확인했습니다. Workflow sparse-checkout에도 세 경로를 포함했고, 빌드 전 각 파일의 Git blob SHA-1과 SHA-256을 다시 검사합니다.

## 현재 Ubuntu 24.04 전환 상태

- 별도 브랜치 `cloud/revanced-ubuntu24-port-20261211`에서 이식합니다. 기존 `main`과 Windows workflow는 아직 변경하지 않았습니다.
- 실제 빌드 workflow `.github/workflows/revanced-21.39.525-cloud-build.yml`는 이 브랜치에서 `ubuntu-24.04`를 사용하도록 변경했습니다.
- 세 PowerShell 스크립트를 Linux 실행 파일명, Android SDK 경로, PATH 구분자, Git 명령, Gradle Wrapper 및 Unix 실행 권한에 맞게 변경했습니다.
- `.github/workflows/revanced-ubuntu24-migration-preflight.yml`은 PowerShell 구문 분석, Java 17, Android SDK 36.0.0 Linux 도구, migration archive SHA-256 및 세 overlay의 원본 Git blob SHA-1을 검사합니다. 추가로 AutoCaptions CRLF 복원 SHA-256과 고정 ReVanced source의 Linux Gradle Wrapper 실행을 확인합니다.
- 2026-12-11 실행 #48698517842가 포팅 HEAD `63caa2290da4e2799646237f0bcccebb06492e92`에서 성공했습니다. 세 PowerShell 스크립트 파서, JDK 17, migration archive SHA-256, AutoCaptions 복원 SHA-256, 세 overlay blob SHA-1, Android platform 36 / aapt / apksigner / adb 실행이 모두 통과했습니다.
- 고정 ReVanced source HEAD `5590017e457db37e5eddd69c8f8efc465da87155`의 Linux Gradle Wrapper가 Gradle 9.3.1을 내려받아 `--version` smoke test를 통과했습니다. 이 단계는 Gradle 프로젝트 컴파일이나 APK 생성을 수행하지 않습니다.
- 실제 APK/RVP 빌드 및 Draft Release 생성 workflow는 아직 수동 실행하지 않았습니다. 따라서 GmsCore 패치의 실제 컴파일 호환성, 앱 시작, Google 로그인 및 세로 스와이프 실기기 동작은 미검증입니다. 사전검증 성공만으로 APK 빌드/앱 검증 완료 처리하지 않습니다.
- 클라우드 전환과 Release 확인 전에는 기존 self-hosted Runner와 `D:\BuildFarm` 자료를 삭제하거나 중지하지 않습니다.

## 실행 및 사용자 작업

현재 사용자는 PC에서 ZIP 생성·소스 업로드·Runner 조작을 할 필요가 없습니다. migration archive와 세 overlay 파일은 이미 저장소에 있습니다. 필수 secret도 사용자가 등록했다고 확인한 상태입니다.

Ubuntu 사전검증 결과가 나온 뒤 실제 빌드 실행이 필요할 때만 GitHub Actions 수동 실행을 안내합니다. 실제 APK/RVP 빌드는 사전검증과 분리되어 있으며, 사용자의 명시적인 실행 단계 전에는 자동으로 시작하지 않습니다.

## 현재 기능상 별도 미해결 항목

2026-12-11 마지막 GmsCore 통합 실행은 ReVanced CLI에서 `Spoof video streams` patch가 실패한 뒤 fail-closed 검사에 의해 중단되었습니다. 이 문제는 Runner 경로 이식과 별개입니다. 해당 패치가 실제로 성공하고 독립 패키지, GmsCore metadata, 서명 연속성, provider/permission 검사까지 통과하기 전에는 APK를 완성·배포한 것으로 처리하지 않습니다.

CI 통과만으로 실제 Android 실행, GmsCore 연결, Google 로그인, 세로 스와이프 동작 또는 업데이트 설치 검증을 완료했다고 표시하지 않습니다.
