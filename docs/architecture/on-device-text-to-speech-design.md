# On-device text to speech: design

Date: 2026-12-05. Status: requested by Vamsi ("remove the current flow for text to speech completely and wire the kokoro workflow"), implemented on branch `claude/project-thread-c4yr8k`. The fallback voice is still to be decided.

## Why

Clicky spoke every reply through ElevenLabs via the Worker's `/tts` route. That costs money per character, needs at least the $6/month plan for the configured voice, and needs the Worker. Vamsi wants a free voice that ships with the app and has a license that is fine for open source and for a commercial launch.

## Choice: Kokoro-82M through FluidAudio

Compared on 2026-12-05 against PocketTTS (also in FluidAudio) and Apple's `AVSpeechSynthesizer`. Kokoro won for Clicky because replies are short (one or two sentences), so PocketTTS's streaming saves well under half a second, while Kokoro sounds a bit more natural, uses less compute per reply, and has the simpler license.

| | Kokoro-82M (FluidAudio, legacy runtime) |
|---|---|
| License | Model and voices Apache 2.0. FluidAudio Apache 2.0. Checked FluidAudio 0.18.5 source: no eSpeak-NG or other GPL code (English G2P is a Core ML BART model plus the Misaki lexicon). |
| Speed (FluidAudio benchmark, M5 Pro) | About 240 ms for a short phrase, about 31x faster than real time |
| Memory | About 880 MB peak |
| Download | About 330 MB on first launch, cached in `~/.cache/fluidaudio` |
| macOS | 14+ for the legacy runtime (matches Clicky's 14.2 target); the faster v3 runtime needs macOS 15 |

## Design

- **`BuddySpeechSynthesisProvider.swift`**: a `@MainActor` protocol (`displayName`, `isPlaying`, `prepareInBackground()`, `speakText(_:)`, `stopPlayback()`) and a factory, mirroring `BuddyTranscriptionProvider`. The factory always returns Kokoro for now.
- **`KokoroSpeechSynthesisProvider.swift`**: wraps FluidAudio's `KokoroAneManager` (English, voice `af_heart`). Model loading runs once in a shared task, so a reply that arrives mid-download waits for that download instead of starting another; a failed load is retried on the next reply. `speakText` synthesizes WAV data and plays it with `AVAudioPlayer`, returning once playback starts (same contract as the old ElevenLabs client, so the spinner-to-responding transition and transient cursor logic are unchanged). It checks for cancellation after synthesis so it never talks over a new push-to-talk.
- **`CompanionManager.swift`**: uses the provider instead of `ElevenLabsTTSClient`, and calls `prepareInBackground()` in `start()` so the model is downloaded and loaded before the first reply.
- **Removed**: `ElevenLabsTTSClient.swift`, the Worker's `/tts` route, `ELEVENLABS_API_KEY` and `ELEVENLABS_VOICE_ID`.
- **Package**: FluidAudio added to the Xcode project, pinned to exactly 0.18.5 (the project moves fast and changes APIs between releases).

## Behaviour to know about

- **No fallback voice yet.** If Kokoro fails to load or synthesize, the reply text is still shown but nothing is spoken; the error is logged and sent to analytics as a TTS error. The existing `NSSpeechSynthesizer` "out of credits" message is only used for Claude request failures, as before.
- **First launch** needs internet once for the model download. Until it finishes, a reply waits in the spinner state.
- **Bundling the model inside the app** (offline from first launch) is a possible next step: ship the model files in Resources, copy them to Application Support on first launch, and pass that folder as `KokoroAneManager(directory:)`. It adds about 300 MB to the DMG.

## Open decisions

1. Fallback voice: `AVSpeechSynthesizer` while the model downloads or on failure, or none.
2. Download on first launch versus bundling the model.
3. Speaking sentence by sentence while Claude streams (faster first audio).
