# Studio Nova — Mac, Windows & iPhone Build Preparation

The shared Flutter UI, Gemini 4 Live client, Gemini 3.8 Flash smart router, safety guardrails, 18+ gate, BYOK onboarding, and plain-words privacy screens live in `/Users/arpitkumar/.gemini/antigravity/scratch/nova/app`.

## Current Platform Status
- **Android (Primary — Built & Signed):** `dist/StudioNova-release.apk` (Android 8.0–16, `targetSdk 36`).
- **macOS (`app/macos/`):** Scaffolded with `NSMicrophoneUsageDescription` in `macos/Runner/Info.plist`. Needs full **Xcode.app** + CocoaPods (`sudo gem install cocoapods`) to run `flutter build macos --release` and package `StudioNova.app`.
- **iPhone (`app/ios/`):** Scaffolded with `NSMicrophoneUsageDescription` in `ios/Runner/Info.plist` (Siri Shortcut removed). Needs full **Xcode.app** + Apple Developer Program ($99/yr) to build `.ipa`.
- **Windows (`app/windows/`):** Scaffolded for Win32/MSIX (`flutter build windows --release` on a Windows 11 machine with Visual Studio C++ workload). Individual Microsoft Store registration is $0.
