# Studio Nova — Build & Test Report

**Date:** December 25, 2026  
**Project Folder:** `/Users/arpitkumar/.gemini/antigravity/scratch/nova`

## 1. Automated Verification Summary

| Component | Test / Check | Observed Result |
|---|---|---|
| **Local Wake Word (`nova.onnx`)** | 21 macOS synthetic voices (`105` positive + `136` hard-negative WAVs), unseen validation split (`21` pos / `28` neg + 5s noise) | **PASS** — Threshold `0.8`: `95.2%` recall (`20/21`), `3.6%` false positives (`1/28`), ambient noise max `0.0018`, median positive score `0.993`. |
| **Static Analysis (`flutter analyze`)** | Full Dart analyzer across `lib/` and `test/` | **PASS** — `0` issues found. |
| **Unit & Widget Tests (`flutter test`)** | `14` automated tests (`SafetyGuard` for `AIza` & `AQ.` keys + `make_call`, `SmartRouter` `/v1beta/models` discovery + single-helper + fallback + `analyzeAttachment` image/PDF/text + `checkForUpdate`, `GeminiLiveClient` creator rule + non-biased prompt + `END_SENSITIVITY_HIGH` barge-in, `OnboardingScreen` 18+ & region gate, `AppSettings` custom wake name + `assistantMode` + `WorkflowSnapshot`) | **PASS** — `14/14` tests passed (`0` skipped). |
| **Signed Release APK (`v1.2.1`)** | `flutter build apk --release --target-platform android-arm64` + `apksigner verify --print-certs` + `aapt2 dump permissions` | **PASS** — Built `dist/StudioNova-release.apk` (`58.7 MB`, `58,685,258` bytes arm64-v8a), `NOVA by Arpit`, `minSdk=26`, `targetSdk=36` (Android 16), zero Play Protect fraud-flagged permissions (`BIND_ACCESSIBILITY_SERVICE`/`SEND_SMS` removed), signed with `studio_nova_release` SHA-256 `2c:3b:ad:6a:2d:21:80:8d:d3:8c:a2:1f:53:ec:bf:e1:0c:ba:50:9f:f1:08:99:96:69:07:0c:98:a6:32:be:40`, APK SHA-256 `dc3f031326d330286572d6b3d69aefe27c999eb9f774299e3b8122d0fd35d1da`. |

## 2. Average Response Time
- **In-app measurement:** Implemented (`LatencyRecord` tracks `firstAudioMs` and `helperMs` for every live turn and displays average latency in **Settings**).
- **Real-Phone Observed Latency (v1.0.4 test):** `410 ms` first-audio response observed on Gemini Live (typed turn). Spoken voice streaming updated to `realtimeInput.audio` + `automaticActivityDetection` in `v1.0.5` for live voice testing.

## 3. Mac, Windows & iPhone Readiness
- **Prepared:** Shared Dart core (`lib/`), privacy policy, onboarding, and `Info.plist` microphone descriptions (`ios/Runner/Info.plist`, `macos/Runner/Info.plist`) with no Siri Shortcut integration.
- **Not yet compiled on this Mac:** Full `Xcode.app` is not installed on this Mac (only CommandLineTools), and Windows `.msix` requires building on Windows. See `docs/PLATFORM_BUILD_GUIDE.md`.

## 4. Signing Key Backup Location (Keep Private!)
- **Keystore file:** `/Users/arpitkumar/.gemini/antigravity/scratch/nova/.keystore-backup/studio-nova-release.jks`
- **Password storage:** macOS Keychain (`service="com.studionova.keystore"`, `account="studio_nova_release"`) and gitignored `app/android/key.properties`.
- Never upload `.keystore-backup/` or `key.properties` to GitHub. Keep a safe offline backup of `.keystore-backup/studio-nova-release.jks` so future APK updates install cleanly over older versions.
