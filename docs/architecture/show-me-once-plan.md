# Show me once: plan

Status: approved by Vamsi (2026-12-10) with the default answers below. PR 1 (click-along engine) and PR 2 (recording) built and tested working on Vamsi's Mac. PR 3 (replay) built in the cloud, waiting on an Xcode build. PR 4 not started.

PR 1 as built, differences from the plan:
- The next step's screenshot is the whole display the user clicked on, not one window: a menu or dialog that just opened is often outside the window, so a window crop would miss it.
- No capture while the mouse moves toward the target yet: Clicky waits 0.4 s after the click, then captures. Measure the click-to-voice time first, then decide.
- Voice during a walkthrough: "stop" ends it, "next"/"done"/"ok" continue a hand step, anything else ("i can't find it") is passed to the model with the goal.
Builds on: screen drawing (`ScreenDrawingConductor`), precise pointing (`PrecisePointingSnapper`), screen decision, auto-hide.

## The idea in one paragraph

You do a task once while Clicky watches ("watch me submit an expense report"). Clicky saves the steps on your Mac. Later, you (or a teammate with the file) say "help me do the expense report", and Clicky walks through it on the real screen: it rings the next button, says what to do, waits for your click, checks the click, then moves on. HeyClicky can guide a click-along walkthrough, but only one the model makes up on the spot. It can't learn your own task, and its Skills feature is paused. Show me once is the part HeyClicky doesn't have.

Pitch line: "Show Clicky once. It teaches everyone after you, and it lands on the exact button every time."

## What we build, in 4 PRs (each one testable on its own)

### PR 1. Click-along engine (walkthroughs for any "how do I…" question)

This is the base layer. HeyClicky already has its own version of it (`target()` + mouse-down hit test, re-capture, next turn).

- **New drawing step** `target(x, y, w, h, "label")`: rings the control and **waits for a click on it**. Also `waitForUser()` for manual steps (typing, dragging), which continues when you say "next"/"done" or press Return.
- **One step per model turn.** A walkthrough reply covers the current step only: say it, ring it, `target(...)`. After the click, Clicky takes a fresh screenshot (only the window you're in, so the image stays small) and asks for the next step. Each request carries: the goal, the steps done so far, and where you clicked plus what was there (Accessibility role and name). The model ends with `done("…")`.
- **Click detection**: a listen-only mouse-down monitor (never blocks your click).
  - **Hit** = inside the target box (with 12 pt of slack), **or** the Accessibility element under the click is the same control the ring snapped to. Second check is ours; HeyClicky only measures distance.
  - **Wait 0.4 s** after the click so menus and dialogs can open, then capture.
- **Wrong click**: HeyClicky simply ends the guide there. We take a fresh look instead. If the click opened something else, the model gets told "they clicked X instead" and guides them back. "Stop" or the shortcut ends it.
- **Speed**:
  - Snapping uses precise pointing, so the ring sits on the real control.
  - While you move toward the target, Clicky can already capture the screen. The next request goes out the moment you click, with only the window crop.
  - Target: next step spoken within ~2 s of the click.
- **Limits**: at most 25 steps, 90 s waiting per step (then "say next when you're ready"), and the walkthrough ends on the shortcut, Esc or "stop".
- **Logs**: `🧭 Walkthrough: step N, target "…", hit/miss, next step in X s`.

### PR 2. Recording ("watch me do this")

- **Start**: say "watch me" / "let me show you how to …", or use the panel's "Teach Clicky a task". A small red dot shows in the menu bar and next to the cursor while recording. Stop by saying "done" / "that's it", or with the stop button.
- **Recorded for each click**:
  - Time, app and window title.
  - The **Accessibility element** you clicked: role, name, identifier, its parents' names, and its frame.
  - A small **crop around the click** (about 300 × 200 pt) and a window thumbnail from just before the click.
- **Keys**:
  - Shortcuts (⌘S, ⌘⇧N…) are kept.
  - Plain typing is kept as **"typed into 'Branch name'"**, without the text, by default. A switch can keep the text when it's not secret.
  - Password fields are never recorded.
- **Spoken notes**: push to talk while recording attaches a note to the current step ("pick the client's cost center here").
- **Privacy**:
  - Apps and sites on the never-send list are left out.
  - Crops go through the same auto-hide before saving.
  - Everything stays on the Mac in `~/Library/Application Support/Clicky/Tasks/<name>/` (`task.json` + crops). Nothing is uploaded while recording.
- **Clean-up**:
  - When you stop, **one** model call turns the raw events into clean steps: it merges double clicks, drops stray clicks, names each step in plain words, and marks inputs that change each time ("the amount").
  - You see the list in a small card and can rename the task, delete steps, and save.

**PR 2 as built (2026-12-11)**, after the storage research:

- **Files**: one folder per task, `~/Library/Application Support/Clicky/Tasks/<yyyy-MM-dd HHmmss>/`, with `events.jsonl` (each event appended the moment it is done, so a crash keeps the recording, the OpenAdapt habit), `task.json` (versioned, written on Save) and `crops/`. The same folder becomes the shareable `.clickytask` in PR 4. SQLite only if the saved list ever needs search.
- **Layered target** (UiPath's strict → fuzzy → anchor → image idea): Accessibility path from the window with same-role sibling indexes, then role + name + AXIdentifier, then the label beside a nameless field, then the frame in the window, then the click picture.
- **Post-click check**: 0.6 s after each click, which menus or windows appeared. Replay (PR 3) uses it to confirm a step worked.
- **Pictures**: taken right after the click (not before: no pre-capture while the mouse moves, same as PR 1). Secret check and never-send boxes applied before writing. Password fields get none.
- **Indicator**: a pill at the top of the screen (red dot, step count, Cancel / Done) instead of a menu bar dot.
- **Typed text**: never saved (Vamsi's default); no switch to keep it yet.
- **Clean-up**: text only, no pictures sent. If the reply breaks the rules (a step used twice, out of order, unknown), the automatic steps are kept.
- Not recorded yet: drags, scrolling.

### PR 3. Replay ("help me do the expense report")

- **Finding the task**: Clicky compares your words with saved task names and descriptions on the Mac (Apple's built-in sentence embedding, like the screen decision). A close match starts the replay. Otherwise the request becomes a normal question.
- **Finding each step's control on the current screen**, cheapest first:
  1. **Accessibility match** (no model call): same app, same role, same name or identifier, a similar parent path. It works even if the window moved or resized, and it's instant and free.
  2. **Text match** (no model call): Vision reads the window and finds the recorded label text near the expected place.
  3. **Model fallback**: send the recorded crop and the current window, and ask "where is this now?". Used only when 1 and 2 fail.
- Then the **click-along engine** from PR 1 takes over: ring, say the step (your spoken note if there was one), wait for the click, check it.
- **Off track**: if the screen doesn't match the expected step (a dialog isn't open, a different page), the model gets the goal and the remaining steps and guides you back, then replay continues.
- Pitch point: most replay steps need **no model call at all**, so it's instant, nearly free and private.

### PR 3 as built

- **Finding the task**: stemmed word overlap with saved task names (and the words said to start the recording), not sentence embedding. "replay", "again", "my task" lower the bar to half the name's words; without them a sentence must hold three quarters of the name and at least two of its words, so normal questions still go to the model. "What tasks do you know?" lists them.
- **Finding each control**: Accessibility only (step 1 above), scored: identifier, exact name, label beside it, path from the window, spot in the window, window title. Unnamed context menu items are found at their recorded offset from this time's right-click. Text match (step 2) is not built.
- **Model fallback**: the recorded step text, app, window, control description, held keys and what happened after the click, plus a screenshot of the cursor display. The recorded crop is not sent yet.
- **Keys and typing**: shortcut and key steps finish when that key is pressed; typing waits for Return (when the recording pressed Return next) or "next". Clicky tells you to type the new value when a step "changes each time". It never types for you.
- **After-click check**: logged only (a recorded menu opened again or not), not used to stop the replay yet.

### PR 4. Saved tasks

- **Panel list**: "Your tasks", with replay, rename and delete. Built (SavedTasksList.swift): a card opened from the menu bar panel's "Your tasks" row.
- **Export and import**: a single `.clickytask` file, so a teammate can import it. This is the "teach everyone after you" part of the pitch.
- Optional later: "do it for me", where Clicky clicks itself. It's not in v1, because guiding is safer and it's what HeyClicky's Skills never shipped.

## Demo for Farza (after PR 3)

1. Record "file a bug in our GitHub repo with the right labels" once, with spoken notes (about 30 s).
2. Open a fresh window and say "help me file a bug". Clicky rings each button, waits, says your notes, and lands exactly on each control.
3. Show the log line "step 4 found by Accessibility, 0 model calls".

## Test plan

- **Unit tests**:
  - Target hit test (box with slack, same AX element)
  - Step merging
  - Accessibility element matching (made-up elements, same as the snapper tests)
  - Task file encode and decode
- **On your Mac**:
  - Xcode: new branch
  - System Settings: turn on dark mode
  - Google Docs: share a doc
  - GitHub: new issue with labels
  - For each: a walkthrough from a question, then record and replay

## Questions for Vamsi (defaults in bold)

1. Typed text while recording: **not saved** (only "typed into field X") / saved when not secret?
2. Wrong click: **take a fresh look and guide back** (ours) / end the guide (HeyClicky)?
3. Start PR 1 now and show you after it builds: **yes**?
