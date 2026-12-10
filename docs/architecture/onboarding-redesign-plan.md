# Onboarding redesign: proposal (draft for Vamsi)

## What a new user sees today (main, 7e4c494)

1. Nothing opens. They have to find the menu bar icon; the 340 pt panel shows "Hi, this is Clicky", an author-voice paragraph ("If you are still sus, eh, I can't do much there champ") and four permission rows with Grant buttons. Screen Recording says "Quit and reopen after granting", and the user has to do that by hand.
2. An email field ("Drop your email to get started"). Analytics are off, so the email goes nowhere.
3. Start: Final Fantasy "Besaid" music plays (`ff.mp3`, copyrighted, can't ship), the cursor types "hey! i'm clicky".
4. Clicky takes a screenshot on its own and asks the model for something to point at. Two problems:
   - **For every new user it fails without saying anything.** The default provider is Sign in with ChatGPT, and nothing in setup asks them to sign in, so `makeChatProviderForCurrentSelection` throws `chatGPTNotSignedIn` and the demo just prints an error.
   - It contradicts the line right above it ("Clicky will only take a screenshot when you press the hot key") and our privacy pitch.
5. 12 s later: "press control + option and introduce yourself", gone after 10 s.

Also: the 330 MB voice model downloads silently on first launch, so the first answer can be slow with no explanation, and none of Clicky's standout features (circle to search, drawing, page tour, only sending needed screens, hidden secrets) are ever shown.

## Proposal

### Part 1: a welcome window (native SwiftUI, same light style as the panel)

Opens by itself on first launch, centered, about 560 x 420, translucent light material, Clicky blue as the only color, `ClickyPanelStyle` tokens, keycaps and cursor mark from the panel. One idea per page, one primary button, back link. No icon tiles, badges or gradients.

1. **Welcome.** The blue cursor mark flies in. "Clicky sees your screen when you ask, and talks you through it." Small line: "Free and open source. Your voice is understood and spoken on your Mac." Button: Get started.
2. **Where answers come from.** Big "Sign in with ChatGPT" (uses your Plus/Pro plan). Quiet "Use an API key instead" opens OpenAI / Claude / Gemini key fields (same Keychain storage as the panel). Shows "Signed in" when done. This fixes the silent failure.
3. **Permissions, one at a time.** Microphone, then Accessibility, then Screen Recording. Each gets one sentence on why, a Grant button, and a check that turns blue by itself (the existing permission polling). For Screen Recording, a "Restart Clicky" button relaunches the app and reopens the window on this same page (step saved in UserDefaults).
4. **Your screen stays yours.** Three plain lines: Clicky only looks when you hold the keys; it sends only the screens a question needs; passwords and codes are covered before anything leaves your Mac. The "Show what Clicky sends" choice sits here with its default.

A thin footer shows the voice download while it runs ("Getting Clicky's voice ready", progress if FluidAudio reports it, else a quiet spinner), so it's done by the time they talk.

### Part 2: hands-on practice on the real screen

The window closes and the cursor coaches them, with Kokoro voice and the bubble, one step at a time. Each step waits for the user to really do it; a small "Skip" in the bubble.

1. "Hold control + option and ask me anything." Keycaps next to the cursor. They ask, Clicky answers normally (with the sent-images strip, so they see what was sent).
2. "Now hold the keys and circle something on your screen, then ask about it." Circle to search.
3. Optional: "Open any web page and say: walk me through this page." Page tour.
4. Finish: Clicky draws a ring around its own menu bar icon (our drawing engine) and says "I live up here. Hold the keys anytime."

### Remove

Email field, `ff.mp3` music, the unasked screenshot demo, author-voice copy. "Replay intro" in the panel reopens the window. (Unused leftovers `steve.jpg`, `eshop.mp3`, `enter.mp3`, `codex-add-project.png` can go if Vamsi wants; nothing in the code uses them.)

### Why it helps the Farza pitch

The first minute is the demo. It shows the bring-your-own-plan sign-in, on-device voice, the privacy story, and the three standout features, all in the app's own UI, with no paid account.

## Changes after mapping HeyClicky (research/heyclicky-onboarding.md)

HeyClicky's order: intro video, "Meet HeyClicky" card, sign-in, permissions, language, a 9-step hands-on tutorial, a 4-question spoken interview, then a drawn "here's how I'd help you" finale that ends in the notch. Its tutorial lives in one **centered tour card over the real desktop** (step dots, Skip), while drawings and answers happen on the screen around it. What we take, and what we do differently:

- **Same frame, light style.** Instead of a normal window that closes before practice, use one centered light card (step dots "2 of 7", Skip, back). Setup pages and the practice steps both live in it, and the practice happens on the real screen around it. Clicky's drawing prompt is told to keep marks off the card (HeyClicky does the same).
- **Sign-in before permissions and practice**, as HeyClicky does (its demos skip themselves when signed out).
- **Permissions: four steps, each with one why line**: Microphone, Accessibility, Screen Recording, then a one-time test screenshot ("Checking that Clicky can see your screen", moves on by itself). Screen Recording gets "Quit and reopen Clicky", which relaunches and resumes on the same step. HeyClicky's floating guide that sticks to System Settings ("drag me into the list") is the nicest part; proposed as a second pass, not v1.
- **Practice steps** (each a real push-to-talk turn): mic check with a level meter, sound check, "hold the keys and say hi", watch Clicky draw on your screen, circle something and ask, then (Clicky only) a page tour. We skip HeyClicky's typed chat, dictation, drive and interview steps, since Clicky has none of those yet.
- **Privacy page stays**: HeyClicky has no such step, and it's our pitch. During the first practice turn the sent-images strip shows exactly what went out.
- **Ending**: Clicky rings its menu bar icon and says "I live up here. Hold control and option anytime", leaving the user on their own desktop (HeyClicky ends the same way, in the notch).
- **Tone**: plain and friendly, no kaomoji or "my lord, are you sure?" skip jokes. HeyClicky plays tour music too (`ff.m4a`); ours is a Final Fantasy track we can't ship, so no music in v1.

## The show-off moment (Vamsi, 2026-12-10)

Right after the last permission, before the practice steps, Clicky performs for about 30 seconds on the user's real screen, voice and drawing in step, so the first impression is "wow". Card says "Watch what I can do" with one button, Show me (the screenshot is taken only after that press, which keeps the privacy promise).

Beats, written live by the model from one screenshot of the cursor screen through a fixed choreography prompt, played by the existing drawing conductor:
1. Rings the app or page title with a label ("your portfolio"): "I can see you're on your portfolio."
2. Highlights and underlines a real line of text, then a note types itself out letter by letter beside it (`write`).
3. Spotlight dims everything but one control; the cursor flies there and snaps to the exact button (precise pointing) with an arrow and label.
4. `clear()`, then three sticky notes pop in, one per ability (ask about your screen, circle to look it up, page tours), each ticked with a green check.
5. "Your turn. Hold control and option." Hands off to the practice card.

If the model or capture fails, a built-in script plays the same beats on a blank area with no screen reading, so the moment never fails silently like today's demo. Optional extra if a browser page is open: a two-screen mini page tour (scroll down, circle, scroll back).

## Open choices

- Welcome window (recommended) vs keep setup inside the menu panel, restyled.
- HeyClicky reference: its onboarding is being mapped in the Reverse engineer HeyClicky thread (welcome tour, short spoken interview about you). Details will be folded in before building.
