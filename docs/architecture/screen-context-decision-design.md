# Screen decision: send only the screens and windows a question needs

Date: 2026-12-07. Status: v1 built (no trained model), not yet tested on a Mac. Based on Clicky main @ 48b49d6 and the HeyClicky capture in `docs/research/heyclicky-screenshot-evidence/`.

Decided with Vamsi on 2026-12-07:
- A decision step sits in the middle from the start. For every question it decides: does it need the screen, how many screens, which screen, and which part.
- It must work on most Macs. Clicky's minimum is macOS 14.2, so Apple's Foundation model (macOS 26 + Apple Intelligence) is not the decider.
- Start with no training. Train Create ML classifiers only if the 40-question test shows too many misses.

## 1. Why

- **HeyClicky** uploads a JPEG of every display on every voice turn, even "Who is Virat Kohli?" (~94% of a 576 KB request), and sends full screens even when the user circled something.
- **Clicky main** did the same: every display, 1280 px, JPEG 0.8, captured after the transcript was final.
- Value, in order: privacy (unrelated screens and windows stay on the Mac), speed (less capture wait, fewer bytes, less image prefill), cost.

## 2. How a question flows (v1, built)

1. **Key release.** Clicky captures every display at up to 2048 px and lists the visible windows (app, title, frame, front-to-back order, which is the front app's top window, which is under the mouse, how much is covered). This runs while speech-to-text finishes. Nothing is uploaded yet.
2. **Rules** (instant):
   - "both / all / other / second / left / right screens or monitors" → every display.
   - An app named after "in / on / from / inside / my" ("what did Priya say in Slack") → that app's window, plus the cursor screen if the question also says "this" or "my screen".
   - "my screen", "the screen", "look at my", "can you see" → the cursor screen.
3. **Example phrases.** Apple's built-in sentence embedding (`NLEmbedding`, part of macOS) compares the question with ~15 example questions for each of `noScreen`, `cursorScreen`, `oneWindow`, `allScreens`, and picks the closest group (average of its 3 closest examples). If the question says "this", "these" or "here", `noScreen` isn't allowed.
4. **Which window.** Front app's top window +2, under the mouse +1. It must score at least 2 and beat the next window by 1. A window more than 30% covered by other windows isn't cropped; its whole display is sent instead.
5. **Send when unsure.** No screenshot only when `noScreen` wins by a margin of at least 0.03 (a starting value, tuned with the test). Anything unclear sends the cursor screen. If the embedding isn't available, the cursor screen is sent.
6. **Images.** Whole displays and window crops are sent at 1024 px on the long edge (was 1280). Crops keep their offset, so a `[POINT:x,y]` in a crop lands on the right spot.
7. **Recovery.** When less than every display was sent, the system prompt says what was sent and lets the model reply `[NEED_SCREEN]`. Clicky then resends every display from the same capture (one extra round trip, logged).
8. **Switch.** "Always send all my screens" in the panel restores the old behavior.
9. **Log.** One console line per question: decision, scores, decision and capture time, what was sent, KB.

## 3. Next steps

1. Build and try it on Vamsi's MacBook Air. Check the console line on a few plain, screen and window questions.
2. Experiment harness: a debug "replay" entry that takes typed text, a JSONL log per question, and the 40-question test (10 plain knowledge, 10 explicit screen, 10 implicit screen, 10 naming another app or display; one and two displays). Arms: HeyClicky, Clicky before (main), Clicky with the decision step.
3. Tune the 0.03 margin and the example phrases from the test.
4. If it still misses too often, train Create ML text classifiers (built-in BERT embeddings, macOS 14+) on ~500 generated, hand-checked questions. Later options: EmbeddingGemma 2 + SetFit or a MiniLM-size model exported to Core ML and ONNX (Windows).
5. When highlight to search ships, send a crop of the circled area plus a small full-screen view.

Pass bars for the test: at most 1 false skip or wrong crop in 40, no drop in correctness or pointing hits, image bytes down at least 70% overall, release to first audio no slower than main.

## 4. The pitch to Farza

"HeyClicky uploads every monitor on every question. Clicky decides on your Mac whether it needs your screen, which one, and which window, then sends only that. Here are the bytes, latency and accuracy before and after."
