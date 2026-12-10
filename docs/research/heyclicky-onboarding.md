# HeyClicky's first-run onboarding (reverse engineered)

Date: 2026-12-10. Source: HeyClicky **1.1.7** on Vamsi's Mac: `en.lproj/Localizable.strings` (all UI copy), strings from the app binary (source file names, analytics events, prompt text, the tutorial step enum), and the bundled videos. Confidence: **Confirmed** = copy or names seen directly. **Likely** = order or behavior inferred from names, events and copy, not traced in code.

## 1. Big picture

| Phase | Where it shows | Source files |
|---|---|---|
| 1. Intro video + "Meet HeyClicky" | Full-screen video, then a card | `OnboardingIntroLayout.swift`, `onboarding-intro-v2.mp4` (also streamed from Mux) |
| 2. Sign in | Card ("Sign in to get started"), Google/Supabase sign-in in the browser | `SupabaseAuthManager.swift` |
| 3. Permissions | Step rows "1 of N · title" plus a **floating guide that attaches to System Settings** | `PermissionFlowCoordinator.swift`, `PermissionGuideAssistant.swift`, `CompanionManager+PermissionFlow.swift` |
| 4. Language | "Choose the language you speak in" | — |
| 5. Tutorial (9 steps) | A **centered dark "tour card" panel** in the middle of the real screen, with drawings and the cursor acting on the real desktop around it | `OnboardingTutorialWindow.swift`, `CompanionManager+OnboardingTutorial.swift`, `OnboardingTutorialPerformanceViews.swift` |
| 6. Interview about you | Voice Q&A with thought bubbles (typing allowed) | `OnboardingInterviewPage.swift`, `InterviewThoughtBubbles.swift` |
| 7. Finale: drawn welcome + Home reveal | Drawing on the real screen, then the **notch opens on Home** and the starter Clickys are introduced | `CompanionManager+DrawnOnboardingTour.swift`, `CompanionManager+OnboardingStarterPlan.swift`, `IntroHatchFlightOverlay.swift`, `ClickyTourJobCards.swift` |
| (Paywall) | Video plus a paywall card | `paywall-intro-v2.mp4`, event `onboarding_paywall`. Where it sits in the flow is unconfirmed. |

The window type is **not a dropdown and not a normal app window**. It's an overlay-style tour: a dark card centered on screen, while HeyClicky draws on and acts on the user's actual desktop around it. The model is even told: "the highlight is NOT on your onboarding tour card (the centered dark panel visible in the screenshot)". The tour has **background music** (`ff.m4a`, "Turn tour music on/off"), step dots ("Step 3 of 9", "Go to step N"), and **"Skip demo"**. You can also skip by shaking the mouse (`onboarding_skipped_by_shake`), which triggers a win-back prompt.

## 2. Intro and sign-in (Likely order: video → card → sign-in → permissions)
- Analytics in order: `onboarding_started` → `onboarding_video_started` (Esc skips) → `onboarding_video_completed` → `pre_sign_in_intro` → … → `permission_flow_shown`.
- Card copy: **"Meet HeyClicky"** / "Sees your screen, talks back, runs your apps." / "Sign in to get started" / "Need permissions to get started." / "Let's start".
- Sign-in happens in the browser (Google; "Google sign-in was canceled. Try again when you're ready."). The sign-in card has a press-and-hold interaction (`signInCardPressAndHoldSawHover`).
- **Sign-in comes before the tutorial.** The drawing demo and the starter plan skip themselves when "signed-in session unavailable" or "not signed in". Sign-in before permissions is likely but not proven.

## 3. Permissions (Confirmed order: Microphone → Accessibility → Screen Recording → Screen Content)
Enum order in the binary: `microphone, accessibility, screenRecording, screenContent`. Each row shows "{n} of {total} · {title}", a one-line why, and a button.

| Permission | Why line (exact copy) | How it's granted |
|---|---|---|
| Microphone | "This lets me hear your voice." / "HeyClicky only listens while you hold the shortcut." | "Allow Microphone" → native prompt ("Click Allow in the Mac prompt."). If denied: "Open Microphone Settings", "Turn HeyClicky on in the Microphone list." |
| Accessibility | "This lets me work in any app." / "Let HeyClicky reach the controls you're already touching." / "Needed for focus tracking and handoff, not background watching." | "Grant Accessibility" → system alert → "Open System Settings". A **floating guide sticks to System Settings**: "I'm HeyClicky — drag me into the list above." / "Flip my toggle on." (drag-the-icon events: `permission_guide_drag_started/completed`) |
| Screen Recording | "I need screen share." / "I only see your screen when you press the hotkey." / "HeyClicky takes screenshots only during a help request." | Same guide pattern ("Drag me into the Screen Recording list"). It warns about the wrong list: "Drag into "Screen & System Audio Recording", not the audio-only list." |
| Screen Content | "Let HeyClicky take one test screenshot." / "You stay in control of which display gets shared." | macOS content-sharing picker ("Pick a display in the picker.") plus a test capture: "Checking that HeyClicky can see your screen…", which moves on by itself when the test works |

**Screen Recording restart:** "Mac can require a relaunch after you toggle Screen Recording on." → button **"Quit & Reopen HeyClicky"**. "This is the normal Mac handoff after the Screen Recording toggle flips on. HeyClicky will reopen automatically and continue the flow." If the alert was closed, the row "quietly switches to Open" so the user can retry. Recovery: "Already enabled in Settings? Reopen to apply it." Events: `permission_restart_required`, `permission_restart_tapped`, `permission_auto_probe_triggered` (it polls until the grant lands).

## 4. Language
"Choose the language you speak in" / "This is the language you speak in day-to-day." / "Any language you speak" / "More languages". Then: "press {shortcut} to introduce yourself in your language". Event: `onboarding_voice_language_chosen`.

## 5. Tutorial steps (Confirmed step names. Order is Likely: the enum as stored, read bottom to top)
Steps: `mic_check → speaker_check → voice_hello → draw_demo → draw_to_ask → text_mode → email_draft → clicky_interview → finale`. Each step is a card. Several are live model turns with a special note (`[Tutorial step] …`).

1. **mic_check**: "First, can I hear you?" / "Let me hear you" / "Say anything out loud. If the bars dance, your mic works. I hear best on built-in or wired mics: Bluetooth ones get flaky." Level meter. On success: "loud and clear ٩(◕‿◕)۶". Fix paths: "Your microphone is turned off.", "I can't hear you yet."
2. **speaker_check**: "Turn your sound on and tap the button below." / "You'd see me talking and hear nothing. One click fixes it before we start." It can fix the volume itself (`speaker_volume_fixed`): "much better. now you'll actually hear me ヽ(^o^)ノ"
3. **voice_hello** (first push-to-talk): "This is how you talk to me" / "Hold the keys down, say hi or tell me your name, then let go. I'm listening the whole time you hold them." Model note: reply warmly, "a LITTLE funny", greet them by name if given, **don't introduce yourself yet**. On screen: "nice to meet you (◠‿◠)".
4. **draw_demo**: "Next: draw on your screen" / "I see what you see. Hold the keys, ask, and watch your screen." The model is asked to "look around my screen and draw attention to something interesting", with a **required enclosing circle** placed **outside the tour card** (retries if it lands under the card). The user's line: "Explain what's on my screen".
5. **draw_to_ask**: "Circle anything, ask about it" / "Hold the keys, circle something on your screen with the cursor, and ask about it. Like this:" (demo video `clicky-spatial-demo.mp4`). Reply: "exactly. marked and understood (¬‿¬)".
6. **text_mode**: "Double-tap Ctrl and you can just talk to me ChatGPT style. But, just a note I use Claude in the background!" / "tap it twice, quickly" → "found it. that box is always a double-tap away ( ˘▽˘)". The first typed message gets a brief cheerful answer.
7. **email_draft** (screen dictation): "Next, screen dictation." / "I read what's on your screen and write the text for you, right at your cursor. Works anywhere." A fake email shows on screen ("You stole my Pokemon cards…" / "Bro you owe me $20."). The user says "Please write a reply to this email" → "Okay, let me read that. Oof, tricky one…" → "drafted from your screen (◠‿◠)" → "that works in every text field on your Mac". Plus "You can also dictate word-for-word" / "I type exactly what you say, clean it up, and instantly put it into any box."
   - **Drive demo** (`CompanionManager+OnboardingDrive.swift`, likely around here): "I can drive your computer too" / "Please drive my computer and make a list" / "Alright, I'm taking over your mouse now. Just watch me." / "First, I'll write you a little list." / "Now I'll tick off the first two." / "And the last one, the clicking." / "That was me on your mouse. Ask me to do it for you, in any app, and I will." Banner: "driving… press esc to take it back".
8. **clicky_interview**: see §6.
9. **finale**: see §7.

Interrupts during the tour: "sorry, let me finish the tour first. you can send this right after!" Skip: "Skip demo" → "my lord, are you sure?" / "you were destined for this onboarding. born for it. it won't disappoint you." [nah, i'm good] [fine, i'll keep going] → "skipped? very brave. god speed my friend. here if you need me, just press ctrl + option".

## 6. The interview about you (Confirmed)
- Opener: "I'm curious about you." / "Four quick questions about you, so I can make this whole thing actually useful for you." / "I'm totally just curious, I have four quick questions. What are you working on these days? What's your story?"
- The model asks **4 adaptive questions by voice**. You can type instead ("Not in the mood to talk? Type"), and you can skip by voice (`onboarding_interview_skipped_by_voice`). The built-in sample shows the pattern: what you do → what you're working toward → where it usually stalls → the part you keep putting off → "Got it, I've got a good picture of you. Setting up your space now."
- The answers feed the **starter plan** (server-built Clickys = agents) and the drawn welcome. "Setting up your space…" / "One moment, setting up your Clickys".

## 7. Finale and how it ends (Confirmed)
1. **Drawn welcome, "Here's how I'd help you"**: the user presses **Show me** ("click show me first, you can talk to me after <3"; the suggestion is "Show me how you'd help me"). About 12 spoken beats with drawing on the real screen:
   - beats 1–4, show off on what's actually there: `ring()` the app's window title ("Look, I can see you're in Claude, deep in a chat."), `trace()` around a real area, `connect()`/`point()` between real things, `highlight()` a real line of text ("so wherever you are, I can walk you through it");
   - beat 5: `startOver()` wipes it all: "Here's what that looks like in your week.";
   - beats 6–11: three `paper()` cards in a row, each a picture of a stuck moment from the interview: "Guide me through it", "Think it through with me", and "Ask me anything instead of ChatGPT" (often a 3D `figure()`);
   - beat 12: one warm line tying back to their goal, then "the drawing fades as soon as you [stop]".
2. "Voice, drawing, text mode, agents: you've seen it all. But, hey, can I show you one more thing?" → "There's one more thing..." → "Okay, check this out. So, I live in your Mac's notch. It looks like this."
3. **Home reveal in the notch** (a "hatch flight" animation to the notch): "Meet your Clickys." "Farza made {names}, which everyone starts with. Each Clicky is an AI agent with its own memory that does work for you on your Mac." "And I made N more just for you." One beat per Clicky (≤25 words each).
4. **Goodbye**, personal (their name, their goal): "All of this lives up here in your Mac's notch, so hover it any time. Wherever you are on your Mac, just hold Control and Option and talk to me. Good luck!" On screen, **the notch folds back up and the user's own desktop is what's left**. Then: "Try it out! Hover the notch at the top of your screen and you'll see me in my new home." / "that's it! i'm all yours now. hold ctrl + option and im here."
5. `clicky.onboarding.tutorialCompletedAt.v1` is set. The tour can be replayed (`onboarding_replayed`) or resumed from the notch.

## 8. Takeaways for Clicky's onboarding
- Every permission comes with a one-line *why*, plus a guide that **follows the user into System Settings** (drag the icon, flip the toggle), and a smooth **Quit & Reopen** for Screen Recording that resumes the flow.
- Teach by doing, one ability per step, each a real push-to-talk turn: hear you → hear me → say hi → watch me draw → you circle → type → dictate → (drive).
- Personal finish: a short interview, then a drawn "here's how I'd help *you*", then reveal where it lives, and end on the user's own desktop with the shortcut said out loud.
- The tone: lowercase kaomoji replies, a playful skip win-back, tour music.
