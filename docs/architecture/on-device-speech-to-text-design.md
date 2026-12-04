# On-device speech to text: design

Date: 2026-12-04. Status: approved by Vamsi, implemented on branch `claude/project-thread-hzfj1y`.

## Why

Clicky sends every push-to-talk recording to AssemblyAI through the Cloudflare Worker. That costs money per minute and needs the Worker running. Moving transcription onto the Mac removes that cost and the network round trip (see `docs/research/clicky-api-cost-optimization.md`).

## Goals

- Push-to-talk speech is transcribed on the Mac by default.
- On macOS 26 and later, use Apple's newer SpeechAnalyzer engine, which is more accurate than the older one.
- On older macOS (the app supports 14.2+), fall back to the Apple Speech code that is already in the app.
- AssemblyAI and OpenAI stay available by changing one Info.plist value. (Update 2026-12-04: AssemblyAI was later removed entirely at Vamsi's request; OpenAI remains.)

## Non-goals

- No third-party packages or bundled models (Parakeet via FluidAudio is a possible later step).
- No changes to the Worker, the push-to-talk shortcut, the overlay, or text to speech.
- No settings UI for picking a provider; the Info.plist value stays the switch.

## Approaches considered

1. Flip the config to the existing Apple Speech provider. Smallest change, but uses the older, less accurate engine.
2. **Chosen by Vamsi:** add a SpeechAnalyzer provider for macOS 26+, falling back to the existing Apple Speech provider on older macOS.
3. Parakeet via FluidAudio. Best accuracy, but adds a package and a large model download. Left for later.

## Design

- **New file `AppleSpeechAnalyzerTranscriptionProvider.swift`** that implements the existing `BuddyTranscriptionProvider` protocol, so `BuddyDictationManager` doesn't change.
  - Uses `SpeechAnalyzer` with the `SpeechTranscriber` module, which runs Apple's newer, more accurate model and outputs punctuated text.
  - Change from the first draft: Clicky's keyterms (Claude, SwiftUI, Xcode, ...) are not passed in. Apple only accepts custom words on `DictationTranscriber`, and its docs say that module uses the same older model as `SFSpeechRecognizer`, which would defeat the point of switching. If specific words come out wrong in testing, we can revisit.
  - Converts each mic buffer to the format the analyzer asks for (`bestAvailableAudioFormat`) before feeding it in.
  - Turns on live partial results so the transcript updates while you talk, same as today.
  - On key-up, ends the input and calls `finalizeAndFinishThroughEndOfInput()` so the last word is not lost, then delivers the final text.
- **Language model download.** Apple downloads the speech model once per language and shares it across apps. The provider starts that download in the background when the app launches. If you press the hotkey before it finishes, that one recording uses the older Apple engine instead of making you wait.
- **Factory change in `BuddyTranscriptionProvider.swift`:** the `apple` setting picks the SpeechAnalyzer provider on macOS 26+ and the existing provider otherwise.
- **Info.plist:** `VoiceTranscriptionProvider` changes from `assemblyai` to `apple`. The speech recognition permission text is already there.
- `CLAUDE.md` gets the new file in its Key Files table and an updated Speech-to-Text line.

## Calls I made (correct any)

- Default becomes on-device, not AssemblyAI.
- Keep asking for the Speech Recognition permission on all macOS versions, because the fallback path needs it.
- Use the Mac's current language, falling back to US English if Apple doesn't support it.

## Left to the builder

- Exact audio conversion and error-handling details.
- How long to wait for the final result on key-up before giving up (today's Apple path uses 1.8 s).

## How it gets tested

Vamsi builds and runs in Xcode (never `xcodebuild` from the terminal). Check on macOS 26: first launch triggers the model download; short and long push-to-talk phrases come out right; check how words like "SwiftUI" and "Claude" come out; the last word isn't cut off.
