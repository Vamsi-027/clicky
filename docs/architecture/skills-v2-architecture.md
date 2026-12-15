# Clicky skills v2: watch once, guide anyone, in any app

Dec 15, 2026

## Summary

A **skill** is a task someone shows Clicky once ("watch me convert this image to a PDF"). Later, anyone who asks about it ("how do I turn a screenshot into a PDF?") gets guided through the same steps on their own screen, one at a time. Today's version works for simple tasks in apps with good Accessibility. It struggles with apps that draw their own interface, pop-up wheels and canvases, a different starting screen, files that change each time, and anything the recording didn't capture.

This redesign keeps the idea and rebuilds the pipeline around one change: **record what each step was for and what it changed, not just where the mouse went.** Then Clicky can find the step again in any app, accept the learner reaching it another way, and know when it is done.

**The new pipeline, in six stages:**

1. **Record** a synced timeline: clicks, keys, drags, scrolls; the control under each click from every source available (Accessibility, menu bar, on-screen text, a picture); a small before and after picture of each step; what changed (a menu, a dialog, a file, a value); and the person's spoken notes. Everything stays on the Mac.
2. **Understand** the recording with one model call that sees the step pictures, not only text. It writes each step's purpose, groups steps into parts ("open the file", "export it"), finds the inputs that change each time (which file, which name), and writes a check for each step's result.
3. **Save** a skill file: goal, inputs, parts, and steps. Each step carries its purpose, an action, a target with many clues, and an expected result. The same file shows as a picture guide, plays as a live walkthrough, and opens in other tools as an Agent Skills folder.
4. **Find** the right skill from any wording, on the Mac (meaning, not just shared words), fill its inputs from the question and the screen ("this screenshot" = the selected file), and answer questions about it ("which menu was that in?").
5. **Guide** from wherever the learner is: skip steps already done, find each target with a cascade of methods from exact to visual to the model, show the recorded picture next to the ring, check the result, and recover from surprises (a dialog nobody recorded, a wrong click, a different layout).
6. **Improve** with every use: when a step is found a new way, that clue is saved; a second recording of the same task adds variations; the author can edit steps; skills can be shared with personal content removed.

**First build (about a week):** richer recording plus the vision clean-up, the new skill file with outcome checks, meaning-based finding, and start-anywhere guiding with the full locate cascade. The test set is real recordings: Vamsi's "Convert an Image to PDF" (Finder and Tangerine), one in DaVinci Resolve, one in Google Sheets and one in Figma, each replayed on a changed screen.

## How skills work today and where they break

**Today's pipeline (main):**

- **Recording.** `TaskRecorder` writes `events.jsonl`. Each click carries the Accessibility control under it: role, name, identifier, path from the window, frame and the label beside it. Each click also gets a picture of about 300×200 pt around it and a window picture. A check 0.6 s later notes whether a menu opened, a new window appeared or the front app changed. Drags, scrolls, key presses and spoken notes are recorded too. Typing is saved only as "N characters into field X". Limit: 80 events or 15 minutes.
- **Clean-up.** `RecordedTaskCleanUp` is one text-only model call. It names the task, rewrites the steps, drops stray clicks and marks values that change each time. It never sees the pictures.
- **Finding.** `TaskReplayRequestDetector` matches stemmed words in the question against task names.
- **Guiding.** `TaskReplayPlanner` makes a fixed list of waits that starts at step 1. Each click step is looked for three ways, in order: through Accessibility (`ReplayTargetLocator`, a score of 55 or more), then by looking at the screen (`ReplayVisualLocator`: the recorded name in Vision text, then a picture match of 0.8 or better), then by asking the model. After a click, `TaskReplayStepCheck` compares the menu, window and front app with the recording. A wrong click repeats the step.

**Where it breaks:**

| # | Problem | Why it happens | Seen in Vamsi's tests |
| --- | --- | --- | --- |
| 1 | Steps lose their purpose | Only where the mouse went is saved, not why, so nothing helps when the screen differs | The tidy-up dropped the step that opened Move Item, and early recordings lost right-click menu steps |
| 2 | Clean-up is blind | It is text only, so a nameless control ("AXButton, no name") becomes a guess | The Tangerine wheel choices were captured but had no names |
| 3 | Must start at step 1 and follow the exact path | The plan is a fixed list of clicks | A file already open, or a shortcut used instead of the menu, leaves Clicky waiting for a click that never comes |
| 4 | Checks only see menus and windows | A changed value, a slider, a canvas edit or a new file don't count | Steps whose result is a new file (Convert to PDF) can't be confirmed |
| 5 | Apps without Accessibility | Only Vision text and one picture match are available, and both fail when the theme, zoom, size or language changes | Screen2AX: about 18% of popular Mac apps have no Accessibility and 46% only partial |
| 6 | Unexpected screens | A save dialog, "replace file?", a sign-in or an update prompt isn't in the recording | Clicky rings a target that the dialog covers |
| 7 | Finding by shared words | Different wording or another language misses, and inputs aren't filled | Clicky doesn't know which file "this" means |
| 8 | Typed text isn't saved | Privacy default | The guide can't say what to type, even when it's the same every time (a folder name, a format) |
| 9 | One recording, never learns | A fix found by the visual locator or the model is thrown away | The next replay pays for the same search again |
| 10 | No questions | "Which menu was that?" goes to the general model without the skill | Answers can't draw on the recording |
| 11 | Can't share | Pictures hold personal content, and there's no export format | .clickytask export isn't built |
| 12 | Long tasks | Limited to 80 events or 15 minutes, with no parts | Real editing tasks run longer |

## What any app and any task demand of a skill

- **Any surface.** That covers native apps with good Accessibility, web apps in any browser, apps that draw everything themselves (DaVinci Resolve, Blender, the Figma canvas), Electron apps, the terminal, and tasks that cross several apps. There's no app-specific code. Every app goes through the same pipeline and simply uses richer sources where they exist.
- **Any shape of task.** That covers a fixed sequence (export a PDF), a choice (pick a format), values that change (which file, what name), a judgement step ("drag until it looks right"), and a long project with parts.
- **Any starting point.** The learner may be halfway through, or on a different screen, window size, theme, language or app version.
- **Any route.** A menu, a shortcut, a toolbar button or a right-click all count if the result is right.
- **Done means the result appeared.** A step is finished when its result appears, not only when someone clicked the recorded spot.
- **Fast and cheap.** Normal steps run on the Mac, and the model is called only when the screen doesn't match. Targets: a step is found in under 300 ms on device, with at most two model calls per run on a changed screen.
- **Private.** Everything stays on the Mac, secrets are covered in pictures, and shared skills are scrubbed.
- **Honest.** When unsure, Clicky says so and shows the recorded picture instead of ringing the wrong thing.

**Five design rules:**

1. A step is a goal with a check, and the recorded clicks are only a hint for reaching it.
2. Each target has many clues, tried cheapest first, and any one can win.
3. Pictures are first-class clues, equal to Accessibility.
4. What worked is saved, so every successful find teaches the skill.
5. The model is the fallback, never the loop.

## The new pipeline in one picture

**Record → Understand → Save → Find → Guide → Improve**, and Improve feeds back into Save.

| Stage | Takes | Makes | Runs on | Model? |
| --- | --- | --- | --- | --- |
| Record | The person doing the task once | A timeline, before and after pictures per step, what changed, spoken notes | Mac | No |
| Understand | Timeline + small step pictures | A draft skill: goal, parts, steps with purpose and checks, inputs | Cloud, one vision call | Once per recording |
| Save and review | Draft skill | Skill folder (SKILL.md, skill.json, pictures) after the author's review | Mac | No |
| Find | A question + the screen | The skill, filled inputs, how to deliver it | Mac (sentence meaning, on-device model for close calls) | Only if unsure |
| Guide | Skill + live screen | Rings, voice, picture card, result checks, recovery | Mac | Only when a step can't be found or something unexpected appears |
| Improve | Run log | New clues, variations, per-step stats | Mac | No |

## Recording: capture meaning, not just clicks

Everything today's recorder saves stays. On top of it:

- **Before and after pictures.** While recording, a rolling screen buffer stays in memory (ScreenCaptureKit, about 4 frames a second, downscaled). Each step keeps one frame from 0.3 s before the press and one from after the screen settles (two matching frames in a row). This replaces today's fixed "0.6 s later" guess. Secrets are covered and never-send windows are blanked before anything is written.
- **What changed, per step (on device).** Clicky compares the before and after frames tile by tile, then reads text only in the changed tiles with Vision to see what text appeared or vanished. Accessibility notifications through a new `AXObserver` report focus moved, a value changed, a window or sheet was created, a menu opened, or a title changed. New files in the document's folder, Downloads or Desktop are caught with FSEvents (names only). The front app and window title are noted too. This summary becomes the step's **expected result**.
- **More clues for each target.** The clues are:
  - the Accessibility data, as today
  - the menu path when the click is in a menu ("File › Export › PDF…") and that item's keyboard shortcut, read from the menu bar
  - the nearest visible text and the target's offset from it
  - a tight picture of the control itself as well as the wider one
  - its place in the window
  - for web pages, the page address and any DOM id or class that Accessibility exposes
- **Typed values, with care.** Short text typed into ordinary fields is saved as an *example value*, unless it matches a secret pattern. The Understand step then decides whether it's fixed ("type PDF") or changes each time ("type the file name"). Password fields are never saved. A "Don't save what I type" switch keeps today's behavior.
- **Drags, sliders and knobs.** Clicky saves the start, the end, a summary of the path, what moved and any held keys. For a slider or knob it saves the value before and after when Accessibility gives it, otherwise the changed area.
- **Narration**, as today, lined up with the timeline. "This part is…" marks where a part starts, and "this changes every time" marks an input.
- **Longer tasks.** The limits rise to 300 events or 45 minutes, and long pauses are squeezed out.

Format: `timeline.jsonl`, one event per line with time, kind, target clues, before and after frame ids, and the change summary. The buffer exists only while recording (and while guiding, for checks), so there's no constant screen watching.

## Understanding: turning a recording into a skill

One model call **with pictures** (text-only fallback if it fails). It gets the timeline as compact text, the narration, and for each step a before and after pair cropped around the click and the changed area (about 512 px). It returns JSON with:

- **Goal**, a short name, and 3 to 5 ways people might ask for it
- **Parts**: groups of steps, each with a sub-goal ("open the image", "export it")
- **For each step**:
  - its **purpose** ("open the export options")
  - what to say
  - the action
  - the control's name as a person would say it (fixed from the picture when Accessibility had none)
  - the **expected result** in words, plus which on-device checks prove it, chosen only from the recorded change summary
  - whether it's optional
  - **skipIf**: a state that means it's already done ("the PDF window is already open")
- **Inputs**: values that change each time (which file, what name, which format) and where to get them: the selected item, the question, or ask the learner
- **Other routes**, such as the shortcut for a menu item
- **Warnings** from the narration ("make sure you pick 300 DPI")

The Mac checks the JSON as today. Step numbers must be used once and in order, and every check must point at a change that really happened; if not, the automatic steps are kept. The **review card** shows the parts with pictures. The author can rename, mark inputs, delete steps, or add a spoken or typed note.

A **second recording** of the same task goes in with the first. Steps that differ become a choice or another route.

Cost: a few cents per recording, paid once.

## The skill file

A skill is a folder, `Convert an Image to PDF.clickyskill/`, shaped like an Agent Skills folder so other agents can read it too:

- `SKILL.md`: the steps in plain words, readable by people and other agents
- `skill.json`: what Clicky plays
- `pictures/`: per step the before, after and target pictures
- `runs.jsonl`: local stats about each run, never shared

Old `task.json` tasks are converted when opened, so they keep working.

```json
{
  "version": 2,
  "name": "Convert an Image to PDF",
  "goal": "Turn an image file into a PDF next to it",
  "asks": ["make this screenshot a pdf", "convert image to pdf"],
  "apps": ["Finder", "Tangerine"],
  "inputs": [
    {"id": "image", "kind": "file", "from": ["selectedItem", "question", "ask"]}
  ],
  "parts": [
    {
      "title": "Send the image to Tangerine",
      "steps": [
        {
          "id": "s1",
          "purpose": "Pick the image to convert",
          "say": "Select {image} in Finder",
          "action": {"kind": "click", "anyItem": true},
          "expect": [{"check": "selectionIs", "input": "image"}],
          "skipIf": [{"check": "selectionIs", "input": "image"}]
        },
        {
          "id": "s2",
          "purpose": "Drop the image on the Convert to PDF slice",
          "say": "Hold Shift, drag it onto Tangerine, and let go on Convert to PDF",
          "action": {"kind": "dragAndLetGo", "modifiers": ["shift"]},
          "target": {
            "ax": null,
            "text": "Convert to PDF",
            "anchor": {"text": "Move Here", "offset": [0, 64]},
            "pictures": ["pictures/s2-target.jpg"],
            "place": {"window": "Tangerine wheel", "xy": [0.5, 0.62]},
            "learned": []
          },
          "expect": [{"check": "fileAppeared", "like": "{image.name}.pdf", "within": 5}]
        }
      ]
    }
  ],
  "notes": ["Works with PNG, JPEG and HEIC"]
}
```

**Kinds of check** (all on device):

| Check | Meaning |
| --- | --- |
| `windowOpened` / `sheetOpened` / `menuOpened` | Accessibility event, or a new window in the window list |
| `textAppeared` / `textGone` | Vision text in the changed area |
| `valueIs` | An Accessibility value, or text read in a field |
| `regionChanged` | Pixels changed in an area relative to an anchor |
| `looksLike` | A picture match against the recorded after picture |
| `fileAppeared` | FSEvents |
| `selectionIs` | The selected item, through Accessibility |
| `appFront` / `titleContains` | The front app or window title |
| `userSaysNext` | For judgement steps |

## Finding the right skill and answering questions about it

- **Match by meaning, on the Mac.** Each skill's name, goal, example asks, part names and apps are turned into sentence meanings with Apple's `NLEmbedding`, which the screen decision already uses. The score combines:
  - meaning similarity
  - today's word overlap
  - a bonus when the front app is one of the skill's apps

  A high score starts the skill. In the middle band Clicky asks once ("Do you mean Convert an Image to PDF?"), and Apple's on-device model can settle close calls. A low score goes to a normal answer.
- **Fill inputs.** Inputs come from the question ("make it 300 DPI"), then the screen (the selected file through Accessibility, the document open in the front window), then one spoken question.
- **Three ways to deliver**, picked from the wording:
  - "walk me through" or "show me how" starts the **live guide**
  - "what are the steps?" opens a **step card with pictures**, Scribe-style; tapping any step starts the live guide from there
  - "just tell me" gives a **short spoken summary**
- **Questions about a skill.** "Which menu was that in?", "why 300 DPI?" and "what did step 3 do?" are answered from skill.json and the narration, with no screenshot needed.
- **Do it for me** (PR 33) stays a separate feature, but it can read the same skill file as its plan.

## Guiding: finding each step in any app, checking it, recovering

For each step:

1. **Where is the learner?** Before step 1, and after any surprise, Clicky checks each step's skipIf and expected result against the screen (Accessibility, Vision text, front app). It starts at the first step that isn't done yet, for example: "Looks like the export window is already open, so let's pick the format."
2. **Find the target**, trying the cheapest way first and stopping at the first confident one:
   - a. Exact Accessibility match (identifier, path), as today.
   - b. Fuzzy Accessibility match: same role, a name close in meaning ("First Name" vs "Given Name"), the label beside it, any clue learned on an earlier run.
   - c. Menu path: walk the menu bar by title and ring each menu in turn; also say the shortcut.
   - d. Text anchor: the name in Vision text, or the recorded anchor text plus the recorded offset (handles icon-only buttons next to labels).
   - e. Picture: match the target picture at several scales (0.75× to 1.5×), on edges so light and dark themes both work, searching the same part of the window first.
   - f. Optional later: an on-device UI element detector, matched against the recorded picture.
   - g. Model: the cursor screen, the recorded target picture, the before picture and the step's purpose, returning a ring or a hint. At most 2 calls per step.
3. **Show it.** Clicky rings the target and speaks the step. When the find came from a picture or the model, a small card shows the recorded picture ("look for this") and the ring is dashed if unsure.
4. **Wait for the result, not the click.** Clicky watches Accessibility events, window changes, changed tiles with their text, and file events. The step is done when its expected result appears, by any route (shortcut, toolbar, another click). A click with no result after about 1.5 s gets "nothing happened yet, try again". Judgement steps wait for "next" or for the change to stop.
5. **Surprises.** For a window, sheet or alert that wasn't expected, Clicky reads its text. If another step of the skill covers it, Clicky jumps there. If it's a common blocker (save, replace, permission, update, sign-in), Clicky explains it and guides past it. Otherwise it asks the model once with the screen and the goal. If a wrong click changed something, Clicky says what it opened and how to undo it (Escape, ⌘Z), then finds the step again.
6. **Pace.** The learner can say "next", "back", "repeat", "skip", "why?" or "stop".

The screen buffer runs only while guiding, at low rate, and checks look only at changed tiles, so a normal step costs well under 300 ms on the Mac and no cloud call.

## Getting better over time, editing and sharing

- **Healing is saved.** When a target is found by a slower way (text, picture or model) and the step's result then appears, the new clues are added to that step's `learned` list with the date and app version. These are the new Accessibility path, name and picture. Next time the fast way wins. This follows UiPath's Healing Agent: personal skills heal themselves, and shared skills only suggest the change to the author.
- **Stats per step.** For each step Clicky keeps which way found it, how long it took, the hints given and any failures. Steps that often fail are flagged on the skill card ("Step 4 was hard to find 3 times. Re-record this part?").
- **Re-record one part.** "Watch me do this part again" replaces just that part.
- **Merge recordings.** Recordings from different app versions or routes become variations of one skill.
- **Edit card.** The author can rename, reorder, mark an input, add a note, change what Clicky says, delete a step, or pick a better picture.
- **Sharing.** Export makes a `.clickyskill` zip. Before export:
  - the secret detectors run again on every picture
  - text in pictures away from the target is blurred unless the author keeps it
  - typed example values become input placeholders
  - file names and paths are generalized
  - `runs.jsonl` is left out

  Opening a shared skill shows its steps first, and nothing runs on its own. It works on another Mac because each target has many clues, not one path.
- **Other agents** can use the same folder as an Agent Skill through its SKILL.md.

## Worked examples

**1. Convert an Image to PDF** (Finder and Tangerine; Vamsi's real recording)

- **Today:** the Tangerine wheel has no Accessibility, so the choice made by letting go on it had no name.
- **New:** the before and after pictures show the wheel, and Understand names the slice "Convert to PDF" from the picture. The expected result is a new `.pdf` file next to the image (FSEvents). The input is the image, taken from the Finder selection.
- **Guiding:** Clicky rings the selected file and draws an arrow to the wheel. The slice is found by picture (rung e), then by its text. The step is done when the PDF appears, even if the learner used a Finder Quick Action instead.

**2. DaVinci Resolve: add a slow zoom.** The timeline and inspector have no Accessibility.

- **Clues:** the Vision text "Inspector" and "Zoom", the keyframe diamond's offset from the "Zoom" label, and pictures.
- **Checks:** the Zoom value text changes, and a keyframe diamond appears (changed area).
- **Input:** the zoom amount.
- **Learner on the Cut page:** the skipIf check sees it isn't the Edit page and says "first switch to the Edit page", ringing the page tab found by text.

**3. Google Sheets in a browser: conditional formatting.**

- **Clues:** the web area gives names for "Format" and "Conditional formatting". The typed "100" becomes an input.
- **Check:** a side panel with "Conditional format rules" appears.
- **Robustness:** it works in Brave, Chrome and Safari, and at any window width, because the clues are names and text rather than positions.

**4. Figma: make a component.** The canvas has no useful Accessibility, but the toolbar and menus do.

- **Another route counts:** the learner presses ⌥⌘K instead of using the menu, and the result check ("Component" shown in the right panel) accepts it.

**5. Two apps: save an email attachment to a folder and rename it.**

- **Steps** span Mail and Finder, with a front-app check on each.
- **Input:** the attachment name.
- **Recovery:** a "replace existing file?" alert is handled as a known blocker.

## Code changes, phases, tests and open questions

**Code changes, mapped to today's files:**

| File | Change |
| --- | --- |
| `TaskRecorder.swift` | Uses the new frame buffer and change observer. Adds the extra clues: menu path and shortcut, anchor offset, tight picture. Saves typed example values (switchable), part markers, higher limits. |
| new `StepFrameBuffer.swift` | Rolling ScreenCaptureKit buffer in memory, picks the before and after frames, settle detection. |
| new `StepChangeObserver.swift` | `AXObserver` events, tile difference, Vision text on changed tiles, FSEvents, front app and title. Shared by recording and guiding. |
| `TaskRecording.swift` | Skill file v2 types, conversion from `task.json`. `RecordedTaskCleanUp` becomes `SkillUnderstanding` (vision prompt, checks against recorded changes). |
| `TaskRecordingPanel.swift` | Review card with parts, pictures and inputs; edit card. |
| `TaskReplay.swift` | `SkillFinder` (meaning, words, app bonus, input filling). The planner becomes `SkillGuide` (where the learner is, waiting on results, surprises, voice commands). `ReplayTargetScoring` gains name matching by meaning and learned clues. |
| `ReplayVisualLocator.swift` | Anchor-offset rung, multi-scale edge picture match, same-window-area-first search. |
| new `SkillOutcomeChecker.swift` | Runs the checks in the table above. |
| new `SkillHealing.swift` | Writes learned clues and `runs.jsonl`. |
| new `SkillExport.swift` | `.clickyskill` export and import, scrubbing. |
| new `SkillStepsCard.swift` | Step card with pictures. |
| `ClickAlongWalkthrough.swift` | Can finish a step on a result event, not only a click. |
| `CompanionManager.swift` | Routes "walk me through" / "what are the steps" / "just tell me" and skill questions. |

**Phases:**

- **Phase 1, about a week (the demo):**
  - frame buffer and change summary
  - vision Understand and skill file v2
  - result checks and start from where the learner is
  - find rungs a to e with the picture card
  - saving healed clues

  Gate: 4 test recordings guided to the end on a changed screen, averaging 1 model call or fewer per run.
- **Phase 2:**
  - matching by meaning and inputs
  - the three ways to deliver
  - skill questions
  - step card
- **Phase 3:**
  - sharing with scrubbing
  - merging recordings
  - per-step stats
  - re-record a part
- **Phase 4:**
  - optional on-device element detector
  - notes for Windows

**Tests:**

- **Unit tests:**
  - change summary rules
  - result checks
  - find scoring
  - skill.json validation
  - task.json conversion
  - scrubbing
- **Replay bench.** Record each task once, then guide it again with something changed:
  - window size
  - dark mode
  - zoom
  - a moved toolbar
  - starting halfway
  - another file
  - another browser

  Measure finish rate, which rung found each step, model calls, time per step and wrong rings. Results go in `docs/experiments/skills-bench/`.
- **Person test.** A friend follows a skill Vamsi recorded, and the hints they needed are counted.

**Targets:**

- 90% or more finished on a changed screen
- wrong rings at 2% or less
- a median of 1 model call per run or fewer
- a step found in under 300 ms (median)

**Risks and answers:**

- **Noisy `AXObserver` events in some apps:** debounce them, and count only events in the target's window.
- **Battery from the frame buffer:** it runs only while recording or guiding, at 4 fps, small.
- **The model inventing checks:** every check must point at a recorded change.
- **Typed values:** secret filters, plus a switch to turn saving off.

**Open questions for Vamsi:**

1. Save typed text by default (with secret filters), or keep it off?
2. Which four apps for the bench? Suggested: Finder plus Tangerine, DaVinci Resolve, Google Sheets, Figma.
3. Is the step card with pictures in phase 1 or phase 2?
4. Should sharing be part of the pitch demo?

## Sources

- Work2Skill (Oct 2026): a recorder captures video, events and the Accessibility tree, and an agent writes SKILL.md with workflow rules, step dependencies and completion checks. https://huggingface.co/papers/2610.12984
- OmegaUse-SOP (Sep 2026): low-level events become meaningful steps plus parameters and rules, run as observe, reason, configure, execute, with a check after each step.
- UiPath Healing Agent: regenerates selectors, targets controls by meaning, falls back to computer vision on design-time screenshots, uses smart waits and handles pop-ups that block the target. Modes: heal itself, or recommend to the author.
- Screen2AX: how many Mac apps have full, partial or no Accessibility. https://arxiv.org/abs/2507.16704
- Agent Workflow Memory: reusable workflows learned from past runs. https://arxiv.org/abs/2409.07429
- ECLAIR: learning workflows from demonstrations and checking that they completed. https://arxiv.org/abs/2405.03710
- Agent Skills folder format (SKILL.md). https://agentskills.io
- Apple Foundation Models framework. https://developer.apple.com/documentation/foundationmodels
- Scribe and Tango: picture step guides made from a recording.
- Clicky code on main: TaskRecorder, TaskRecording, TaskReplay, ReplayVisualLocator, ClickAlongWalkthrough; Vamsi's test notes from December 11.
