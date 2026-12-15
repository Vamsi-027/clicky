# Teach me anything: Clicky's teaching architecture after Skydive

> Living version with diagrams: https://claude.ai/artifact/Fta3wTviWAsxnmGLH7tJya (the two diagrams are described in text here).

Dec 15, 2026 · Vamsi Cheruku

## Summary

"Teach me" should work for any request, even a task nobody has recorded, in any app or website, and even for a skill that isn't a sequence of clicks. To make that work, Clicky first turns the request into a **checked lesson plan** (a "skill file"). Then a **teaching runtime** on the Mac watches the learner do the work and steps in only when they need help. Skydive's answer to "show me" is to do the task while you watch. Clicky's answer is to have you do it while it watches, so that tomorrow you can do it without help.

Four new pieces turn today's features into a teacher for anything:

1. **The Teach compiler.** One strong model call turns "teach me X" into a skill file: a goal, steps that name real controls (menu paths, button names) instead of pixels, a check for each step, a hint ladder, common mistakes, a quiz and a "try it on your own" task. Before teaching starts, Clicky checks every step against the live app. It can read the whole menu bar through Accessibility without opening a menu. Steps it can't confirm fall back to today's look-and-guide walkthrough. Know-how comes from the best source available: your own Show me once recordings, a shared skill, the app's menus and help, web docs or tutorial videos, and the model's own knowledge last.
2. **A teaching runtime.** It follows the "I do, we do, you do" pattern: Clicky shows, then guides, then watches you try. It picks where to start from what you already know. Instead of streaming video, it follows the app's own Accessibility events (focus changed, value changed, menu opened, window created) together with your clicks and key presses. Each step's check is judged on the Mac in well under a second. The cloud model is called only when something unexpected happens.
3. **One shared screen map, two equal ways to see.** Clicky currently reads Accessibility in eight separate places. Those become one `ScreenMap` service built from Accessibility and from pixels (Vision text, panel layout, learned pictures) as equals, one "UI address" format with visual clues, and one resolver chain that tries the cheapest clue first and the model last. Apps that draw their own interface, like DaVinci Resolve, Blender or games, get the same lessons, checks and hints as Numbers.
4. **Learner memory and sharing.** Mastery and review dates per skill stay on the Mac. A `.clickyskill` file is an Agent Skills folder (the open SKILL.md format that ChatGPT, Cursor and VS Code already read), so a lesson can be shared.

**Build first:** a demo slice of about four days that shows teaching a task Clicky has never seen, with Watch me try and a next-day "try it alone" check. It reuses the click-along engine, the replay locator and precise pointing. The headline number is hints needed on the second run. The second demo is "Do it, then teach me": Clicky does a task (Skydive's strength) and then turns its own action log into a 90-second lesson.

## What Skydive changes

Skydive, launched on Dec 14, 2026, makes "do it for me" fast and good. Clicky can't win on doing, so it should win on learning, on privacy and on reach.

| | Skydive (OpenAI) | What it means for teaching |
| --- | --- | --- |
| How it sees | Streams live video of the whole desktop plus raw mic audio into GPT-6.1 Terra | It always sees the screen, but at the cost of sending everything, all the time |
| What it does | Operates the Mac itself. It often starts the first step while you are still talking | When the AI does the work, you don't build the skill |
| Teaching | Overlays text and drawings. OpenAI's example: it teaches layer masks and "circles where on the screen you should click" | It can point, but nothing in the launch says it checks your work, remembers what you learned or brings you back for practice |
| Memory and skills | The launch page says nothing about saved skills or learning progress | No way to teach a skill once and share it |
| Speed | 17x faster reactions than ChatGPT's old computer use (26x on Fastest). OSWorld tasks take about 2 minutes instead of 11 | The bar for latency is now "feels live" |
| Access | ChatGPT Pro (100 / 200 / 500) and Business Premium. Mac only. Not in the EEA, UK or Switzerland | Most learners (students, beginners, people on Windows, people in Europe) are left out |
| Limits | Uses the plan's allowance. Pro 100 gets about 5 hours a week; Fastest on Pro 500 only 2.7 hours | Long lessons on Skydive use up the allowance quickly |

**Why teaching is a real gap, not a slogan.** Anthropic ran a randomized trial with 52 junior engineers learning a new library (Jan 2026). The group that used AI scored 17% lower on a quiz afterwards (50% vs 67%, Cohen's d = 0.74). The biggest drop was in debugging. People who handed the work to the AI ("AI delegation") averaged about 39%. People who asked conceptual questions and fixed errors themselves kept most of the learning (about 65%). Skydive's default is delegation. A teacher's default should be the opposite.

**What the research on GUI agents adds.** Recent agent papers show that tutorials become reliable skills once they are written as structured steps *and checked by replaying them in the real app*. TutorialGUI more than doubled GPT-5.5's success on scientific apps, from 19.9% to 48.2%, with replay-verified skills. T2T turned 17,000 tutorial videos covering 5,696 apps into step-by-step trajectories. Clicky can apply the same idea to teaching people instead of agents. Its Teach compiler writes the steps, then checks them against the live app before the learner sees them.

## What Clicky has today

Clicky already has a tutor's eyes, hands and voice. What it lacks is a plan, a judge and a memory. The audit below covers main (`d67df7e`) plus the open PRs that matter here: 33 (do it for me), 36 (your tasks list) and 37 (typed questions and chat history).

| Piece (file) | What it does now | Keep for teaching | Gap for "teach me anything" |
| --- | --- | --- | --- |
| Click-along walkthrough (`ClickAlongWalkthrough.swift`, 585 lines) | The model rings one control with `target()`. A listen-only monitor checks whether the click hit it (12 pt slack, or the control under the click). Then a fresh screenshot of the cursor's display goes to the model for the next step. Caps: 25 steps, a nudge after 90 s | Hit test, voice commands ("next", "stop"), the guide-back message after a wrong click | No plan: the model starts again from a screenshot after **every** click (about 2 to 3 s and one vision call per step). "Done" is whatever the model says. It always gives the answer (rings the target) and never lets you try. Starts only when the model happens to write `target()` |
| Watch me do this (`TaskRecorder.swift` 1,241, `TaskRecording.swift` 1,004) | Records clicks with rich targets: role, name, AXIdentifier, path from the window, the label beside the control, frame, a click picture, what happened after the click, held keys, menu choices, drags and scrolls. Typed text is never kept. A text-only model call tidies up the steps | The best "UI address" in the codebase, and the privacy rules | Only covers tasks someone has recorded. Steps have no success check and no hints |
| Replay (`TaskReplay.swift` 1,157, `ReplayVisualLocator.swift` 498) | Finds the recorded control: Accessibility scoring (55 points to accept), then Vision text, then picture matching (score of 0.8), then the model. Rings it and waits. After a click it checks for a menu, a new window or another app in front | The whole resolver chain and the after-click check, which is the seed of a real check engine | Always gives full help. No fading, no try-it-yourself, no mastery |
| Drawing (`ScreenDrawingScript.swift` 630, `ScreenDrawingConductor.swift` 807) | Lines are parsed, never run, and timed to Kokoro sentences. Marks include ring, arrow, write, sticky, spotlight, check/cross, plus `target` / `waitForUser` / `done` | The way the model "acts" during a lesson (show, hint, praise) | Coordinates are screenshot pixels. No teaching lines (hint level, check, note about the learner) |
| Precise pointing (`PrecisePointingSnapper.swift` 263) | Snaps the model's spot to the nearest real control through Accessibility | Exact rings on any native control | Only repairs pixel guesses; it can't find a control by name |
| Page tour (`PageTour.swift` 867) | Reads a whole web page by scrolling, with scroll fingerprints, then explains it with `scrollTo(n)` | Teaching from long pages and docs | Explains in one direction only; never asks the learner anything |
| Screen decision (`ScreenContextDecider.swift` 516) | On-device choice per question: no image, the cursor's screen, one window or all screens | Keeps lesson turns cheap and private | Decides per question; doesn't know which app the lesson is in |
| Do it for me (PR 33: `ComputerActions.swift`, `ComputerActionPerformer.swift`) | A numbered Accessibility outline of the front window plus the menu bar titles. The model writes `click(n)` / `type` / `press` lines | A list of exactly which controls it used: a lesson waiting to be written | Opposite of learning if it is the default |
| Memory (`CompanionManager.swift`) | Last 10 exchanges in memory. PR 37 saves chat history as JSON | — | No learner profile, no skill records, no review dates |

### Six structural findings

1. **Nobody listens to the app itself.** There is no `AXObserver` anywhere in the code. Everything learns about the screen by polling Accessibility or by taking screenshots. AXObserver notifications (focus changed, value changed, menu opened, window created) are the Mac's own record of what the user just did. They are free, instant and never leave the Mac: the local answer to Skydive's video stream.
2. **Eight separate Accessibility readers.** `RecordedControlReader`, `PrecisePointingSnapper`, `ReplayTargetLocator`, `SelectedItemLocator`, `SensitiveAccessibilityFieldFinder`, `AccessibilityElementReading` / `BrowserTabAddressReader`, `ScreenHighlightTextReader`, `PageAreaFinder`, plus PR 33's performer and the onboarding's `SystemSettingsAppSwitchFinder`. Each has its own timeouts, role lists and ways of naming controls. Teaching needs one.
3. **Three different ways to name a control.** Recordings use `RecordedControlTarget`. Do it for me uses outline numbers. Walkthroughs and drawing use screenshot pixels. A lesson plan can't move between features until they share one address format.
4. **Nothing checks success.** A walkthrough ends when the model says `done`. Replay checks only that "a menu opened". No feature can answer "is there now a pivot table?" or "is the file saved as PNG?".
5. **Modes are scattered across a 4,404-line manager.** `activeClickAlongWalkthrough`, `activeTaskReplay`, `activeTaskRecorder`, onboarding and PR 33's run each have their own optional state and routing for push-to-talk, Escape and the hotkey. Adding a lesson as yet another optional would make this worse.
6. **"Teach me" isn't a request type.** The only teaching phrase the code knows is "let me teach you how", which starts a recording. Teaching happens only when the model decides to answer with `target()`. Clicky has no way to tell "show me", "do it" and "teach me" apart, so it can't choose the right kind of help.

## Design principles

If Anthropic had to ship the best "teach me" against Skydive, it would compete on what a teacher is judged by: whether the person can do the thing tomorrow without help. These seven rules shape every choice below.

1. **Judge success by learning, not by the task getting done.** The product's number is "did it alone the next day", not "task completed". Delegation is a choice the learner makes ("just do it"), never the default.
2. **Plan once, judge on the Mac, call the cloud only for surprises.** One planning call writes the lesson, including the hints. Every click after that is judged on the Mac in under a second. The model is called on events (start, stuck, off plan, finish), never on a timer and never once per click.
3. **Ground every step in the real app.** Steps name real controls (menu path, name, identifier) and are checked against the live app before they are taught. When Clicky can't confirm a step, it says so and looks together with the learner instead of guessing. A wrong instruction costs a teacher more trust than a slow one.
4. **Give the least help that works.** Show, then guide, then watch, then hint one rung at a time. The rung that worked is recorded. Next time Clicky starts one rung lower.
5. **Check understanding by doing, not by asking "got it?"** Checks are small find-it and do-it tasks on the real screen, plus a predict or explain-back question for concepts.
6. **Watch locally, send little, and say what is watched.** Watching runs only inside a lesson the learner started, with a visible pill. It uses Accessibility events where the app has them and, in every app, a low-rate capture of the lesson window that stays in memory: frames are never saved and never uploaded, and capture stops when the lesson ends. Typed text is never kept. The existing screen gate, never-send list, secret hiding and sent-images strip still apply to every image that leaves the Mac.
7. **Use open formats and any model.** Skill files are Agent Skills folders. Any provider can run a lesson (ChatGPT plan, OpenAI, Claude, Gemini key), and on-device voice keeps listening time free.

## Architecture

The design adds one loop on top of what exists. A request becomes a skill file. A teaching session runs that file against the live app. The learner's results update their memory. Clicky's existing features stay where they are, as the session's outputs.

*Diagram (in the living doc): Request router → Teach compiler ← Know-how sources; the compiler writes to the Skill library, which feeds the Teaching session; the screen map and event stream (Accessibility plus Vision text and pixels) verifies compiled steps and feeds the session its events; the session sends results to the Learner store and reads where to start from it; the session drives the existing outputs.*

The six parts:

| Part | Job | New or reused |
| --- | --- | --- |
| **Request router** | Tells "teach me", "show me", "do it" and plain questions apart, then picks the skill kind (procedural, fluency, concept, judgement, troubleshooting, project) | New `TeachRequestDetector` (word rules, then the model's `[TEACH]` tag), like PR 33's `[DO_IT]` |
| **Teach compiler** | Gathers know-how, writes the skill file with one strong model call, verifies each step against the live app and repairs what fails | New. Reuses the replay locator, the menu reading from PR 33 and the web search path from PR 38 |
| **Skill library** | Saved skills: your recordings, lessons compiled before, shared `.clickyskill` files, harvested app packs | Grows out of `SavedTaskLibrary` and PR 36's tasks list |
| **Screen map and event stream** | One screen map from Accessibility and pixels (Vision text, panels, learned pictures), one UI address format with visual clues, one resolver chain, plus a live event stream (AXObserver notifications where the app has them, pixel change and text events in every app, clicks, key kinds, scrolls, app and window changes) | New service built from the eight existing readers, the recorder's monitors and the Vision code from auto-hide and replay |
| **Teaching session** | Runs the lesson: tutor policy (which move next), check engine (has this step happened?), stuck detector, hint ladder, lesson pill | New. Drives the existing click-along engine, drawing conductor and voice |
| **Learner store** | Profile, skill mastery, FSRS review dates, mistakes, hint levels, event log, all on the Mac | New, SQLite in Application Support |

Outputs stay as they are: Kokoro voice, the drawing conductor, the blue cursor with precise pointing, the sent-images strip and the panel. Every image that leaves the Mac still goes through the screen decision, never-send list and secret hiding.

## The Teach compiler

The compiler is what makes "any task" possible: it turns a sentence into a lesson the Mac can check, in about 3 seconds before the first spoken line. It runs in six stages.

1. **Read the request.** On-device rules pull out the verb ("teach me", "how do I", "I want to learn", "help me get better at"), the app (front app, or one the learner names) and the goal. The router picks a skill kind. If unsure, it asks the model in the same call as the compile.
2. **Look up what Clicky already knows.** In this order: a skill already in the library for this app and goal (word and `NLEmbedding` match, as the screen decision does today); the learner's own recordings; the learner's record for related skills (so it skips what they know).
3. **Gather know-how, cheapest first.** Each source is used only when the one before it isn't enough.

| Source | What it gives | Cost | Trust |
| --- | --- | --- | --- |
| Your own Show me once recording | The exact path, controls and end state, on your Mac | Free, local | Highest |
| A shared `.clickyskill` (team, teacher, community) | Steps, checks, hints someone else verified | Free, local file | High, if verified on this app version |
| Live app harvest | Every menu item with its path, shortcut and enabled state, read through Accessibility without opening menus; the front window's outline (PR 33) | Under 1 s, local | High for *what exists*, says nothing about *why* |
| The app's own help | Local help books inside the app bundle; public docs for web apps | Local index, or one web search | Medium to high |
| Tutorial videos | A transcript and key frames turned into steps, the way T2T does it | One extra model call; later phase | Medium |
| The model's own knowledge | Everything else | In the compile call | Lowest; always verified |

4. **Compile.** One call to the strongest model the learner's provider offers (for example Claude Opus 5.5 with a Claude key). It gets the goal, the gathered snippets, a short menu excerpt, one screenshot of the lesson's window, and the learner summary. It returns a skill file as JSON lines, streamed so that step 1 and its spoken intro arrive first. Clicky starts talking while the later steps are still being written.
5. **Verify against the live app.** For each step, the resolver tries to find its control: menu path in the harvested menu bar, or name, identifier and role in the window outline, then Vision text. Each step is marked *verified* (found now), *expected* (will appear after an earlier step, such as an item inside a dialog) or *unknown*. If a menu path doesn't exist (the model remembered an older version of the app), one repair call gets the real menu tree for that area. Unknown steps are taught in today's look-and-guide mode: a fresh screenshot, and the model rings what it sees.
6. **Learn from the run.** After the lesson, the path the learner actually took (real controls, real end state) is written back into the skill file. The next lesson for the same skill starts fully verified and needs no compile call. Every lesson makes the library better, the same replay-to-verify loop that more than doubled agent success in TutorialGUI.

Two more inputs feed the same compiler. **"Do it, then teach me"**: PR 33's run log already names every control by outline number, so it converts into a verified skill file without a model call. **"Watch me do this"**: a recording converts the same way, and the model only adds hints, mistakes and checks.

## The skill file

A skill file is the one format every part shares. The compiler writes it, recordings and do-it runs convert into it, the runtime plays it, and people share it. It is plain JSON with a schema version, so a future Windows app or a browser extension can play the same file.

### Example (shortened)

This example only shows the format. The real menu names and controls come from the harvest at compile time.

```json
{
  "schema": 1,
  "id": "numbers.conditional-highlight",
  "title": "Turn big sales green in Numbers",
  "kind": "procedural",
  "app": { "bundleId": "com.apple.iWork.Numbers", "versionSeen": "14.4" },
  "goal": "Every sale over 500 turns green on its own",
  "prerequisites": ["numbers.select-cells"],
  "concepts": [{ "id": "rule", "say": "a rule is a test each cell runs every time its value changes" }],
  "steps": [
    {
      "id": "s1", "say": "select the sales column",
      "target": { "role": "AXCell", "anchorLabel": "Sales", "kind": "columnHeader" },
      "done": { "selection": { "column": "Sales" } },
      "hints": ["which cells should change colour?", "frame:table", "the sales column header", "ring:target"],
      "mistakes": [{ "when": { "clicked": { "name": "Sort" } }, "say": "that's sort; we want the column itself" }],
      "status": "verified"
    },
    {
      "id": "s2", "say": "open conditional highlighting",
      "target": { "menuPath": ["Format", "Conditional Highlighting…"] },
      "done": { "windowOrPanelAppeared": { "nameContains": "Conditional Highlighting" } },
      "hints": ["colour rules live with the formatting tools", "frame:menu:Format", "Format, then Conditional Highlighting", "ring:target"],
      "status": "verified"
    }
  ],
  "finished": { "all": [{ "exists": { "role": "AXStaticText", "nameContains": "Greater than" } }, { "judge": "cells over 500 are green" }] },
  "checks": [
    { "kind": "find", "ask": "click where you'd change the green to blue", "answer": { "nameContains": "Text Color" } },
    { "kind": "predict", "ask": "what happens if a sale changes from 400 to 600?", "rubric": "turns green by itself" }
  ],
  "tryAlone": { "say": "now make costs over 1,000 turn red on the Costs sheet" },
  "provenance": [{ "source": "appHarvest" }, { "source": "model", "model": "claude-opus-5-5" }],
  "verifiedOn": { "appVersion": "14.4", "date": "2026-12-15" }
}
```

### UI addresses

A step's `target` is a **UI address**: every clue Clicky has about one control, so it can be found again after the window moves, the app updates or the language changes. It merges today's `RecordedControlTarget`, PR 33's outline numbers and drawing's pixels.

| Clue | Example | Comes from | Resolved by |
| --- | --- | --- | --- |
| Menu path | `Format › Conditional Highlighting…` | Harvest, recording | The menu bar through Accessibility, no clicking |
| Stable identifier | `AXIdentifier = "saveButton"` | Recording, outline | Accessibility (already the top score in `ReplayTargetScoring`) |
| Role and name | button "Share" | Everything | Accessibility |
| Label beside it | the field next to "File name" | Recording | Accessibility (`anchorLabelText`) |
| Path from the window | window › toolbar › group 2 › button 3 | Recording | Accessibility |
| Spot in the window | 82% across, 6% down | Recording, screenshot | Geometry |
| Text on it | "Insert" | OCR, model | Vision text |
| Picture | a 140 x 70 pt patch | Recording | `TemplateMatcher` |
| Pixels | (812, 44) in screenshot 1 | Model | `PrecisePointingSnapper`, then the model |

The resolver tries clues from top to bottom and stops at the first confident match. This is today's replay chain, generalized, and every feature uses it.

### Checks

A check is a small test the Mac can answer by itself. The compiler writes them; the runtime re-evaluates them whenever an event arrives.

| Check | Answers | How the Mac knows |
| --- | --- | --- |
| `clicked`, `menuChosen`, `pressed` | Did they do this action? | Event stream (clicks, menu choices, shortcut kinds) |
| `exists`, `gone`, `focused`, `selected`, `checked` | Is this control there, active or ticked? | Accessibility query on the resolved address |
| `value` (equals, contains, more than) | Is the font 14? Is the field filled in? | Accessibility value (never kept or uploaded, only compared) |
| `windowOrPanelAppeared`, `frontApp`, `windowTitle`, `url` | Did the dialog open? Are they on the right page? | Window list, Accessibility, browser address (`BrowserTabAddressReader`) |
| `fileExists` | Was `photo.png` saved after the lesson started? | File system, only in folders the learner allows |
| `textOnScreen` | Does "Total" now appear in the sheet? | Vision text on the lesson window, on the Mac |
| `pixelsChanged` | Did the canvas change in this area? | Local frame difference, for canvas apps |
| `judge` | Anything else ("is the background blurred?") | One screenshot to the model: last resort, through the usual screen gate |

Checks can be combined with `all`, `any` and `not`. A step can have more than one accepted way to finish ("Format menu **or** the toolbar button **or** the shortcut"), so a learner who finds another route is praised, not corrected.

### The `.clickyskill` package

A shareable skill is a folder in the Agent Skills format: a `SKILL.md` that a person (or any agent that reads Agent Skills) can read as a normal how-to, `skill.json` (the file above) and `pictures/` (click pictures, with the Vision secret check run and never-send windows left out before export). Over 70 agent platforms already read SKILL.md, including ChatGPT, Cursor, GitHub Copilot and VS Code. A Clicky lesson is therefore also documentation that other tools can use.

## The teaching runtime

A `TeachingSession` plays one skill file. It owns the goal, the current step, the help level and the learner's record. It calls the existing features as its tools. All judging happens on the Mac; the cloud model writes words, not decisions.

### Moves and where to start

| Move | What Clicky does | When the policy picks it |
| --- | --- | --- |
| Orient | One sentence: the goal and why it helps, tied to the learner's own file | Always first |
| Show ("I do") | Draws the path on the real UI with voice, or replays a recording step by step. Clicky never clicks unless asked | New skill, or the learner asks "show me first" |
| Guide ("we do") | Rings each control and waits for the click: today's click-along, but from the plan, so no screenshot per step | Shaky skill, or first time after Show |
| Watch me try ("you do") | States only the goal and watches quietly. Hints come only when stuck | Skill seen before, or after Guide in the same lesson |
| Check | One to three find-it, do-it, predict or explain-back items | After the learner finishes |
| Try alone | The `tryAlone` task, in another file or the next day, with no help unless asked | Same lesson for fast learners; otherwise offered the next day |
| Close | What they did well, the one thing to remember, when Clicky will check back | Always last |

The policy reads the skill record (mastery 0 to 1, lowest hint rung that worked last time, mistakes) and enters at the right move. A new skill starts at Show. A skill done with a rung 1 hint starts at Watch me try. A skill done alone twice goes straight to the next skill or a harder version. The learner can always say "just show me", "let me try" or "I know this", and that wins.

### Watch me try, step by step

1. Clicky says the goal, shows the lesson pill (goal, step 2 of 5, Hint, Show me, Stop) and starts the event stream for the lesson's app.
2. Each event (a click on a named control, a menu choice, a value change, a new window) is checked against the current step's `done` check, its accepted alternatives and its known `mistakes`, on the Mac, in about 100 ms.
3. **Progress:** quiet, or a short "nice" at milestones (pre-synthesized, so it plays instantly).
4. **Known mistake:** says the mistake's line right away ("that's sort; we want the column itself").
5. **Stuck:** climbs one hint rung (below). Hints were written at compile time and their audio is prepared while the learner works, so a hint plays within 0.5 s.
6. **Somewhere the plan didn't expect** (a dialog the plan never mentioned, another app): only now does Clicky send a fresh look to the model, through the screen gate with secrets covered, and the model returns either a repaired step or "guide back" lines.
7. **Done:** the step's check passes. Clicky moves on, and records the lowest rung used, the time taken and any mistakes.

### Hint ladder

| Rung | Clicky's help | Plays from |
| --- | --- | --- |
| 0 | Silence; keeps watching | — |
| 1 | A nudge toward the idea ("colour rules live with the formatting tools") | Skill file |
| 2 | Frames the area (a dashed `frame` around the toolbar or the menu) | Skill file + resolver |
| 3 | Names the control ("Format, then Conditional Highlighting") | Skill file |
| 4 | Rings the exact control (today's `target`) | Resolver + precise pointing |
| 5 | Shows by doing: with the learner's yes, Clicky does this one step (PR 33's loop), undoes it if possible, and asks them to do it again | Do it for me |

### When is someone stuck?

The `StuckDetector` uses signals the Mac already sees: no progress for a while (starts at 12 s, adapts to the learner's pace), two wrong clicks in a row, opening and closing the same menu, undo loops, the pointer wandering over menus without choosing, or the learner saying "I'm stuck", "where is it", "help". It starts conservative (few false alarms) and is tuned on recorded attempts (see TeachBench).

### Watching without video

`AppEventStream` combines what Clicky already watches in two features with what the app announces itself:

- The global mouse and key monitors from `TaskRecorder` and `ClickAlongWalkthrough`. Key kinds only, never typed text.
- New: an `AXObserver` on the lesson app for focus changes, value changes, selection changes, menus opened and closed, windows and sheets created, and title changes. These are instant, local and named ("value of 'Font Size' changed").
- In every app, Accessibility or not: a low-rate `SCStream` of the lesson window kept in memory, turning tile changes into change events and Vision text on changed tiles into `textAppeared` and `textChanged` events (see "Any app: two equal ways to see"). Frames are never written to disk and never uploaded.

Skydive gets its speed by streaming video to the cloud. Clicky gets the same "it saw that" feel by listening to the app on the Mac, where reacting to an event costs nothing.

### Calls and speed per lesson (estimates)

| | Today's walkthrough | Teaching runtime |
| --- | --- | --- |
| Model calls for an 8-step task, on plan | About 9, each with a screenshot | 1 compile + 1 close (0 when the skill is already in the library) |
| Wait after each click | About 2 to 3 s (screenshot, upload, model) | About 0.1 s on plan |
| Hint after stuck | A new model call | Under 0.5 s, pre-written |
| Off plan | Same as every step | One fresh look, only then |

## Any app: two equal ways to see

Clicky must teach in DaVinci Resolve, Blender, Figma, Unity, games and Electron apps as well as it teaches in Numbers. Many of those apps draw their own interface, so Accessibility sees little or nothing inside the window. In this design, pixels are a full path of their own, not a fallback: every part (addresses, events, checks, hints, the compiler) works both from Accessibility and from what is visible on screen. When an app offers both, Clicky uses both.

### What works in every app, with no Accessibility at all

| Signal | Works in every app? | What it gives a lesson | Already in Clicky |
| --- | --- | --- | --- |
| Mouse and keys (listen-only event tap) | Yes | Every click with its spot, drags, scrolls, shortcuts by key (never typed text) | Yes, recorder and walkthrough monitors |
| The window list | Yes | New dialogs, panels that open as windows, the front app, window titles | Yes (`OnScreenWindowList`) |
| The macOS menu bar | Most apps, including many cross-platform ones that use the native bar | Every menu item and its shortcut | Partly (PR 33 reads menu titles) |
| Screen pixels of the lesson window | Yes | What changed after each action, and where | Capture yes; change detection is new |
| Vision text recognition (on the Mac) | Yes | Labels, panel titles, values like "Zoom 1.200", timecode | Yes (auto-hide, highlight, replay) |
| Picture matching | Yes | Finds an icon seen before, in milliseconds | Yes (`TemplateMatcher`) |
| A local UI grounding model (optional download) | Yes | "Where is the keyframe button next to Zoom?" with no upload | New |
| The cloud model with a cropped image | Yes | The hard cases; the answer is cached as a picture so it isn't asked twice | Yes (walkthrough path), crop and cache are new |

### The capability probe

When a lesson starts, a 300 ms probe measures what this app offers: how many named Accessibility elements the window has compared with its size, whether the menu bar is native, how much text Vision finds, and which areas look like canvases (big regions with no elements and no text). This picks a mix for each area of the window, not one mode for the whole app. In DaVinci Resolve, for example, the menu bar is read through Accessibility, while the Inspector, timeline and viewer are read from pixels. Results are saved per app and version, so the probe runs once.

### The screen map

`ScreenMap` replaces the earlier `UIGraph` idea. It is one list of elements for the lesson window, each tagged with where it came from and how sure Clicky is:

- **From Accessibility:** role, name, identifier, frame (as before).
- **From Vision text:** every text line with its box. Text near the top of a bordered region becomes that region's **panel title** ("Inspector", "Effects", "Media Pool").
- **From layout:** panels found from title text and long straight edges (Vision's rectangle detection plus a cheap edge scan). Each element records which panel it is in, so it can be found again after a resize.
- **From learned anchors:** controls found before (by any method) are stored as a small picture and an offset from the nearest text: "the diamond 14 pt right of the 'Zoom' row, in the Inspector panel".

### Visual UI addresses

The UI address gains visual clues that are as complete as the Accessibility ones:

| Clue | Example | Resolved by | Speed (estimate) |
| --- | --- | --- | --- |
| Page or mode | Resolve's "Edit" page, highlighted in the page bar | Vision text plus the highlight's brightness | Under 100 ms |
| Panel and text label | the "Inspector" button; the "Zoom" row in the Inspector | Vision text, nearest match inside the named panel | 50 to 150 ms |
| Offset from a text anchor | keyframe diamond at the right end of the "Zoom" row | Anchor text, then picture match in a small strip | Under 50 ms |
| Picture | 40 x 40 pt patch of the diamond, learned once | `TemplateMatcher` near the expected spot | Under 50 ms |
| Description | "small diamond button for adding a keyframe to Zoom" | Local grounding model, then the cloud model with a crop | 1 to 3 s local; 1 to 2 s cloud |

The resolver tries the cheap clues first. Whatever finally finds a control writes the cheap clues back (its picture, its offset from the nearest text), so the second time it is found in milliseconds.

### Watching any app

`AppEventStream` gets a pixel half that works everywhere:

- **Change detection.** While a lesson runs, `SCStream` captures only the lesson window at about 5 frames a second, at reduced size, in memory. Each frame is split into tiles, and a tile whose fingerprint changed is marked. Changed tiles near the last click are grouped into a **change event** ("the Inspector's right side changed 0.3 s after a click on 'Inspector'"). Frames are never written to disk or uploaded, and capture stops when the lesson ends.
- **Text events.** Only changed tiles are read with Vision text, so "Transform" and "Zoom" appearing becomes a `textAppeared` event, and "Zoom 1.000 → 1.200" a `textChanged` event.
- **Clicks and keys** from the event tap, matched to the screen map ("clicked at the diamond right of Zoom") and to the app's shortcut list ("pressed the shortcut for Play").

### Visual checks

Every step can be checked without Accessibility:

| Check | DaVinci example | How |
| --- | --- | --- |
| `textAppeared` / `textGone` in a panel | "Transform" appears in the Inspector | Vision text on changed tiles |
| `textValue` near an anchor | the number after "Zoom" is about 1.2 | Vision text, parsed as a number, with tolerance |
| `regionChanged` | the timeline changed after a click (clip selected) | Tile fingerprints |
| `looksLike` | the Zoom keyframe diamond is now filled (coloured) instead of hollow | Picture match against both learned states, or a colour test on the patch |
| `pageIs` | the Edit page is active | Highlighted tab in the page bar |
| `pressed` | the play shortcut was pressed | Event tap and the shortcut list |
| `fileExists` | a rendered MP4 appeared in the chosen folder | File system |
| `judge` | "does the clip slowly zoom in?" | Two small viewer crops (start and end) to the model, only if the checks above can't decide |

### Knowledge for apps that draw their own UI

- **The menu bar** (when native) gives every command and its shortcut.
- **Official manuals and shortcut lists.** Big apps publish these: Blackmagic publishes a Beginners Guide, a full reference manual with a menu descriptions chapter, and keyboard shortcut lists for Resolve. They are indexed once per app version into an **app pack**: panels and their title text, common tasks, shortcuts and known gotchas.
- **A layout map**, learned on the Mac and shareable as part of the pack: for each page or mode, which panels exist and the text that anchors them. Picture patches in a shared pack come only from the app's own interface, never from a person's content.
- **Tutorial videos** turned into steps (the T2T approach) for tasks the manual doesn't cover.

### Local models: what to ship, what to offer

| Option | Size and license | Grounding quality | Use |
| --- | --- | --- | --- |
| Vision text + picture match | Built into macOS | Exact for text and icons seen before | Always on |
| Holo2-4B (H Company), fine-tuned from Qwen3-VL-4B | About 5.3 GB as an int8 Core AI conversion; Apache 2.0 | 57.2% on ScreenSpot-Pro (H Company's table), a hard benchmark of high-resolution pro apps | Optional "pro apps" download; latency on a MacBook Air must be measured before promising it |
| Smaller 2B grounding models (Qwen3.5-2B and similar) | About 2B parameters | About 54 to 58% on ScreenSpot-Pro (aggregated leaderboard; verify each license) | A lighter option if Holo2-4B is too slow |
| OmniParser v2's icon detector | YOLOv8, **AGPL-3.0** | Detects clickable regions | Don't ship it: AGPL would conflict with Clicky's MIT license. If a detector is needed, train a permissive one |
| Cloud model with a crop | No download | Frontier models score far higher on ScreenSpot-Pro | When local methods fail; the answer becomes a cached picture |

Pro apps have small targets on big screens. Sending a **crop of one panel** rather than the whole display makes grounding both cheaper and more accurate, and the panel crop comes for free from the screen map.

### The cloud budget

Each lesson has a call budget the runtime enforces. The default for a first-time lesson is 1 compile, up to 3 grounding or fresh-look calls, 1 judge and 1 close, so at most 6 calls. A lesson that runs out of budget says so and keeps teaching with what it has (named controls and frames), never silently. A skill that has been taught before usually needs 0 or 1 calls.

## Worked example: DaVinci Resolve

**Request:** "teach me to make a slow zoom on this clip in DaVinci Resolve." No recording exists and Resolve's timeline, Inspector and viewer are drawn by the app itself.

### 1. Probe and compile (about 3 s to the first spoken line)

- The probe finds: a native menu bar (readable), very few Accessibility elements inside the window, lots of text for Vision (panel titles, page bar, timecode). Plan: menus through Accessibility; everything else from pixels.
- The know-how gathered on the Mac: the menu harvest; the Resolve app pack if one exists (otherwise the matching pages of Blackmagic's Beginners Guide, fetched once); the screen map's text (`Media Pool`, `Inspector`, `Edit`, `Timeline`, `V1`, `Zoom`…).
- One compile call (Opus 5.5) receives the goal, the screen map as text, one 1024 px image of the Resolve window and the snippets. It streams back the skill file. Step 1 arrives first, so Clicky starts talking while the rest is written.

### 2. The lesson, step by step

| Step | What Clicky asks | Target and how it is found | How the Mac knows it's done |
| --- | --- | --- | --- |
| 1 | Go to the Edit page | "Edit" in the page bar at the bottom, by Vision text | `pageIs(Edit)`: the Edit tab is highlighted |
| 2 | Click the clip you want to zoom | The clip under the playhead on track V1. A canvas target: the timeline panel is found by its text ("V1", timecode), and the clip by change detection when it is clicked | `regionChanged` in the timeline right after the click (selection outline) |
| 3 | Open the Inspector | "Inspector" button at the top right, by Vision text | `textAppeared("Transform")` and `textAppeared("Zoom")` in the right panel |
| 4 | Move the playhead to the start of the clip | Ruler of the timeline panel (canvas) | `textChanged` on the timecode display, plus `regionChanged` in the ruler |
| 5 | Add a keyframe to Zoom | The small diamond at the right end of the "Zoom" row: anchor text "Zoom", then a picture match in that row. The first time ever, this is the one call to the cloud with a crop of the Inspector (or the local model if installed), then cached as a picture | `looksLike(keyframe filled)` on the diamond's patch |
| 6 | Move the playhead to the end of the clip | Ruler | `textChanged` on the timecode |
| 7 | Set Zoom to about 1.2 (drag the number or type it) | The value next to "Zoom", by Vision text | `textValue(near "Zoom") ≈ 1.2`; a second keyframe appears on its own (`looksLike` again) |
| 8 | Play it back | Play shortcut or the play button under the viewer | `pressed(play)` and the viewer region changes for a second or more |
| Final | Did it work? | — | Steps 5 to 7 passed; only if one is unclear, `judge` with two small viewer crops |

**Watch me try next time:** "make the next clip zoom out slowly". Clicky says only the goal and watches. If the learner hovers around the Inspector for 15 s without touching "Zoom", rung 2 frames the Inspector's Transform section; rung 4 rings the diamond from the cached picture, instantly.

### 3. Cost and speed

Estimates, at Anthropic API list prices (Opus 5.5: $4 / $20 per million input / output tokens; Sonnet 5.5: $2 / $10). An image costs about width x height / 750 tokens, so a 1024 x 640 window image is about 870 tokens. On a ChatGPT plan the same calls count against the plan instead of costing money.

| Call | When | Tokens in / out (estimate) | Cost | Wait the learner feels |
| --- | --- | --- | --- | --- |
| Compile (Opus 5.5) | Start | about 10,000 / 3,000 | about $0.10 | First line in about 3 s; the rest streams while Clicky talks |
| Ground the keyframe diamond (Sonnet 5.5, Inspector crop) | Step 5, first lesson only | about 1,000 / 100 | under $0.01 | About 1 to 2 s, covered by the spoken step |
| One fresh look if the learner goes off plan (Sonnet 5.5) | Rare | about 2,500 / 300 | under $0.01 | 2 to 3 s |
| Judge (optional, 2 small crops) | End, only if unclear | about 1,500 / 100 | under $0.01 | About 1 s |
| Close (Sonnet 5.5, text only) | End | about 2,000 / 300 | under $0.01 | Under 1 s to the first word |
| **First lesson** | | **about 17,000 / 3,800** | **about $0.12 to $0.15** | |
| **Same skill again** | | 0 to 1 calls | **about $0.00 to $0.01** | |

On the Mac, per event (to be measured on a MacBook Air): change detection on a reduced frame takes a few milliseconds; Vision text on the changed tiles takes about 50 to 150 ms; picture matching in a row takes under 50 ms. Feedback after a click therefore lands in about 0.2 to 0.4 s, a little slower than with Accessibility (about 0.1 s) but well inside what feels live. A hint plays within 0.5 s because it was written at compile time.

For comparison, a 6-minute lesson in Skydive would use about 0.1 hour of a Pro 100 plan's roughly 5 hours a week, and it would stream the whole desktop for those 6 minutes.

### 4. What still needs proving in Resolve

- That the native menu bar is readable through Accessibility on Vamsi's Mac (an hour's check).
- Vision text accuracy on Resolve's small grey labels at the user's display scale.
- That the filled and hollow keyframe diamonds are easy to tell apart by picture.
- The local grounding model's speed on a MacBook Air, before it is offered as a download.

## Every kind of skill

"Any task or skill" covers more than clicking through menus. The same skill file and runtime handle six kinds of skill. Only the moves and the checks change.

| Kind | Example request | How Clicky teaches it | How it checks, on the Mac where possible |
| --- | --- | --- | --- |
| **Procedural** (a path through an app) | "teach me to add a layer mask in Pixelmator", "how do I set up a filter in Gmail" | Show, guide, Watch me try, hint ladder | Step checks on app state; `tryAlone` in a new file |
| **Fluency** (speed, shortcuts) | "help me get faster in Figma", "teach me Xcode shortcuts" | Harvested shortcuts from the menu bar; a 2-minute drill; a keycap appears when the learner takes the slow path in a lesson | Shortcut pressed instead of the menu; time per action falls |
| **Concept** (understanding) | "teach me what a pivot table is", "explain git branches using my repo" | Explained on the learner's own screen with drawing (`write`, `arrow`, `sticky`), then predict and explain-back | Predict items graded on device when multiple choice; explain-back graded by the model with a rubric |
| **Judgement** (taste, quality) | "teach me to make this slide look better", "teach me to colour grade this clip" | Critique with marks on screen (red ring, then green when fixed), one change at a time; before and after side by side | `judge` with a rubric the compiler wrote; the learner rates their own result first, then Clicky's view (calibration) |
| **Troubleshooting** (fix a problem) | "teach me to fix this build error", "why is my formula wrong" | Socratic: Clicky asks where they would look first, points only to the area, gives the cause at rung 3 at the earliest | Error gone (`textOnScreen` / `gone`), plus "what caused it?" explain-back |
| **Project** (a goal over days) | "teach me Figma basics this week", "help me learn Excel for my new job" | The compiler writes a course: 5 to 15 skills in prerequisite order, one short lesson a day, reviews mixed in | Course progress = skills mastered; FSRS reviews as tiny real tasks |

Troubleshooting follows Anthropic's own finding: the largest learning loss from AI help was in debugging, and learners who fixed errors themselves kept the most. So Clicky withholds the fix until the learner has tried.

### Teaching outside an app

Some skills live in a web page, a PDF or a video rather than an app. The page tour already reads a whole page. In a lesson it becomes "read with me": Clicky scrolls to a part, asks one question about it, and moves on only after an answer. For a tutorial video the learner is watching, Clicky can pause at each step (where the player allows it), ask the learner to do that step in their own app, and check it there.

## Beating Skydive head-on

Clicky shouldn't copy Skydive. It should make "watch it do it" one step in a better loop: do it, then teach it, then check that it stuck.

| | Skydive | Clicky with this design |
| --- | --- | --- |
| What you end up with | A finished task | A finished task **and** a skill you can show you have (did it alone the next day) |
| Unrecorded task in any app | Does it | Teaches it: compiled plan, checked against the live app, look-and-guide for any step it can't confirm |
| Feels live | Video to the cloud, 17x faster reactions | App events on the Mac, about 0.1 s per check, no upload while on plan |
| What leaves the Mac | Continuous video of the whole desktop plus audio | One compile call with one window image; images only for surprises; secrets covered and shown in the strip |
| Cost to the user | Pro 100+, rationed by the hour, listening counts | Any ChatGPT plan, key or model; on-device voice; about 2 calls per lesson |
| Memory | None for learning | Mastery, mistakes and reviews per skill, on the Mac, visible and editable |
| Sharing | No | `.clickyskill` (Agent Skills format) for teams, teachers and the community |
| Reach | Mac, Pro, not EEA/UK/CH | Mac now; the format and core are platform-neutral for Windows later |

### Three moves that turn Skydive's strengths into Clicky's

1. **"Do it, then teach me."** After Clicky does a task (PR 33), it offers: "want to learn this? it's about 90 seconds". Its own action log becomes a verified skill file with no compile call, and the lesson starts at Guide. Skydive users get the result. Clicky users can get the result and the skill.
2. **"Watch me (or anyone) do it once."** Show me once already records any task. With the compiler adding hints, mistakes and checks, a recording becomes a lesson for a teammate. This is the "Skills in a new form" Farza said he wants back.
3. **"Coach me" (opt-in, later).** Skydive waits to be asked. With a "Coach me" switch on, Clicky notices on the Mac when someone keeps taking the slow path (menus instead of a shortcut they could learn), repeats the same multi-click task, or is clearly stuck, and offers one quiet 60-second lesson. Limited to one offer every 10 minutes, off by default, and never on never-send apps.

### Memory Skydive doesn't keep

The `LearnerStore` (SQLite in Application Support, never uploaded) keeps:

- **Profile:** goals, role, tools already known, pace and voice preferences, and `noted()` facts the model proposes. The learner sees and confirms every fact.
- **Skill records:** mastery (a simple Bayesian estimate the learner can see), the lowest hint rung that worked, mistakes, and the FSRS state (the open scheduler Anki uses) that sets the next review date.
- **Event log:** every move, event, rung and check result with timestamps, used for the metrics and to replay attempts offline.

Each lesson turn gets a short learner summary (about 300 to 800 tokens) instead of raw history. A "What Clicky knows about me" page shows everything and can edit, export or delete it.

## Code changes

New code stays free of AppKit where it can, with pure Swift types and protocols, and is unit tested like the existing rules files. Adding a new Swift package isn't needed: SQLite ships with macOS (`import SQLite3`).

### New files

| File | Holds | Built from |
| --- | --- | --- |
| `TeachRequest.swift` | `TeachRequestDetector` (teach / show / do / ask), skill kind guess, `[TEACH]` tag from the model | Pattern of `ComputerActionRequestDetector`, `TaskReplayRequestDetector` |
| `SkillFile.swift` | `SkillFile`, `SkillStep`, `SkillCheck`, `HintRung`, `SkillMistake` (Codable, schema 1), validation, `.clickyskill` read and write (SKILL.md + skill.json + pictures) | `RecordedTask` / `task.json` |
| `UIAddress.swift` | `UIAddress` (all clues in one struct) and converters from `RecordedControlTarget`, PR 33's outline elements and screenshot points | `TaskRecording.swift`, PR 33 |
| `ScreenMap.swift`, `CapabilityProbe.swift` | One screen map for the lesson window: Accessibility outline with stable ids, menu bar harvest (paths, shortcuts, enabled), Vision text lines and panel titles, panels from layout, learned anchors; element at a point; resolve an address (cheapest clue first, model last); shared timeouts. The probe picks the mix for each area of the window and saves it per app version | Merges the eight readers, starting with `ReplayTargetLocator`, `ReplayVisualLocator`, `PrecisePointingSnapper`, `RecordedControlReader` |
| `AppEventStream.swift` | `AXObserver` per lesson app where available, the global mouse, key and scroll monitors, and in every app the pixel half (`VisualChangeDetector`: in-memory `SCStream` of the lesson window, tile fingerprints, Vision text on changed tiles), as one stream of `LearnerEvent`s | Monitors from `TaskRecorder` and `ClickAlongWalkthrough` |
| `VisualLocator.swift` | Resolves visual address clues (page or mode, panel and text label, offset from a text anchor, picture, description) and writes the cheap clues back after any find | `ReplayVisualLocator`, `TemplateMatcher`, `ReplayTextMatching` |
| `LocalGroundingModel.swift` | Optional "pro apps" download: runs a local grounding model (Holo2-4B or a 2B model) on a panel crop; off unless installed | New |
| `LessonCallBudget.swift` | Per-lesson cloud call budget (at most 6 for a first lesson), panel crops before grounding calls, answers cached as pictures | New |
| `SkillCheckEvaluator.swift` | Evaluates checks, Accessibility and visual (`textAppeared`, `textValue`, `regionChanged`, `looksLike`, `pageIs`), against the event stream and `ScreenMap`, debounced to about 100 ms | `TaskReplayStepCheck` |
| `TeachCompiler.swift` | Know-how gathering, the compile prompt, the streaming JSON-lines parser, verification, the repair call, writing the run back | New; uses PR 38's web search and PR 33's menu reading |
| `TeachingSession.swift` | One lesson's state machine (moves, step, rung, attempts) and its events to `CompanionManager` | `ClickAlongWalkthrough`, `TaskReplay` |
| `TutorPolicy.swift` | Which move next; where to enter; when to fade help. Pure rules, fully unit tested | New |
| `StuckDetector.swift`, `HintLadder.swift` | Stuck signals and rung playback (say, frame, ring, show by doing) | New; uses the drawing conductor |
| `LearnerStore.swift`, `FSRSScheduler.swift` | SQLite tables (profile, skills, attempts, events), mastery update, FSRS review dates, learner summary text | New |
| `LessonPillPanel.swift` | The lesson pill (goal, step, Hint, Show me, Stop) in the light panel style | `TaskRecordingPanel.swift` |
| `SkillLibrary.swift` | Every skill on disk: recordings, compiled skills, imported `.clickyskill`; search by app and goal | `SavedTaskLibrary`, PR 36 list |

### Existing files that change

| File | Change |
| --- | --- |
| `CompanionManager.swift` | Replace the separate optionals with one `CompanionInteractionMode` (ask, lesson, walkthrough, record, replay, act). Push-to-talk, Escape and the hotkey route by mode. Add a "Teach Me" section that owns the `TeachingSession`. Move prompt assembly into a `TurnContextBuilder` (system prompt, learner summary, skill snippets, outline, images, history) |
| `ScreenDrawingScript.swift`, `ScreenDrawingConductor.swift` | New lines for live lesson turns: `tryIt`, `hint(level, …)`, `check(…)`, `noted(…)`, `explain(…)`. They go to a `TeachingLineSink` instead of the canvas; `walkthroughStepEnding` becomes one case of it |
| `ClickAlongWalkthrough.swift` | Becomes the Guide move's driver. Its monitors move into `AppEventStream`. The fallback look-and-guide path stays for unknown steps |
| `TaskRecording.swift`, `TaskReplay.swift` | `RecordedTask` → `SkillFile` converter. Replay becomes a lesson that starts at Guide. The locator moves into `ScreenMap` |
| `ComputerActions*.swift` (PR 33) | Export the run as a `SkillFile`; add the "want to learn this?" offer; the hint ladder's rung 5 calls it for one step |
| `ScreenContextDecider.swift` | A lesson pin: lesson turns send the lesson app's window first, not the cursor's whole display |
| `CompanionPanelView.swift` | A "Learn" section: skills library, reviews due, open a `.clickyskill`, "What Clicky knows about me", the Coach me switch (later) |
| `AGENTS.md` | New architecture entries and key files, as the self-update rules ask |

Watch-outs from earlier PRs: every new file that uses `@Published` or `ObservableObject` must `import Combine` (the project turns on member import visibility; PR 33's first build failed on this), and nothing runs `xcodebuild` from the terminal.

## Phased plan

Build the smallest slice that proves "teach me anything" first, in time for the video around Dec 20 and the call in early January. Each later phase starts only once the measured gate before it is met. Durations are rough, for one person working with Claude.

*Diagram (in the living doc): five phases left to right (0 Teach me v0, Dec 15 to 19; 1 Foundations, about 3 weeks; 2 Any skill, about 4 weeks; 3 Courses, about 4 weeks; 4 Reach, later) with a gate between each.*

**Phase 0: Teach me v0, the demo slice (Dec 15 to 19, one PR).**
- `TeachRequestDetector`, `SkillFile` v0 (procedural only), `TeachCompiler` v0: one JSON call, verification against the menu harvest and the existing replay locator, look-and-guide for unknown steps.
- `TeachingSession` with two moves, Guide then Watch me try, on top of `ClickAlongWalkthrough`'s monitors (no AXObserver yet), plus a first pixel half: in-memory capture of the lesson window, tile change events and Vision text on changed tiles.
- Checks: `clicked`, `menuChosen`, `windowOrPanelAppeared`, `textAppeared`, `regionChanged`, then one `judge` at the end. Hint rungs 1, 3 and 4. `StuckDetector` v0 (time without progress, two wrong clicks, "help").
- A minimal lesson pill, the skill and the attempt saved as JSON, and a "Try it alone" row the next day.
- Two demo lessons on the same code: one in an Accessibility-rich app (Keynote or Numbers) and the DaVinci Resolve slow zoom above, to show that apps that draw their own interface are taught the same way.
- **Gate:** both demo lessons run three times in a row without a stuck loop on Vamsi's Mac, one other person completes each, and hints on the second run are fewer than on the first.

**Phase 1: Foundations (about 3 weeks).**
- `ScreenMap`, `UIAddress` with visual clues, `CapabilityProbe`, and `AppEventStream` with AXObserver and the pixel half; the full check evaluator, visual checks included; the call budget; the streaming compile so the first line plays in under 3 s.
- Converters: recordings and do-it runs become skill files, which ships "Do it, then teach me".
- `CompanionInteractionMode` refactor in `CompanionManager`; `LearnerStore` with FSRS; the Show move.
- **Gate:** TeachBench v0 (15 tasks across 5 apps, at least 2 of them with little or no Accessibility, such as DaVinci Resolve and Blender): at least 80% of compiled steps verified before teaching, check verdicts agree with a person 95% of the time, and pointing hits the right control 95% of the time in apps with good Accessibility and 85% in apps without it.

**Phase 2: Any skill (about 4 weeks).**
- Concept, judgement, troubleshooting and fluency moves; "read with me" on pages.
- Know-how sources: local help books, web docs, tutorial videos turned into skill files.
- `.clickyskill` export and import; the "What Clicky knows about me" page.
- **Gate:** a pilot with 5 to 10 people shows next-day independent success above a group that watched an AI do the task.

**Phase 3: Courses, Coach me and sharing (about 4 weeks).**
- Project courses with prerequisites and daily lessons, reviews in the panel, the opt-in Coach me switch, a team library.
- **Gate:** review tasks pass on the first try 85 to 90% of the time (the FSRS target), and Coach me offers are accepted more often than dismissed.

**Phase 4: Reach (later).** Windows adapters behind the `ScreenMap` and event protocols (UI Automation), optional realtime voice for API-key users during lessons, and public TeachBench results.

## Metrics, risks and open questions

### Metrics

| Metric | How it is measured | First target |
| --- | --- | --- |
| **Hints needed on the second run** (demo headline) | Lowest rung per step, run 1 vs run 2, from the event log | Clearly fewer on run 2 |
| Next-day independent success | `tryAlone` the next day with no hints; the check passes | Above the "watched an AI do it" group in the pilot |
| Steps verified before teaching | Compiler output vs the live app | 80% or more in apps with good Accessibility; 70% or more in apps that draw their own interface |
| Check accuracy | Check verdicts vs a person's, on recorded attempts | 95% |
| Stuck detection | Precision and recall on labeled replays | Few false alarms first, then recall |
| Click-to-feedback, stuck-to-hint | Event log timestamps | 0.3 s with Accessibility, 0.4 s from pixels; hints 0.5 s |
| Cloud calls and KB uploaded per lesson | Event log | At most 6 on a first lesson and 0 to 1 on a repeat, against about 1 per step today |
| Apps without Accessibility | TeachBench tasks in DaVinci Resolve, Blender and a game, scored the same way as the rest | Within 10 points of the apps with good Accessibility |

**TeachBench** is the offline test set behind these numbers: about 30 tasks across 10 apps (native, web, Electron, one pro app). Each task has a Show me once recording as ground truth, a success check, and 2 to 3 recorded learner attempts that include mistakes. The attempts are replayed as event streams against the runtime, so the policy, checks and stuck detector can be tested without a person in the room.

### Risks

| Risk | Mitigation |
| --- | --- |
| The model invents a menu or button that doesn't exist in this app version | Verify every step against the live app; repair call with the real menu tree; unknown steps become look-and-guide, said out loud ("let's find it together") |
| Canvas and pro apps (Photoshop, DaVinci, Blender) have thin Accessibility | The pixel path is a full path, not a fallback: screen map, visual addresses, change and text events, visual checks; the DaVinci lesson is a Phase 0 demo so this is proven from the start |
| A check says "done" when it isn't, or "not done" when it is | Several accepted ways per step, `judge` as a second opinion on the final state, TeachBench accuracy gate |
| Feels watched | Watching only inside a lesson the learner started, a pill the whole time, no typed text, Coach me off by default |
| Too chatty | Silence while the learner makes progress is the default; word limits per move |
| Vision text misreads small grey labels in pro apps | Read a panel crop at full resolution, accept a near match only inside the expected panel, and learn the label's picture after the first find |
| A pixel check calls a step done when it isn't | Two signals per step (text plus change, or picture plus value); the end judge only when they disagree |
| The local grounding model is too slow or big for a MacBook Air | Offer it only after measuring; panel crops to the cloud stay the default for hard targets |
| Window capture during lessons costs battery | Only while a lesson runs, at reduced size, tiles compared in place, slowed down when nothing changes |
| Scope | Phase 0 is one PR and one skill kind; every later phase sits behind a measured gate |

### Open questions for Vamsi

- **Demo app for Phase 0.** A spreadsheet task in Numbers or Google Sheets (safer, exact checks), or a photo editor like Skydive's layer-mask example (sharper contrast, weaker Accessibility)? Recommendation: two lessons on the same code, one in Keynote or Numbers and the DaVinci Resolve slow zoom, so the demo shows it works in any app; "Do it, then teach me" as a third clip.
- **Lead line for the pitch.** "Skydive does it for you. Clicky teaches you, and checks that it stuck." Or lead with sharing ("Skills you can show, not type")?
- **Should learner memory ever sync** across Macs or to a future Windows app, or stay on one Mac?

## Sources

- [Meet Skydive](https://openai.com/index/meet-skydive/), OpenAI, Dec 14, 2026: features, speed, limits, availability.
- [ChatGPT can now use your computer while you tell it what to do](https://www.engadget.com/2345641/chatgpt-can-now-use-your-computer-while-you-tell-it-what-to-do/), Engadget, Dec 2026.
- [How AI assistance impacts the formation of coding skills](https://www.anthropic.com/research/AI-assistance-coding-skills), Anthropic, Jan 29, 2026 (52-person randomized trial).
- [TutorialGUI: Towards Generalizable GUI Agents via Tutorial-Driven Skill Learning](https://arxiv.org/pdf/2611.41263), Fu et al., 2026.
- [T2T: Synthesizing GUI Agent Trajectories at Scale from Video Tutorials](https://arxiv.org/pdf/2611.18715), Prentis AI, 2026.
- [AgentTrek: Agent Trajectory Synthesis via Guiding Replay with Web Tutorials](https://arxiv.org/abs/2412.09605v2), ICLR 2025.
- [Donating Agent Skills to the Agentic AI Foundation](https://www.anthropic.com/news/donating-agent-skills-to-the-agentic-ai-foundation), Anthropic, Oct 22, 2026; [agentskills.io](https://agentskills.io/).
- [Open Spaced Repetition (FSRS)](https://github.com/open-spaced-repetition).
- Clicky repository on main (`d67df7e`) and open PRs 33, 36, 37, 38: `ClickAlongWalkthrough.swift`, `TaskRecorder.swift`, `TaskRecording.swift`, `TaskReplay.swift`, `ReplayVisualLocator.swift`, `ScreenDrawingScript.swift`, `ScreenDrawingConductor.swift`, `PageTour.swift`, `ScreenContextDecider.swift`, `PrecisePointingSnapper.swift`, `CompanionManager.swift`, PR 33's `ComputerActions.swift`.
- Earlier project docs: `docs/architecture/teaching-architecture-report.md` (tutor layer, learner model, hint ladder), `show-me-once-plan.md`, `screen-drawing-plan.md`, `docs/research/skydive-vs-clicky-and-heyclicky-pitch.md`, `skydive-why-so-fast.md`.
- Learning-science principles (gradual release "I do, we do, you do", worked examples then fading, retrieval practice, spacing) are summarized from general knowledge of the research, not from pages opened for this doc.
- [Microsoft OmniParser v2 model card](https://huggingface.co/microsoft/OmniParser-v2.0) (icon_detect AGPL-3.0, icon_caption MIT).
- [H Company, Holo2-4B model card](https://huggingface.co/Hcompany/Holo2-4B) (Apache 2.0, ScreenSpot-Pro results).
- [Apple, Ferret-UI Lite](https://arxiv.org/abs/2509.26539).
- [ScreenSpot-Pro: GUI grounding for professional high-resolution computer use](https://arxiv.org/abs/2504.07981).
- [Blackmagic Design, DaVinci Resolve training and manuals](https://www.blackmagicdesign.com/products/davinciresolve/training).
- [Anthropic, Claude API pricing](https://www.anthropic.com/pricing).
