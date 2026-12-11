# Clicky - Agent Instructions

<!-- This is the single source of truth for all AI coding agents. CLAUDE.md is a symlink to this file. -->
<!-- AGENTS.md spec: https://github.com/agentsmd/agents.md — supported by Claude Code, Cursor, Copilot, Gemini CLI, and others. -->

## Overview

macOS menu bar companion app. Lives entirely in the macOS status bar (no dock icon, no main window). Clicking the menu bar icon opens a custom floating panel with companion voice controls. Uses push-to-talk (ctrl+option) to capture voice input, transcribes it on-device with Apple's speech engines, and sends the transcript + a screenshot of the user's screen to the chat model the user picked (their ChatGPT plan via Sign in with ChatGPT by default, or their own OpenAI / Claude / Gemini API key, or Claude through the Cloudflare Worker). The model responds with text (streamed via SSE) and voice (on-device Kokoro TTS). A blue cursor overlay can fly to and point at UI elements the model references on any connected monitor.

Nothing sensitive ships in the app. ChatGPT sign-in tokens and pasted API keys are stored per user in the macOS Keychain; the optional Worker holds the project's Anthropic key as a secret.

## Architecture

- **App Type**: Menu bar-only (`LSUIElement=true`), no dock icon or main window
- **Framework**: SwiftUI (macOS native) with AppKit bridging for menu bar panel and cursor overlay
- **Pattern**: MVVM with `@StateObject` / `@Published` state management
- **AI Chat**: Pluggable via the `BuddyChatProvider` protocol, chosen in the panel ("Answers from") and persisted in UserDefaults. Providers: `chatGPTSignIn` (default; user's ChatGPT Plus/Pro plan through OpenAI's Sign in with ChatGPT, Responses API, models fetched at runtime), `openAIAPIKey` (Responses API), `anthropicAPIKey` (Messages API direct, Opus/Sonnet/Haiku 5.5, low effort, server-side refusal fallback), `geminiAPIKey` (streamGenerateContent SSE), `clickyWorker` (Claude Sonnet/Opus 4.6 via the Cloudflare Worker). All stream SSE and take labeled screenshots, so `[POINT:...]` parsing is shared.
- **Sign in with ChatGPT**: `ChatGPTSignInManager` runs OAuth with PKCE against auth.openai.com, receives the redirect on a one-shot `127.0.0.1` server (`ChatGPTLoopbackCallbackServer`, Network framework), stores the issued client id + host id in UserDefaults and tokens in the Keychain, refreshes rotating tokens (serialized), and lists models from `GET /v1/models`. Plan-usage requests must use `store: false`, `stream: true`, `instructions`, and no sampling fields.
- **Speech-to-Text**: On-device by default (`VoiceTranscriptionProvider = apple`): Apple SpeechAnalyzer/SpeechTranscriber on macOS 26+, falling back to SFSpeechRecognizer while the speech model downloads or on older macOS. OpenAI upload transcription remains selectable via Info.plist (`openai`)
- **Text-to-Speech**: On-device Kokoro-82M (Apache 2.0) via the FluidAudio Swift package (pinned to 0.18.5), behind the `BuddySpeechSynthesisProvider` protocol. Voice `af_heart`. The ~330 MB Core ML model downloads to `~/.cache/fluidaudio` on first launch and is preloaded at app start. Replies are spoken as a stream (drawing replies line by line through `pushSpokenLine`, see Screen drawing): `StreamedReplySpeechFeeder` pushes the chat reply's text (minus the `[POINT:...]` tag) into a `BuddySpeechStream` as it arrives, `SpeakableReplyText` drops markdown links, web search citations, bare URLs and markdown symbols (holding back anything unfinished while streaming), `SpokenSentenceChunker` cuts it into sentences, and each sentence is synthesized while the previous one plays on an `AVAudioPlayerNode` queue. No fallback voice yet.
- **Screen Capture**: ScreenCaptureKit (macOS 14.2+), multi-monitor support. Every display and the visible window list are captured locally at key release (`ScreenContextSnapshot`), in parallel with speech-to-text finishing.
- **Screen Decision**: `ScreenContextDecider` picks, on device and without a trained model, what each question needs: no screenshot, the cursor screen, one window (cropped), or every display. Rules first (other/all screens, "my screen", an app named after "in/on/from/my"), then Apple's built-in sentence embedding (`NLEmbedding`) compares the question with example phrases per intent, then window scoring (front app's top window +2, under the mouse +1). Unsure means the cursor screen is sent. Images are 1024 px on the long edge. When less than every display was sent, the system prompt lets the model reply `[NEED_SCREEN]`, and Clicky resends every display from the same capture. The panel's "Always send all my screens" switch restores the old send-everything behavior. Debug builds (run from Xcode) save the exact JPEGs sent with each question, plus a `what was sent.txt` note, to `~/Library/Caches/Clicky sent images/<time>/` (last 20 questions kept; the console prints an `open` command); release builds never write screenshots to disk.
- **Strip of sent images**: `SentScreenImagesPreviewPanelManager` shows the exact images sent with each question as thumbnails in a click-accepting, non-activating `NSPanel` at the bottom of the screen under the mouse (own app windows are never captured). Mode in the panel's "Show what Clicky sends" menu, stored in UserDefaults: Off, Show while sending (default; no added wait, the strip appears as the request goes out, and removing an image or "Ask again without screen" cancels the answer and asks again via `askAgainWithScreenImagesChosenByUser`, replacing that answer in the history), Ask before sending (nothing is uploaded until Send; a `CheckedContinuation` waits, cancelled by a new hotkey press or closing the strip). Questions are carried as `PreparedCompanionQuestion` so they can be re-sent; `answerPreparedCompanionQuestion` streams, retries on `[NEED_SCREEN]` (also shown in the strip, and never when the user chose the images) and points. Removing an image renumbers the "screen N of M" labels so `:screenN` still matches. When no screenshot was sent the strip says so and offers "Ask again with my screen". Hides 6 s after the answer starts (not while the pointer is on it or the editor is open).
- **Editing sent images**: clicking a thumbnail (or its pencil) opens `SentScreenImageEditorView` in the same strip: "Hide area" drags a solid dark box, "Crop" drags the part to keep, with undo and start over. Each capture keeps its sharp pre-resize image (`sourceImageForEditing`, `sourceImageRegionInDisplayPointsTopLeftOrigin`) and its `SentScreenImageEdits` (normalized rects, top-left origin); `SentScreenImageEditing.applying` always redraws from that source (boxes, then crop, then the usual 1024 px JPEG) and sets `capturedRegionInDisplayPointsTopLeftOrigin` to the crop's place on the display so `[POINT:x,y]` still lands right. The label tells the model the boxes are deliberate. In Ask mode Done returns to the strip; once sent, the answer keeps going while editing and "Ask again with this image" replaces it. Edited images count as chosen by the user (no `[NEED_SCREEN]` top-up).
- **Hiding secrets before sending (auto-hide)**: on by default (panel switch "Hide secrets before sending", UserDefaults `hideSensitiveInfoBeforeSending`), in every strip mode including Off. At key release, right after the snapshot, `pendingSensitiveScreenAreasTask` runs `SensitiveWindowFinder` (password manager windows, only their parts not behind other windows; notification banners) and `SensitiveScreenAreaDetector` (Vision text recognition, accurate, no language correction, one task per display) whose `SensitiveTextFinder` covers card numbers (Luhn), US SSNs, IBANs (mod-97), known key formats (OpenAI/Anthropic, GitHub, AWS, Slack, Google, Stripe, JWT), values after "password/token/api key", and 6 to 8 digit codes on a line with "code/OTP/verification"; `SecretLabelLayoutFinder` also covers the piece of text right of or right under a label like "Password" / "API key" (how password managers show a revealed password). Web password managers (Zoho Vault, Bitwarden web, …) are found by the browser window title. Emails and phone numbers stay visible on purpose. Two more layers run before and beside that: **leaving windows out of the capture** (`ScreenCaptureExclusion`, always on, whatever the switch): at key release, before the screenshot, windows of apps on the panel's "Never send these apps or sites" list (UserDefaults `neverSendAppsAndSites`, prefilled with password managers, web vaults and big US banks/payment sites; `NeverSendList`), browser tabs whose address (read through Accessibility by `BrowserTabAddressReader`: the `AXWebArea`'s `AXURL`, else the address bar; `AXManualAccessibility` turned on for Chromium browsers; 0.25 s budget) is on the list, web vaults by window title, and private browsing windows (title words, best effort) are passed to `SCContentFilter(display:excludingWindows:)`, so their pixels are never captured; the snapshot boxes their visible parts (`ScreenContextSnapshot.leftOutWindowAreas`), the decider never crops to them, and highlight text is never read from them. **Accessibility fields** (`SensitiveAccessibilityFieldFinder`, with the switch on, in parallel with Vision, 0.6 s budget, up to 6 front windows, 2,500 elements each): covers secure text fields, fields whose own label says password/API key/recovery code/CVV…, values beside or under a "Password" label (same `SecretLabelLayoutFinder` rule, exact app-reported text and frames), and short text matching the patterns. Highlight text skips password fields and drops lines matching the patterns. `SensitiveScreenAreaHiding.coveringSensitiveAreas` maps the display-point areas into each image (window crops and close-ups too) as `automaticallyHiddenAreasInNormalizedImageCoordinates`, drawn by `SentScreenImageEditing` like the user's boxes; the [NEED_SCREEN] retry and "Ask again with my screen" reuse the same areas (`PreparedCompanionQuestion.sensitiveScreenAreas`). The strip shows an amber "N hidden" badge; the editor shows those boxes with amber edges and a "Send uncovered" toggle. Logs `🔒 Auto-hide: …`.
- **Highlight to Search**: While ctrl+option is held, moving the mouse (no click) leaves a blue trail (`ScreenHighlightGestureRecorder`, 60 Hz `NSEvent.mouseLocation` polling, drawn by `ScreenHighlightTrailView` in the overlay). A trail of 60+ points becomes a highlight: on release it is described in a sentence (circled / scribbled / line, 3×3 region names, longest pause), the Accessibility text under it is read off the main thread (`ScreenHighlightTextReader`, 0.3 s budget), and Vision OCR reads the close-up when there is under 20 characters of it. The question then sends only the marked display with the trail drawn into the screenshot plus a full-resolution close-up of the marked area (`ScreenContextTarget.highlightedArea`), appends the sentence and text to the question, and turns on the provider's server-side web search (`allowWebSearch`: OpenAI `web_search`, Claude `web_search_20260318`, Gemini `google_search`). If the request with web search fails before any text arrives, it is retried once without it. On screen the trail is a fading paint tail like HeyClicky's: each piece fades and thins out 0.7 s after it is drawn (`ScreenHighlightTrailPoint` timestamps, `TimelineView` redraw), so no mark stays up; the full trail is still kept for the gesture sentence and drawn into the screenshot.
- **Voice Input**: Push-to-talk via `AVAudioEngine` + pluggable transcription-provider layer. System-wide keyboard shortcut via listen-only CGEvent tap.
- **Hiding with the system pointer**: macOS has no working public API for "is the pointer hidden" (`CGCursorIsVisible` is deprecated and non-functional), so `CompanionManager.isSystemPointerHiddenWhileTyping` mirrors macOS's rule with global monitors (Accessibility): a key press without Command/Control hides the blue cursor while it follows the mouse; so does a mouse kept still for 3 s over a window that fills its display (full-screen video players hide the pointer then; `isSystemPointerHiddenWhileIdleInFullScreen`: the app under the mouse reports `AXFullScreen`, or its window covers the display allowing for the notch; only while idle; logs "🙈 Pointer hide check"). The next mouse movement or push-to-talk shows it. Pointing at a target always shows.
- **Element Pointing**: Claude embeds `[POINT:x,y:label:screenN]` tags in responses. The overlay parses these, maps coordinates to the correct monitor, and animates the blue cursor along a bezier arc to the target. **Precise pointing** (`PrecisePointingSnapper`): before the cursor flies, Clicky probes Accessibility at the model's spot and on rings around it (up to 46 pt, 0.15 s budget, never Clicky's own windows), walks up from each hit to the nearest pointable control (button, menu item, link, field, tab, cell…, under 600 pt a side), and moves to the center of the best one: a control whose name matches the model's label wins (words like "button"/"the" ignored), otherwise only a control the spot is on or within 14 pt of. Nothing suitable keeps the model's spot. Logs `🎯 Precise pointing: …` with the distance moved.
- **Screen drawing (phase 1)**: instead of a plain reply, the model can answer with a fenced ` ```draw ` block of call lines (`say("…")`, `point(x,y,"label")`, `ring(x,y,w,h,"label")`, `highlight(x,y,w,h)`, `underline(x,y,w)`, `arrow`/`connect(x1,y1,x2,y2,"label")`, `label(x,y,"words")`, `num(x,y,n)`, `onScreen(n)`, `clear()`, `scrollTo(n)` for page tours; phase 2 adds `frame(x,y,w,h,"label")` dashed box, `trace(x1,y1,x2,y2,…,"label")` smooth Catmull-Rom line, `write(x,y,"words")` a note typed out letter by letter, `sticky(x,y,"words")` yellow note card, `check`/`cross(x,y)` (green/red by default), `spotlight(x,y,w,h)` dims every display except the box, and named options on any mark: `id:`, `color:` (blue/red/green/orange/purple/yellow, `ScreenDrawingInkColor`), `screen:`; `erase("id")` and `color("id","red")` change a named mark in step with the voice). Lines are parsed by `ScreenDrawingLineParser`, never run as code; non-call sentences are spoken, other lines skipped. `ScreenDrawingReplySplitter` hands out each complete line while the reply streams (only fences tagged draw/js/none; a ```swift block in a plain answer stays plain speech; text before the block is spoken as usual). `ScreenDrawingConductor` (one per reply, owned by `CompanionManager.activeScreenDrawingConductor`, also speaks plain replies through `StreamedReplySpeechFeeder`) speaks each say line as its own clip via `BuddySpeechStream.pushSpokenLine`, whose callback gives the clip's start date and length (Kokoro tracks `queuedAudioEndDate`), and spreads that line's marks over it (marks before the first say go with it; late marks draw right away). Coordinates are screenshot pixels mapped by `ScreenshotCoordinateMapper` (same math as `[POINT]`, crops included); `point` snaps with `PrecisePointingSnapper` and flies the blue cursor (label in its bubble), `ring` moves onto the control at its center when it is about the same size (`ScreenDrawingRingSnapping`). `ScreenDrawingCanvas` holds the marks (AppKit global coordinates, start date, reveal length, wobble seed) and `ScreenDrawingMarksView` (in every display's overlay) draws them with a pen reveal (trimmed `Path`), a 3.5 pt cursor-blue line with glow; labels are solid rounded pills in the mark's ink (cursor blue by default) with white SF Rounded semibold text and a thin white edge (dark text on yellow; kept on the display), `write` notes the same style as a card sized for the whole note up front, sticky notes Noteworthy on yellow; it redraws only while something is animating. Marks erase (0.45 s fade) on the next push-to-talk, re-ask or error, on `clear()`, or 3 s after the last one finished drawing; the history gets the say lines plus "(drawn on screen: circled "…", …)". Optional pen sounds (`ScreenDrawingPenSound`, macOS system sounds at low volume) behind the panel switch "Drawing sounds" (UserDefaults `playDrawingSounds`, off by default). Logs `✏️ Screen drawing: …`. Plan: docs/architecture/screen-drawing-plan.md (phase 3: walkthroughs that wait for clicks).
- **Scroll and explain (page tour)**: a question about the whole page open in a browser ("how can I improve my portfolio website?", "walk me through this page"; `PageTourRequestDetector`, words only, never with a highlight) makes Clicky read the page first (`PageTourController`, PageTour.swift): it finds the page area (the biggest `AXWebArea` in the front browser window, `PageAreaFinder`; Safari, Chrome and other Chromium browsers, Firefox, Arc…; never a window on the never send list), scrolls to the top with pixel scroll wheel events posted to the browser process (falls back to the normal event stream if the browser ignores them; every event tagged `scrollEventSourceTag`), then steps down 80% of the page area at a time, capturing only the page area (Clicky's own windows excluded) after it settles, up to 8 screens or the end of the page, and scrolls back to the top. How far the page really moved is measured, not assumed: each capture becomes a `PageAreaRowFingerprint` (16 brightness values per 2-point row) and `PageScrollShiftEstimator` slides two fingerprints against each other, ignoring unchanged rows at the top and bottom (sticky header/footer). The parts are sent in one request as "screen N of M" crops of the page area, each carrying a `PageTourScrollPosition` (offset from the top + fingerprint) on `CompanionScreenCapture.pageTourScrollPosition`, with secrets covered by the same Vision text check; the system prompt (`pageTourNoteForSystemPrompt`) asks for a ```draw tour with `scrollTo(n)` before each part. In the conductor, `scrollTo(n)` (aliases `scroll`, `scrollToScreen`) selects screenshot n and holds itself and the following marks until the next say line; when that line starts, older marks fade (`eraseMarksAlreadyStarted`), the page scrolls back to that part (`PageTourController.scrollPage(to:)`, which then compares the page area with the stored fingerprint and corrects up to twice) and the marks wait `marksWaitAfterPageScrollInSeconds` (0.9 s). Tour marks are placed only when their turn comes (`drawPageTourMark`): they wait for that scroll to settle, move by however far the page still sits from its screenshot (`scrollPage(to:)` returns it after up to two corrections), then point/ring snap with `PrecisePointingSnapper` like any drawing, since that part is on screen by then. Scrolling by the user (a global scroll monitor; Clicky's own tagged events and momentum ignored) stops the tour like the hotkey. Logs `📜 Page tour: …`.
- **Concurrency**: `@MainActor` isolation, async/await throughout
- **Analytics**: PostHog via `ClickyAnalytics.swift`, currently OFF (`ClickyAnalytics.isAnalyticsEnabled = false`): the SDK is never set up, so no events or emails are sent. The hardcoded key is the original author's; replace it before turning analytics back on.

### API Proxy (Cloudflare Worker)

Optional. Used only when the user picks the "Clicky Worker" provider; the other providers call OpenAI, Anthropic or Google directly with the user's own credentials. The Worker (`worker/src/index.ts`) holds the project's Anthropic key as a secret.

| Route | Upstream | Purpose |
|-------|----------|---------|
| `POST /chat` | `api.anthropic.com/v1/messages` | Claude vision + streaming chat |

Worker secrets: `ANTHROPIC_API_KEY`

### Key Architecture Decisions

**Menu Bar Panel Pattern**: The companion panel uses `NSStatusItem` for the menu bar icon and a custom borderless `NSPanel` for the floating control panel. This gives full control over appearance (light translucent material, rounded corners, window shadow) and avoids the standard macOS menu/popover chrome. The panel is non-activating so it doesn't steal focus. A global event monitor auto-dismisses it on outside clicks.

**Cursor Overlay**: A full-screen transparent `NSPanel` hosts the blue cursor companion. It's non-activating, joins all Spaces, and never steals focus. The cursor position, response text, waveform, and pointing animations all render in this overlay via SwiftUI through `NSHostingView`.

**Global Push-To-Talk Shortcut**: Background push-to-talk uses a listen-only `CGEvent` tap instead of an AppKit global monitor so modifier-based shortcuts like `ctrl + option` are detected more reliably while the app is running in the background.

**Transient Cursor Mode**: When "Show Clicky" is off, pressing the hotkey fades in the cursor overlay for the duration of the interaction (recording → response → TTS → optional pointing), then fades it out automatically after 1 second of inactivity.

## Key Files

| File | Lines | Purpose |
|------|-------|---------|
| `leanring_buddyApp.swift` | ~89 | Menu bar app entry point. Uses `@NSApplicationDelegateAdaptor` with `CompanionAppDelegate` which creates `MenuBarPanelManager` and starts `CompanionManager`. No main window — the app lives entirely in the status bar. |
| `CompanionManager.swift` | ~2350 | Central state machine. Owns dictation, shortcut monitoring, screen capture, chat provider selection (provider kind, per-provider model, pasted keys, ChatGPT sign-in manager), speech synthesis, and overlay management. Tracks voice state (idle/listening/processing/responding), conversation history, model selection, and cursor visibility. Coordinates the full push-to-talk → screenshot → Claude → TTS → pointing pipeline. |
| `MenuBarPanelManager.swift` | ~250 | NSStatusItem + custom NSPanel lifecycle. Creates the menu bar icon, manages the floating companion panel (show/hide/position, 340 pt wide, light appearance, window shadow following the rounded content), installs click-outside-to-dismiss monitor. |
| `CompanionPanelView.swift` | ~1270 | SwiftUI panel content for the menu bar dropdown. Light, translucent Raycast/Arc-style panel (always light appearance, its own `ClickyPanelStyle` tokens, Clicky blue as the only color): header with the blue cursor mark (hops on hover, breathes while listening/answering), live status and ⌃ ⌥ keycaps; inset rows with a rounded hover highlight (`PanelRow`, `PanelToggleRow` where the whole row flips the switch) in Answers (provider menu, ChatGPT sign-in / pasted key in Keychain, model) and Privacy (sent images mode, hide secrets, all screens, never-send list editor), drawing sounds; setup and permission rows; action bar with Feedback, Replay intro and Quit. Toggle explanations are tooltips. |
| `OverlayWindow.swift` | ~881 | Full-screen transparent overlay hosting the blue cursor, response text, waveform, and spinner. Handles cursor animation, element pointing with bezier arcs, multi-monitor coordinate mapping, and fade-out transitions. |
| `CompanionResponseOverlay.swift` | ~217 | SwiftUI view for the response text bubble and waveform displayed next to the cursor in the overlay. |
| `CompanionScreenCaptureUtility.swift` | ~137 | Multi-monitor screenshot capture using ScreenCaptureKit (used by the onboarding demo). Defines `CompanionScreenCapture`, including the optional cropped region used to map `[POINT:...]` back from a window crop. |
| `ScreenContextSnapshot.swift` | ~550 | Captures every display (2048 px) and the visible window list (CGWindowList, front to back, frontmost/under-mouse/covered fraction) at key release, and `ScreenContextImageBuilder`, which turns the decider's targets into labeled 1024 px JPEGs (whole displays or cropped windows). |
| `ScreenContextDecider.swift` | ~500 | On-device screen decision: rules, `ScreenContextIntentClassifier` (NLEmbedding sentence similarity to example phrases, no training), window scoring, and the send-when-unsure margins. |
| `SentScreenImagesPreviewPanelManager.swift` | ~265 | Strip of sent images: `SentScreenImagesReviewMode` (Off / Show while sending / Ask before sending), the strip's state and callbacks (including the open editor), and the click-accepting non-activating panel at the bottom of the screen under the mouse. |
| `SentScreenImagesPreviewView.swift` | ~370 | SwiftUI strip in the panel's light translucent style (`ClickyPanelStyle`, `clickyLightSurface()`, action bar `ClickyStripActionBar` with hint left and `ClickyQuietButton` / blue `ClickyFilledButton` right): thumbnails with names and a blue ring on hover, click or the crop button to edit, remove-on-hover, Send / Send without screen / Ask again buttons, "Clicky didn't send your screen" state; shows the editor in place of the thumbnails while editing. |
| `SentScreenImageEditorView.swift` | ~470 | Image editor in the strip, same light style: `SentScreenImageEditorState` (tool, edits, undo), Hide area / Crop as a segmented switch, drag to hide an area or crop (blue crop edge), crosshair cursor, automatic boxes with "Send uncovered", Cancel / Done ("Ask again with this image" once sent). |
| `SensitiveScreenAreaDetector.swift` | ~480 | Auto-hide: `SensitiveTextFinder` (patterns, Luhn, IBAN check), `SensitiveScreenAreaDetector` (Vision on each display, off the main thread), `SensitiveWindowFinder` (password managers, notification banners, covered-window geometry), `SensitiveScreenAreaHiding` (puts the areas into sent images). Tested in `leanring-buddyTests/SensitiveScreenAreaDetectorTests.swift`. |
| `ScreenCaptureExclusion.swift` | ~400 | Auto-hide layer 1: `NeverSendList` (defaults, cleanup, app/site matching), `ScreenCaptureExclusion` (which windows to leave out of the capture, private windows), `BrowserTabAddressReader` (tab address through Accessibility), `AccessibilityElementReading` (shared AX helpers). Tested in `leanring-buddyTests/ScreenCaptureExclusionTests.swift`. |
| `SensitiveAccessibilityFieldFinder.swift` | ~280 | Auto-hide layer 2: walks the front windows' Accessibility elements and covers password fields, fields labeled as secrets, values beside a "Password" label, and short text matching the secret patterns. Rules tested with made-up elements. |
| `PrecisePointingSnapper.swift` | ~240 | Precise pointing: finds the real control near the model's `[POINT]` spot through Accessibility and returns its center; scoring rules tested in `leanring-buddyTests/PrecisePointingSnapperTests.swift`. |
| `ScreenDrawingScript.swift` | ~600 | Screen drawing script: `ScreenDrawingCommand`, `ScreenDrawingLineParser` (one call line → command, tolerant of quotes/semicolons/named args), `ScreenDrawingReplySplitter` (complete block lines from a streaming reply). Tested in `leanring-buddyTests/ScreenDrawingScriptTests.swift`. |
| `ScreenDrawingConductor.swift` | ~560 | Plays one drawing reply: say lines to the voice, marks timed to each line, `ScreenshotCoordinateMapper` (screenshot pixels → screen), snapping, cursor pointing, history text, erase/recolor steps; `ScreenDrawingRingSnapping`, `ScreenDrawingPenSound`. |
| `ScreenDrawingCanvas.swift` | ~860 | Marks on screen: `ScreenDrawingMarkShape`/`ScreenDrawingMark`, `ScreenDrawingCanvas` (add, erase, auto-erase, animating flag), `ScreenDrawingMarkPathBuilder` (hand-drawn loop, wavy line, curved arrow, smooth trace, check/cross, seeded wobble), `ScreenDrawingMarksView` (overlay Canvas: dashed frames, handwriting, sticky cards, spotlight dimming, per-mark color and fade). |
| `PageTour.swift` | ~720 | Scroll and explain: `PageTourRequestDetector` (which questions start a tour), `PageAreaRowFingerprint` + `PageScrollShiftEstimator` (how far a page moved between two captures), `PageTourScrollPosition`, `PageTourController` (find the page area, read ahead, scroll back with correction, user-scroll monitor, scroll events) and `PageAreaFinder` (AXWebArea). Tested in `leanring-buddyTests/PageTourTests.swift`. |
| `SentScreenImageEditing.swift` | ~285 | `SentScreenImageEdits` and `SentScreenImageEditing`: draws boxes and the crop into the sharp source, re-encodes, maps the crop back to display points for pointing, drag-to-area math, and the label note for the model. Tested in `leanring-buddyTests/SentScreenImageEditingTests.swift`. |
| `ScreenHighlightGesture.swift` | ~370 | Highlight to search gesture: `ScreenHighlightGestureRecorder` (follows the mouse while the shortcut is held, publishes the trail, keeps a highlight only past 60 points) and `ScreenHighlightGestureDescriber` (stroke shape, region names, the gesture sentence, coordinates for the overlay, image and Accessibility lookups). |
| `ScreenHighlightTextReader.swift` | ~220 | Reads the text under a highlight: Accessibility elements, lines and links at sample points (time-boxed), and Vision text recognition on the close-up as a fallback. |
| `BuddyDictationManager.swift` | ~866 | Push-to-talk voice pipeline. Handles microphone capture via `AVAudioEngine`, provider-aware permission checks, keyboard/button dictation sessions, transcript finalization, shortcut parsing, contextual keyterms, and live audio-level reporting for waveform feedback. |
| `BuddyTranscriptionProvider.swift` | ~100 | Protocol surface and provider factory for voice transcription backends. Resolves provider based on `VoiceTranscriptionProvider` in Info.plist — Apple (default; SpeechAnalyzer on macOS 26+, SFSpeechRecognizer otherwise) or OpenAI. |
| `OpenAIAudioTranscriptionProvider.swift` | ~317 | Upload-based transcription provider. Buffers push-to-talk audio locally, uploads as WAV on release, returns finalized transcript. |
| `AppleSpeechTranscriptionProvider.swift` | ~147 | Local fallback transcription provider backed by Apple's Speech framework. |
| `AppleSpeechAnalyzerTranscriptionProvider.swift` | ~380 | Default on-device provider (macOS 26+). Uses `SpeechAnalyzer` + `SpeechTranscriber`, downloads the speech model at launch, converts mic buffers to the analyzer's format, and falls back to `AppleSpeechTranscriptionProvider` until the model is ready. Keyterms are not applied (SpeechTranscriber doesn't support contextual strings). |
| `BuddyAudioConversionSupport.swift` | ~108 | Audio conversion helpers. Converts live mic buffers to PCM16 mono audio and builds WAV payloads for upload-based providers. |
| `GlobalPushToTalkShortcutMonitor.swift` | ~132 | System-wide push-to-talk monitor. Owns the listen-only `CGEvent` tap and publishes press/release transitions. |
| `ClaudeAPI.swift` | ~340 | Claude vision API client with streaming (SSE) and non-streaming modes. Talks to the Worker, or directly to the Anthropic API with a pasted key. TLS warmup optimization, image MIME detection, conversation history support. |
| `BuddyChatProvider.swift` | ~190 | Chat provider protocol, `BuddyChatProviderKind` (display names, key placeholders, built-in model lists, UserDefaults keys) and `BuddyChatProviderSetupError` (spoken explanations for sign-in / missing key / usage limit). |
| `ChatGPTSignInManager.swift` | ~640 | Sign in with ChatGPT: OAuth + PKCE, token exchange and rotating refresh, ID token claim checks, Keychain credentials, model catalog, sign-out with best-effort revocation. |
| `ChatGPTLoopbackCallbackServer.swift` | ~290 | One-shot HTTP server on 127.0.0.1 (port 1455, else any free port) that receives the ChatGPT sign-in redirect and validates `state` and `Host`. |
| `OpenAIResponsesAPI.swift` | ~220 | Streaming Responses API vision client used with a ChatGPT plan token or an OpenAI API key. Maps plan usage-limit errors to spoken explanations. |
| `GeminiAPI.swift` | ~160 | Streaming Gemini vision client (`streamGenerateContent?alt=sse`, key in `x-goog-api-key`). |
| `ClickyKeychainStore.swift` | ~90 | Keychain wrapper for pasted API keys and ChatGPT tokens. |
| `OpenAIAPI.swift` | ~142 | OpenAI GPT vision API client. |
| `BuddySpeechSynthesisProvider.swift` | ~105 | Text-to-speech protocols (`BuddySpeechSynthesisProvider`: `openSpeechStream`, `stopPlayback`, `isPlaying`, `prepareInBackground`; `BuddySpeechStream`: `pushText`, `finishInput`, `waitUntilFirstAudioStarts`, modeled on MediaPipe's TtsStream), the factory (always Kokoro for now), and `StreamedReplySpeechFeeder`, which feeds a streaming chat reply into a speech stream while holding back the `[POINT:...]` tag. |
| `SpeakableReplyText.swift` | ~260 | What the voice says from a reply: removes `[POINT]`/`[NEED_SCREEN]` tags, web search citations like `([gao.gov](https://...))`, links whose text is a site name (other links keep their words), bare URLs, ChatGPT citation markers and markdown symbols. The streaming version holds back unfinished links, brackets and addresses so its output only grows. Tested in `leanring-buddyTests/SpeakableReplyTextTests.swift`. |
| `SpokenSentenceChunker.swift` | ~150 | Splits streaming reply text into speakable chunks: sentence ends (only once the following space has arrived, skipping abbreviations and initials), line breaks, an early comma/colon break for the first chunk once it has 3+ words, and a forced break past 280 characters. |
| `KokoroSpeechSynthesisProvider.swift` | ~300 | Default on-device TTS. Wraps FluidAudio's `KokoroAneManager`, loads/downloads the model once (shared task, retried on failure). `KokoroSpeechStream` synthesizes each sentence in order on one worker task; the provider queues the 24 kHz clips on an `AVAudioEngine` player node for gapless playback and pauses the engine when idle. |
| `ElementLocationDetector.swift` | ~335 | Detects UI element locations in screenshots for cursor pointing. |
| `DesignSystem.swift` | ~880 | Design system tokens — colors, corner radii, shared styles. All UI references `DS.Colors`, `DS.CornerRadius`, etc. |
| `ClickyAnalytics.swift` | ~121 | PostHog analytics integration for usage tracking. |
| `WindowPositionManager.swift` | ~262 | Window placement logic, Screen Recording permission flow, and accessibility permission helpers. |
| `AppBundleConfiguration.swift` | ~28 | Runtime configuration reader for keys stored in the app bundle Info.plist. |
| `worker/src/index.ts` | ~70 | Cloudflare Worker proxy. One route: `/chat` (Claude). |

## Build & Run

```bash
# Open in Xcode
open leanring-buddy.xcodeproj

# Select the leanring-buddy scheme, set signing team, Cmd+R to build and run

# Known non-blocking warnings: Swift 6 concurrency warnings,
# deprecated onChange warning in OverlayWindow.swift. Do NOT attempt to fix these.
```

**Do NOT run `xcodebuild` from the terminal** — it invalidates TCC (Transparency, Consent, and Control) permissions and the app will need to re-request screen recording, accessibility, etc.

## Release (web download)

Clicky ships as a DMG from the web, not the Mac App Store (the sandbox would block reading other apps through Accessibility). Bundle ID `com.vamsi027.companion`. Archive in Xcode, Distribute App > Direct Distribution (Developer ID + notarization), then `./scripts/release.sh path/to/Clicky.app [--publish] [--unsigned]` checks the signature, makes the DMG, signs, notarizes (`notarytool` Keychain profile `clicky-notary`) and staples it, and can publish a GitHub Release on `Vamsi-027/clicky`. The script never runs `xcodebuild`. Sparkle is linked but off, with no feed or key set; add your own `SUFeedURL` and `SUPublicEDKey` before turning it on. See `scripts/README.md`.

**Download page**: `site/` is a static page (no build step) with the Download for Mac button, in the app's light blue-and-white look (built with the Hallmark design skill; every colour and font is a token in `site/tokens.css`). Its buttons find the newest release's `.dmg` through GitHub's API, so publishing a release needs no page edit. Demo clip slot: `site/media/clicky-demo.mp4`. `site.js` also runs a blue Clicky cursor that explains each section as it scrolls into the middle of the screen (once each; scrolling on moves to the next), pointing, ringing, writing, arrowing, sticky-noting and spotlighting on the page itself like the app's screen drawing, then follows the mouse again; letting go of the page's hold keys explains the current section again; reduced motion turns it off. Drawing sounds are the app's own (macOS Pop for lines, Tink for notes, Bottle for the spotlight, as WAV copies in `site/media/sounds/`, volume 0.15), start after the visitor's first click or key press, and the speaker button in the top bar turns them off (remembered in localStorage). `.github/workflows/pages.yml` deploys it to GitHub Pages on pushes to `main` that touch `site/`. See `site/README.md`.

## Cloudflare Worker

```bash
cd worker
npm install

# Add secrets
npx wrangler secret put ANTHROPIC_API_KEY

# Deploy
npx wrangler deploy

# Local dev (create worker/.dev.vars with your keys)
npx wrangler dev
```

## Code Style & Conventions

### Variable and Method Naming

IMPORTANT: Follow these naming rules strictly. Clarity is the top priority.

- Be as clear and specific with variable and method names as possible
- **Optimize for clarity over concision.** A developer with zero context on the codebase should immediately understand what a variable or method does just from reading its name
- Use longer names when it improves clarity. Do NOT use single-character variable names
- Example: use `originalQuestionLastAnsweredDate` instead of `originalAnswered`
- When passing props or arguments to functions, keep the same names as the original variable. Do not shorten or abbreviate parameter names. If you have `currentCardData`, pass it as `currentCardData`, not `card` or `cardData`

### Code Clarity

- **Clear is better than clever.** Do not write functionality in fewer lines if it makes the code harder to understand
- Write more lines of code if additional lines improve readability and comprehension
- Make things so clear that someone with zero context would completely understand the variable names, method names, what things do, and why they exist
- When a variable or method name alone cannot fully explain something, add a comment explaining what is happening and why

### Swift/SwiftUI Conventions

- Use SwiftUI for all UI unless a feature is only supported in AppKit (e.g., `NSPanel` for floating windows)
- All UI state updates must be on `@MainActor`
- Use async/await for all asynchronous operations
- Comments should explain "why" not just "what", especially for non-obvious AppKit bridging
- AppKit `NSPanel`/`NSWindow` bridged into SwiftUI via `NSHostingView`
- All buttons must show a pointer cursor on hover
- For any interactive element, explicitly think through its hover behavior (cursor, visual feedback, and whether hover should communicate clickability)

### Do NOT

- Do not add features, refactor code, or make "improvements" beyond what was asked
- Do not add docstrings, comments, or type annotations to code you did not change
- Do not try to fix the known non-blocking warnings (Swift 6 concurrency, deprecated onChange)
- Do not rename the project directory or scheme (the "leanring" typo is intentional/legacy)
- Do not run `xcodebuild` from the terminal — it invalidates TCC permissions

## Git Workflow

- Branch naming: `feature/description` or `fix/description`
- Commit messages: imperative mood, concise, explain the "why" not the "what"
- Do not force-push to main

## Self-Update Instructions

<!-- AI agents: follow these instructions to keep this file accurate. -->

When you make changes to this project that affect the information in this file, update this file to reflect those changes. Specifically:

1. **New files**: Add new source files to the "Key Files" table with their purpose and approximate line count
2. **Deleted files**: Remove entries for files that no longer exist
3. **Architecture changes**: Update the architecture section if you introduce new patterns, frameworks, or significant structural changes
4. **Build changes**: Update build commands if the build process changes
5. **New conventions**: If the user establishes a new coding convention during a session, add it to the appropriate conventions section
6. **Line count drift**: If a file's line count changes significantly (>50 lines), update the approximate count in the Key Files table

Do NOT update this file for minor edits, bug fixes, or changes that don't affect the documented architecture or conventions.
