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

## Update 2026-12-05: streaming the reply into Kokoro

Vamsi asked for the voice to follow the chat reply as it streams instead of waiting for the whole reply.

**Can Kokoro take streaming text?** Not word by word. Kokoro predicts the timing and intonation of a whole input at once, so it needs at least a complete sentence or clause. FluidAudio 0.18.5 only takes complete text; FluidAudio's unreleased main branch adds `synthesizeStreaming(text:)`, which still needs the full text up front and only streams the audio out. Google's MediaPipe text-to-speech (which also runs Kokoro) has a `TtsStream` with `pushText` / `finishInput` for LLM output, but internally it does the same thing: a sentence chunker, then one synthesis per clause. Its Swift SDK is documented for iOS 15+ only, runs Kokoro on CPU+GPU rather than the Neural Engine, and would mean a second ~295 MB model, so we kept FluidAudio and built the same pattern on top of it. HeyClicky does the same with its cloud voice (one request per `say()` line).

**Design.**
- `BuddySpeechStream` (`pushText`, `finishInput`, `waitUntilFirstAudioStarts`) mirrors MediaPipe's TtsStream. `openSpeechStream(onFirstAudioStarted:)` replaces `speakText`.
- `StreamedReplySpeechFeeder` takes the chat provider's accumulated text on every update, pushes only the new part, and holds back everything from the first `[` so the `[POINT:...]` tag is never spoken. When the reply completes it pushes any held-back text that wasn't the tag and finishes the stream.
- `SpokenSentenceChunker` cuts at `.`, `!`, `?`, `…` once the following space has arrived (so "3.5" and "example.com" aren't split), skips common abbreviations and initials, cuts at line breaks, lets the first chunk end early at a comma/colon/semicolon once it has 3+ words (lowered from 5 after testing: "on your main screen," is 4 words; so the voice starts sooner), and forces a break past 280 characters.
- `KokoroSpeechStream` runs one worker task that synthesizes chunks in order and queues each clip on an `AVAudioPlayerNode`; because queuing doesn't block, sentence two is synthesized while sentence one plays, and clips play back to back. A failed sentence is skipped; if all fail, `waitUntilFirstAudioStarts` throws and the error is reported as before.
- Push-to-talk calls `stopPlayback()`, which cancels the worker and stops the player node (dropping queued clips). The engine is paused when nothing is playing.
- The spinner switches to "responding" when the first clip starts, as before. If the chat request fails mid-reply, the partial speech is stopped before the error line is spoken.

**Expected effect.** The voice starts roughly one sentence (or the first clause) into the reply instead of after the whole reply. Each sentence carries Kokoro's own short leading silence, which reads as a natural pause between sentences.

## Update 2026-12-16: Phonon main voice, Paradee backup, Kokoro removed

Vamsi chose "Build it, remove Kokoro" after comparing Kokoro alternatives (research notes in the thread "Choose free bundled text to speech"). Both new voices are already in FluidAudio 0.18.5, so no package change.

| | Phonon 31M (main) | Paradee 8M (backup) |
|---|---|---|
| By | Gradium | Sahil Mahendrakar (Kokoro-82M distilled) |
| License | Apache 2.0 (only the 31M English size; Phonon's smaller and multilingual sizes are CC BY-NC) | Apache 2.0 |
| FluidAudio API | `PocketTtsSmallManager(model: .phonon31m)` | `ParadeeManager()` (v1.3, int8, CPU) |
| Voice | `en_us_Zoey` (25 English catalog voices) | `af_heart` |
| Download | ~171 MB | ~11 MB + 3.9 MB G2P + Kokoro English G2P assets |
| Runs on | macOS 15+, Neural Engine, ~20 ms first audio, 19-25x real time (M5 Pro) | macOS 14+, CPU, ~55 ms per sentence, 100x+ real time (M5 Pro) |

- `OnDeviceSpeechSynthesisProvider` replaces `KokoroSpeechSynthesisProvider`; the playback queue and `SentenceBySentenceSpeechStream` (was `KokoroSpeechStream`) are unchanged.
- Both voices load at launch. The voice is picked once per reply: Phonon when loaded, else Paradee. A sentence Phonon fails is retried with Paradee and the reply stays on Paradee; three failures in a row switch Phonon off until relaunch.
- The onboarding download bar follows Phonon (Paradee on macOS 14 or after Phonon fails), so the tour's first words are in the main voice.
- Still sentence by sentence. Phonon can also take text word by word (`makeSession().enqueue`), which could start the voice even earlier; not used yet because drawing lines need each clip's length before it plays.
