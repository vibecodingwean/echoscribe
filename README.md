# ✍️ EchoScribe: Share a link. Get the summary.

**Share websites, URLs and text for clear summaries. Your API key. Your choice of AI.**

EchoScribe turns shared articles, URLs and text into summaries you can read, translate, listen to and share. Use the share action in your browser or another app to send content to EchoScribe, then choose the AI provider you want to use. Recording, transcription and audio import give you more ways to bring in content.

Requests go directly from your device to your selected AI provider using your own API key (BYOK). EchoScribe has no AI backend, advertising or tracking. There is no EchoScribe subscription; provider API charges apply.

---

## 🔒 Privacy & Security (BYOK)
- **No EchoScribe Backend:** Processing happens directly between your device and the selected AI provider. Provider-side processing and retention follow that provider's terms and privacy policy.
- **Secure Storage:** API keys use Android Keystore on Android and Keychain on iPhone.
- **Transparency:** Built for privacy-focused needs. No ads, no tracking, no hidden costs.

## ✨ Key Features

### ✍️ Smart Summarization
- **Websites, URLs & Text:** Share an article or text from another app and turn it into a readable summary.
- **Read, Translate & Listen:** Double-tap for full-screen reading, choose a target language, or play the result as speech.
- **Share Sheet:** Browser links, text and audio can enter through the platform share sheet. iPhone support is being prepared for App Store release.
- **Webpage Text Extraction:** EchoScribe extracts accessible article text for summarization. Website restrictions and provider capabilities may affect which pages can be processed.
- **Local AI Provider:** The Flutter app can use an Ollama-compatible `/api/chat` endpoint for summaries/translations. The Linux companion can use an OpenAI-compatible Whisper endpoint for local speech-to-text; it does not install or configure summary models.
- **Custom Prompts:** Fine-tune how your summaries look and feel in the settings.


### 🎙️ Audio & Transcription
- **On-Device Recording:** Capture high-quality audio with live amplitude feedback.
- **OpenAI, Gemini, xAI, ElevenLabs & Local AI Support:** Choose OpenAI, Google Gemini, xAI Grok, ElevenLabs Scribe v2, or a local Whisper-compatible endpoint for voice transcription.
- **Realtime STT:** Stream live transcription through OpenAI GPT Live Transcribe or ElevenLabs Scribe v2 Realtime in the Android app. ElevenLabs uses its own securely stored API key.
- **Voice Message Summary:** Share voice messages from WhatsApp or other apps directly to EchoScribe.
- **Note:** Claude 🦀 is text-only for app-side speech input.

### 🖥️ Desktop Companion
- **Linux / GNOME:** GNOME Shell integration for start/stop toggle dictation and clipboard paste.
- **Same BYOK/local model:** Desktop requests go directly from your computer to the selected AI provider or your own Local AI endpoints.

### ⌨️ System Keyboard (IME) on Android
- **Enable EchoScribe Keyboard:** Turn on the EchoScribe input method in Android system input settings, then select it as your keyboard.
- **QWERTY or QWERTZ + AI Toolbar + Voice:** Switch QWERTY English and QWERTZ Deutsch, use the AI toolbar, and dictate with Google Voice or EchoScribe BYOK STT (OpenAI, Gemini, xAI, or Local AI).
- **Safety Guards:** AI actions and the microphone are hidden in password, PIN, and payment fields.

### ✍️ Floating Dictation on Android
- **Optional hover button:** In **Settings → Keyboard**, enable Floating Dictation and grant overlay plus accessibility permission to show a movable dictation button in editable text fields.
- **Use both:** The system keyboard and the floating button can be enabled together. Each is optional.
- **Explicit Insert:** EchoScribe records only after you tap the floating button, shows a preview, and inserts text only after you tap Insert.
- **Safety Guards:** The floating button hides in password, PIN, credit-card, phone-pad, banking, and payment fields.


### 🚀 Pro Mode & Models
Access the world's most powerful AI models with a single toggle:
- **Standard (Fast):** GPT-6 Luna, Gemini 3.8 Flash, Claude Haiku 5.5, Grok 4.3, or local `qwen2.5:7b`.
- **Pro Mode (Premium):** GPT-6 Astra, Gemini 3.1 Pro Preview, Claude Opus 5.5, Grok 4.6.
  - Android Internal candidates use **Gemini 4 Argon** (`gemini-4-argon`) for Gemini Pro summaries, translations, and native text formatting. Gemini Fast and dedicated speech, image, TTS, and Live models are unchanged. Argon uses low thinking with a bounded output; incomplete answers are rejected. Production and other-platform rollout remain pending.
- **Speech Models:** OpenAI Pro file transcription uses GPT Transcribe; OpenAI Realtime uses GPT Live Transcribe; xAI batch transcription uses Grok Voice Transcribe 2.0; ElevenLabs file transcription and Keyboard STT use Scribe v2; optional Realtime uses Scribe v2 Realtime.

### 🌍 Intelligent Re-Translation
Need a result in another language? Change the target language via the globe icon, and EchoScribe will automatically re-process the source content to provide a high-quality summary in the new language.

### 📺 Fullscreen Mode
Double-tap any transcription or summary to enter an immersive, distraction-free reading mode with smooth animations.

### 🔊 Text-to-Speech (TTS)
Listen to your summaries on the go. Android Internal candidates use OpenAI Realtime 2.1 Mini (`gpt-realtime-2.1-mini`, WAV) for read-aloud; the Production rollout is pending. Supports high-quality neural voices from OpenAI, Google Gemini 3.8 Flash TTS (WAV), xAI Grok (MP3), and ElevenLabs (MP3, optional Voice ID) with local caching.

---

## 🔑 Getting Started
To use EchoScribe, you'll need at least one API key:
- **OpenAI:** [Get API Key](https://platform.openai.com/api-keys)
- **Google Gemini:** [Get API Key](https://aistudio.google.com/app/apikey)
- **Anthropic Claude:** [Get API Key](https://console.anthropic.com/settings/keys)
- **xAI Grok:** [Get API Key](https://console.x.ai/)
- **ElevenLabs STT + TTS:** [Get API Key](https://elevenlabs.io/app/settings/api-keys) · [Voice Library](https://elevenlabs.io/app/voice-library)
- **Local AI:** In the Flutter app, configure your own Ollama endpoint such as `http://host:11434/api/chat`. The Linux companion accepts a Whisper-compatible endpoint such as `http://host:8000/v1/audio/transcriptions`.

*Tip: Set a usage limit in your AI provider's dashboard to keep full control over your costs. For Local AI PoC use, keep endpoints on a trusted local network or VPN; EchoScribe does not add authentication to Local AI requests.*

---

## 📦 Installation

### Android

Install EchoScribe on Android from the Play Store or from a GitHub release APK.

After installing:

1. Open EchoScribe.
2. Add at least one provider API key in settings.
3. Optional: open **Settings → Keyboard**, tap **Enable keyboard**, enable the EchoScribe keyboard in Android input settings, and switch to it when typing. Optionally enable Floating Dictation in the same tab to use the hover button.

The EchoScribe system keyboard provides QWERTZ typing, an AI toolbar, and voice input (Google Voice or EchoScribe BYOK STT). AI and microphone controls stay hidden in password, PIN, and payment fields. Floating Dictation shows a dictation button in editable fields, records after an explicit tap, and inserts text only after confirmation.

### Linux / GNOME

Download `EchoScribe-Linux-GNOME-<version>.tar.gz` from GitHub releases, extract it, then run:

```bash
cd EchoScribe-Linux-GNOME-<version>/linux
./install.sh
```

The installer targets GNOME 45–50 on Wayland and Xorg. Press the GNOME shortcut
once to start recording and again to stop and transcribe. GNOME Shell owns the
global toggle shortcut, persistent recording status, clipboard, and paste;
short-lived system-Python workers record and transcribe. A notification after
90 seconds is only a reminder: recording continues until the next shortcut
press, subject to the selected provider's upload/API limits. Updates preserve
config, secrets, and GSettings.
Local Whisper remains a separate optional setup step. The core does
not need a general venv, `/dev/input`, `uinput`,
`ydotool`, or a background user service.

More details: [`desktop/linux/README.md`](desktop/linux/README.md).

To uninstall the Linux/GNOME integration, run `~/.local/share/echoscribe/app/linux/uninstall.sh`.

### Browser Extension

[EchoScribe Web Summary](browser-extension/README.md) is the Chrome extension.
It communicates directly with the cloud AI provider selected by the user
and does not require the Linux desktop app, Native Messaging, or a
local bridge process.

For development and release packaging:

```bash
cd browser-extension
npm ci
npm run verify
```

---

## 🛠️ Tech Stack & Development
- **Framework:** Flutter (Dart)
- **State Management:** Provider-based architecture.
- **Security:** Flutter Secure Storage (AES/Keychain/Keystore).
- **Vibe-Coding:** This project was built and refined using "vibe-coding" powered by Google Gemini.

### Local Setup
1. Install [Flutter SDK](https://docs.flutter.dev/get-started/install).
2. Clone the repository.
3. Run `flutter pub get`.
4. Connect your device and run `flutter run`.

### Desktop Setup
- Linux: see `desktop/linux/README.md`.
- Chrome extension: see [`browser-extension/README.md`](browser-extension/README.md).

---

## ✉️ Feedback & Support
Built by a developer for developers and privacy enthusiasts.
Feedback or Bugs? Reach out at: **app@wean.de**

---

## License and trademarks

Source code in this repository is licensed under the [MIT License](LICENSE),
except where a file or bundled third-party component states otherwise.

The EchoScribe name and brand assets are subject to the separate
[trademark and branding policy](TRADEMARKS.md). The MIT License permits use,
modification, and distribution of the covered code, but does not grant the
right to present a fork as the official EchoScribe application.

Forks intended for public distribution must use a distinct product name,
package or bundle identifier, signing identity, icons, and store presentation.
Only vibecodingwean, through the original
[EchoScribe repository](https://github.com/vibecodingwean/echoscribe) and its
controlled store records, publishes the official EchoScribe application unless
prior written permission states otherwise.
