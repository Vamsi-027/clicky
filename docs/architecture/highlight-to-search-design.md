# Highlight to search (built)

Hold Ctrl+Option, move the mouse around or under the thing you mean (no click), ask, let go. Clicky answers about exactly that thing and searches the web when the answer needs current facts.

## How it works

1. **Trail.** While the shortcut is held, `ScreenHighlightGestureRecorder` reads the mouse position 60 times a second and the overlay draws a blue line along it. A pause longer than 0.4 s starts a new stroke. If the trail is shorter than 60 points, it was a normal question and nothing changes.
2. **Sentence.** On release, `ScreenHighlightGestureDescriber` turns the strokes into one sentence for the model, for example "While asking, the user circled the top-right area, pausing about 1.2s on the top-right. Treat this as exactly what they are pointing at." Shapes: circle, scribble, line. Places: a 3×3 grid of the display.
3. **Text under the mark.** Right at release (before the user moves on), `ScreenHighlightTextReader` asks macOS Accessibility for the elements at about 12 points on the trail plus a 5×5 grid over the marked area: their value or the line of text under the point, titles, descriptions and link URLs. It stops after 0.3 s or 1500 characters. If that finds under 20 characters (images, video, canvases, some web pages), Apple's on-device text recognition reads the close-up instead.
4. **Images.** Only the marked display is sent, with the trail drawn into the screenshot, plus a full-resolution close-up of the marked area (15% padding, at least 240 points) without the trail. With "Always send all my screens" on, every display is sent plus the close-up.
5. **Question.** The sentence and the text are added to the question under `[highlight]`, a system note explains the mark, and the provider's own web search tool is turned on: OpenAI / ChatGPT plan `web_search`, Claude `web_search_20260318` (at most 3 searches), Gemini `google_search`. The search runs on the provider's servers. If a request with web search fails before any text arrives (for example a plan or workspace that doesn't allow it), Clicky asks once more without it.
6. **After.** On screen the trail is a fading paint tail: each piece fades out 0.7 s after it is drawn, so the mark never stays up, during or after the gesture. The full mark is still drawn into the screenshot the model sees. Pointing works on either image.

## Compared with HeyClicky

| | HeyClicky | Clicky |
|---|---|---|
| Gesture | Ctrl+Option + move mouse | Same |
| Images sent | Every display in full, trail burned in, no crop | Only the marked display with the trail, plus a sharp close-up |
| Text under the mark | Accessibility only | Accessibility, then on-device OCR when that is empty |
| Web search | Server-side tool on their backend | The user's own provider's web search tool |

## Console lines to look for

- `🖍️ Highlight: While asking, the user circled …`
- `🖍️ Highlight text: 4 accessibility item(s), 212 characters` (or `… line(s) recognized in the close-up`)
- `🖼️ Screen decision … rule: highlight → display 1 + highlight close-up …`
- `🌐 … image(s), web search on`
- `🔎 Request with web search failed (…); asking again without web search` if the provider refused web search

## Known limits

- Moving the mouse more than 60 points while asking a normal question also counts as a highlight (HeyClicky behaves the same way).
