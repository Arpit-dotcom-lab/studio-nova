# Studio Nova Privacy Policy (Plain Words)

**Last updated:** December 25, 2026  
**Age requirement:** 18+ only  
**Regions not supported:** Do not use this app if you live in the **European Economic Area (EEA), Switzerland, or the United Kingdom (UK)**.

---

## 1. The Short Version
- **Your voice stays on your phone until the wake word.** Studio Nova listens locally on your device for the wake word (default: *"Nova"*). No audio is sent over the internet until you say the wake word or tap the mic button.
- **You bring your own Gemini API key.** Studio Nova connects directly from your device to Google's Gemini API using *your* key. We (the Studio Nova developer) do not run a server, do not see your conversations, and do not collect your API key.
- **Important warning about Google's Free Tier:** If you use Google's free Gemini API tier, Google's terms state that **Google may use your prompts, audio, and replies to improve its products, and human reviewers may read or listen to them.** Never share passwords, bank details, private personal data, or confidential client files while using the free tier.

## 2. What Studio Nova Stores on Your Device
Studio Nova stores only what it needs to work locally on your phone:
- Your **Gemini API key** (encrypted inside Android Keystore / OS secure storage).
- Your **app settings** (wake word name, 18+ confirmation status, mute state).
- Recent **response-time logs** and conversation troubleshooting details (stored locally only so you can inspect speed or include diagnostics if you report a problem).

## 3. Permissions We Ask For & Why
- **Microphone:** Needed to hear the wake word locally and stream your voice to Gemini after you wake the assistant.
- **Notifications (if enabled on Android):** Shows when Studio Nova is actively listening in the background.
- **Internet:** Connects directly to Google's Gemini API (`generativelanguage.googleapis.com`) using your API key.

## 4. Delete Your Data Anytime
Open **Settings -> Delete My Data** inside Studio Nova. This immediately wipes your stored Gemini API key, local settings, and logs from your device.

## 5. Contact & Problem Reports
Use **Settings -> Report a Problem** inside the app to generate a safe diagnostic summary (never includes your API key) and send it via your preferred channel or GitHub Issues.
