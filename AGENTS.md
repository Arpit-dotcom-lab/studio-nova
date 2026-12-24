# Nova — Working Rules & Project Agreement

1. **Do all coding, installing, testing and fixing autonomously.**
2. **Stop for the user only for:**
   - Plan approval
   - Sign-ins or accepting terms (e.g., Google Android Developer Console / GitHub auth)
   - OS permissions (Microphone, Unknown App Install, etc.)
   - Payments or making repositories/releases public (ask explicitly first)
   - Risky actions
   - Spoken tests / real-phone install tests (provide exact clicks/steps when stopping)
3. **Zero extra cost / Free Tier only:** Use only Google Gemini models, free tools, and the Gemini API Free Tier. **Never enable billing.**
4. **Verify official docs first:** Check current official documentation for model IDs, free tier limits, SDKs, and Android distribution rules before coding.
   - Live API model: `gemini-4-live` (`v1beta`)
   - Text helper model: `gemini-3.8-flash` (Free Tier: 5 RPM, 250,000 TPM, 20 RPD)
   - Google Search grounding: Not available on Free Tier (requires billing); never enable billing.
   - Gemini API Terms: 18+ only; Free Tier API clients not intended for EEA, Switzerland, or UK; Free Tier inputs/outputs may be reviewed by human reviewers.
5. **Secrets security:**
   - Each user adds their own Gemini API key via a guided screen, stored in Android Keystore (never bundle the developer's API key).
   - Keep the Android release signing keystore outside git/GitHub in a secure local backup folder (e.g., macOS Keychain for passwords + secure local keystore backup directory) so future updates install cleanly over older versions. **Never commit or upload signing keys or API keys.**
6. **Workspace isolation:** Keep all project source, build files, install page, and docs inside `/Users/arpitkumar/.gemini/antigravity/scratch/nova` (plus the secure local signing-key backup location clearly documented for the user).
7. **Evidence-based verification:** Never claim something works until it has been tested and verified (including downloading from the GitHub Release link and installing on a real Android phone).

## Part 4 & Part 5 Overrides (Active Scope)
- **Distribution:** Direct **signed release APK** via **GitHub Releases** + a simple **HTML install page** (no Google Play Store listing and no 14-day closed test).
- **Privacy & Compliance:** Standalone (no Siri Shortcut), 18+ age confirmation at first launch, plain-words Privacy Policy warning about Google free-tier review/training & sensitive data, onboarding, permission explanations, Delete My Data, Report a Problem, and user-facing notice excluding EEA, Switzerland, and UK.
- **Developer Verification:** Check and use Google's **free Limited Distribution account** (no fee, no gov ID, up to 50 devices) if suitable for the user's sharing scope; stop with exact clicks when user sign-in/terms acceptance is required.
- **Subsequent platforms (after Android link test passes):** Prepare Mac, Windows, and iPhone builds/installers as planned.
