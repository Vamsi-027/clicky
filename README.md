# Clicky

Clicky is an AI teacher that lives as a buddy next to your cursor on your Mac. It can see your screen, talk to you, and point at things on screen. Kinda like having a real teacher sitting next to you.

Hold **Control + Option** and ask a question. Clicky takes a screenshot, asks the AI model you picked, answers out loud, and flies its blue cursor to whatever it's talking about.

🎬 [Watch the 2-minute demo](https://youtu.be/l29UYZ2Wl1Q) · ⬇️ [Download for Mac](https://clickyformac.vercel.app/)

## What it can do

- **Show me once.** Say "watch me" (or pick **Teach Clicky a task**) and do a task once. Clicky records your clicks, menus, drags, scrolls, shortcuts and what you say while you work, then tidies it into named steps. Later, say "replay" and the task's name: Clicky rings each button in turn, says what to do, and waits for you to click it. It finds the control again through Accessibility, or by looking at the screen when it can't, and guides you back after a wrong click. Clicky never clicks for you, so you learn it by doing it.
- **Step-by-step help for any task.** Ask "how do I…" for something that takes several clicks and Clicky guides one click at a time, checking your screen after each one.
- **Scroll and explain.** Ask Clicky to walk you through the page open in your browser. It reads the whole page first, then scrolls back through it section by section, pointing and explaining as it goes.
- **Points and draws on your screen.** Answers can circle, underline, highlight, draw arrows, write notes and add sticky notes in time with the voice. Marks land exactly on what they mean: the blue cursor snaps to the real button, and highlights and underlines snap to the real line of text. Marks fade when a menu or window opens over them.
- **Whiteboards for "how does this work?"** Clicky can open a whiteboard card on a calm part of your screen and draw a living diagram: boxes with shapes and icons, arrows that bend around other boxes, dots that travel along them to show what flows where, and a line from a box to the real thing on your screen.
- **Charts, tables and math.** Bar, line and pie charts, comparison tables with checks and crosses, and formulas with real superscripts and symbols, drawn in as Clicky talks.
- **Longer lessons.** Boards can have several pages, a numbered step list that gets ticked off as Clicky explains, and a recap page at the end.
- **Zoom and callouts.** Clicky can show a magnified close-up of a small part of your screen, or number several things and list them in a legend.
- **Does it for you, if you ask.** Say "open Spotify", "search for the Dune trailer on YouTube and play it" or "reply to this email" and Clicky works your apps like a person would, showing each step. It always asks before anything you can't undo, like sending, buying or deleting. Press Escape or say "stop" anytime.
- **Type what you say, anywhere.** Hold Right Option, talk, let go, and your words are typed into whatever text box you're in. Say "write a reply to this email" and it writes the reply for you instead. It never types into password fields and never presses Send.
- **Type instead of talk.** Double tap the left Control key to type a question in the menu bar panel, handy in meetings. Typed answers are quiet unless you turn the voice on, and every question and answer is kept in a chat history you can clear.
- **Knows what's new.** Questions about news, scores, prices, weather or anything recent turn on your AI provider's web search.
- **Your tasks.** Every task you've taught Clicky is listed in **Your tasks**, where you can replay, rename or delete it.
- **Circle to ask.** Hold Control + Option and move the mouse around anything on screen to ask about just that part.
- **Sends only what it needs.** An on-device check decides whether your question needs your screen at all, and which window. You can see what's sent, crop it or hide parts first, and passwords, card numbers and API keys are covered automatically.

## What makes this version different

- **Your voice stays on your Mac.** Speech-to-text uses Apple's on-device speech engines (SpeechAnalyzer on macOS 26+).
- **Free, natural voice built in.** Replies are spoken by [Phonon 31M](https://huggingface.co/gradium/phonon-31m-en), an open voice model by Gradium that runs on your Mac and starts talking almost at once, with [Paradee 8M](https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.3) as a small backup voice (and the voice on macOS 14), through [FluidAudio](https://github.com/FluidInference/FluidAudio). Pick the voice (American or British) in Settings. No ElevenLabs or other paid voice service.
- **Fast.** Clicky warms up the connection while you're still talking, asks the model for quick thinking, and starts speaking the first sentence before the answer is finished. Simple commands like "scroll down", "next tab", "zoom in" or "open Safari" run right away with no AI call and nothing uploaded. Every question prints a timing line in the console, so you can see where the time goes.
- **Use the AI plan you already have.** Sign in with your ChatGPT Plus or Pro plan, no API key needed. Or paste your own OpenAI, Claude or Gemini API key (Gemini has a free tier). Keys stay in your Mac's Keychain.

## Choose where answers come from

Open Clicky from the menu bar and pick an option under **Answers from**:

| Option | What you need | Who pays |
|---|---|---|
| ChatGPT plan (default) | A ChatGPT Plus or Pro account. Click **Continue with ChatGPT** and allow plan usage in the browser. | Your ChatGPT plan's included usage. Set a cap under **Manage usage**. |
| OpenAI API key | A key from [platform.openai.com](https://platform.openai.com/api-keys) | Your OpenAI API account |
| Claude API key | A key from [platform.claude.com](https://platform.claude.com/settings/keys) | Your Anthropic API account |
| Gemini API key | A key from [Google AI Studio](https://aistudio.google.com/apikey) | Free tier, or your Google Cloud billing. On the free tier Google may use what you send, screenshots included, to improve its products. |
| Clicky Worker | Your own Cloudflare Worker with an Anthropic key (see below) | Your Anthropic API account |

Sign in with ChatGPT is OpenAI's program for open-source and locally run apps. If you ship a paid or hosted version of Clicky, OpenAI asks you to [apply first](https://openai.com/form/sign-in-with-chatgpt-interest/).

## Get started with Claude Code

The fastest way to get this running is with [Claude Code](https://docs.anthropic.com/en/docs/claude-code).

Once you get Claude running, paste this:

```
Hi Claude.

Clone https://github.com/Vamsi-027/clicky.git into my current directory.

Then read the CLAUDE.md. I want to get Clicky running locally on my Mac.

Help me set up everything — the Cloudflare Worker with my Anthropic API key, the proxy URL, and getting it building in Xcode. Walk me through it.
```

That's it. It'll clone the repo, read the docs, and walk you through the whole setup. Once you're running you can just keep talking to it — build features, fix bugs, whatever. Go crazy.

## Manual setup

If you want to do it yourself, here's the deal.

### Prerequisites

- macOS 14.2+ (for ScreenCaptureKit)
- Xcode 16+ (the FluidAudio package needs Swift 6 tools)
- A ChatGPT Plus or Pro plan, or an API key from OpenAI, Anthropic or Google (see [Choose where answers come from](#choose-where-answers-come-from)).
- Only for the Clicky Worker option: Node.js 18+ and a [Cloudflare](https://cloudflare.com) account (free tier works). Speech-to-text and text-to-speech run on your Mac, so they need no keys. The first launch downloads the voice models (about 190 MB).

### 1. Set up the Cloudflare Worker (optional)

Skip this if you'll use your ChatGPT plan or paste an API key in the app. The Worker is a tiny proxy that holds your Anthropic API key. The app talks to the Worker, the Worker talks to Claude. This way your key never ships in the app binary.

```bash
cd worker
npm install
```

Now add your secret. Wrangler will prompt you to paste it:

```bash
npx wrangler secret put ANTHROPIC_API_KEY
```

Deploy it:

```bash
npx wrangler deploy
```

It'll give you a URL like `https://your-worker-name.your-subdomain.workers.dev`. Copy that.

### 2. Run the Worker locally (for development)

If you want to test changes to the Worker without deploying:

```bash
cd worker
npx wrangler dev
```

This starts a local server (usually `http://localhost:8787`) that behaves exactly like the deployed Worker. You'll need to create a `.dev.vars` file in the `worker/` directory with your key:

```
ANTHROPIC_API_KEY=sk-ant-...
```

Then point the Worker URL in the Swift code at `http://localhost:8787` instead of the deployed Worker while developing (see step 3).

### 3. Update the Worker URL in the app

The app has the Worker URL hardcoded as a placeholder. Replace `your-worker-name.your-subdomain.workers.dev` with your Worker URL:

```bash
grep -r "your-worker-name.your-subdomain.workers.dev" leanring-buddy/
```

You'll find it in `CompanionManager.swift` (`workerBaseURL`).

### 4. Open in Xcode and run

```bash
open leanring-buddy.xcodeproj
```

In Xcode:
1. Select the `leanring-buddy` scheme (yes, the typo is intentional, long story)
2. Set your signing team under Signing & Capabilities
3. Hit **Cmd + R** to build and run

The app will appear in your menu bar (not the dock). Click the icon to open the panel, grant the permissions it asks for, and you're good. On first launch it downloads the voice models (about 190 MB) in the background, so the first spoken reply may take a moment.

### 5. Release it as a download (optional)

To share Clicky as a DMG people download from the web (not the Mac App Store), archive it in Xcode with **Direct Distribution**, then run `./scripts/release.sh path/to/Clicky.app`. It needs a paid Apple Developer Program membership for the Developer ID and notarization. Steps are in [`scripts/README.md`](scripts/README.md).

### Permissions the app needs

- **Microphone** — for push-to-talk voice capture
- **Speech Recognition** — for on-device transcription
- **Accessibility** — for the global keyboard shortcut (Control + Option)
- **Screen Recording** — for taking screenshots when you use the hotkey
- **Screen Content** — for ScreenCaptureKit access

## Architecture

If you want the full technical breakdown, read `CLAUDE.md`. But here's the short version:

**Menu bar app** (no dock icon) with two `NSPanel` windows — one for the control panel dropdown, one for the full-screen transparent cursor overlay. Push-to-talk transcribes your voice on-device with Apple's speech engines, sends the transcript + screenshot to the chosen model (ChatGPT plan, OpenAI, Claude or Gemini) via streaming SSE, and speaks the response with Phonon (Paradee as backup), on-device voice models run through the FluidAudio package. The model can embed `[POINT:x,y:label:screenN]` tags in its responses to make the cursor fly to specific UI elements across multiple monitors. The optional Clicky Worker proxies Claude through Cloudflare.

## Project structure

```
leanring-buddy/          # Swift source (yes, the typo stays)
  CompanionManager.swift    # Central state machine
  CompanionPanelView.swift  # Menu bar panel UI
  BuddyChatProvider.swift   # Chat provider protocol + provider list
  ChatGPTSignInManager.swift # Sign in with ChatGPT (OAuth + tokens)
  OpenAIResponsesAPI.swift  # ChatGPT plan / OpenAI key streaming client
  GeminiAPI.swift           # Gemini key streaming client
  ClaudeAPI.swift           # Claude streaming client (Worker or key)
  BuddySpeechSynthesisProvider.swift  # Text-to-speech provider protocol
  OnDeviceSpeechSynthesisProvider.swift # On-device voice: Phonon, Paradee as backup
  OnDeviceVoiceEngines.swift # The two voices and their voice lists
  OverlayWindow.swift       # Blue cursor overlay
  ScreenDrawing*.swift      # Drawing on screen: marks, whiteboards, charts, lessons, zoom
  TaskRecord*.swift, TaskReplay.swift # Show me once: record and replay a task
  ComputerAction*.swift     # Do it for me: Clicky works your apps
  DictationAnywhere.swift   # Type what you say into any text box
  InstantCommands.swift     # Commands that run with no AI call
  AppleSpeech*.swift        # On-device transcription
  BuddyDictation*.swift     # Push-to-talk pipeline
worker/                  # Cloudflare Worker proxy
  src/index.ts              # One route: /chat
CLAUDE.md                # Full architecture doc (agents read this)
```

## Contributing

PRs and issues welcome. If you're using Claude Code, it already knows the codebase — just tell it what you want to build and point it at `CLAUDE.md`.

## Credits and license

Clicky is MIT licensed (see `LICENSE`).

This project is built on the original open-source [Clicky](https://github.com/farzaa/clicky) by [Farza](https://github.com/farzaa), released under the MIT license. Thanks to Farza for creating it and open-sourcing it. His copyright notice is kept in `LICENSE`, as the MIT license requires.

Third-party pieces it uses:
- [Phonon 31M](https://huggingface.co/gradium/phonon-31m-en) voice model by Gradium — Apache 2.0
- [Paradee 8M](https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.3) voice model, distilled from [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) — Apache 2.0
- [FluidAudio](https://github.com/FluidInference/FluidAudio) — Apache 2.0
- Speed ideas (quick thinking settings, connection warm-up, instant commands) from [Freefall](https://github.com/walidboulanouar/freefall) — MIT
- [Sparkle](https://github.com/sparkle-project/Sparkle) — MIT
- [PostHog iOS/macOS SDK](https://github.com/PostHog/posthog-ios) — MIT
