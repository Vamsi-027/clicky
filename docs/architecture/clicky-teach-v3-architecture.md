# Clicky Teach v3: one architecture for any app and any task

Dec 15, 2026. Living doc with diagrams: https://claude.ai/artifact/Y2H5RziH6yPu12rkFBxmHG . Supersedes teach-me-anything-architecture.md (v2).

## Summary

This is a ground-up redesign of Clicky Teach. It replaces the v2 plan ("Teach me anything") rather than patching it. The goal is a teacher that works brilliantly in almost any app and on almost any task. That covers native Mac apps, web apps, Electron apps, pro tools that draw their own interface (DaVinci Resolve, Blender, Figma), the terminal, workflows that cross several apps, creative work with no single right answer, and fast skills like games.

**The one big change: teach toward states, not clicks.** v2 described a lesson as a list of clicks on named controls. That breaks whenever the learner takes another valid route, the app's layout differs, or the task has no buttons at all. In v3 a lesson is a short chain of **milestones**. Each milestone is something Clicky can observe: "a clip on V1 has two Zoom keyframes", "cell D2 holds a SUM formula", "the last `git commit` exited with 0", "the export file exists and is 1080p". Known click routes are still stored, but only as hints. Any route that reaches the milestone counts.

**Five layers, each swappable:**

1. **Senses.** Pluggable adapters that each report what they can observe. A universal set works in every app: mouse and keys, windows, pixels of the lesson window, on-device text reading, and an on-device element detector. Structural senses add Accessibility, web pages, the terminal and the menu bar. Deep senses read the app's own state where it allows it: AppleScript dictionaries, an app's MCP server (DaVinci Resolve Studio 21.1, Adobe's local MCP, Figma), files and git.
2. **Understanding.** A live **Situation** (what the app shows and holds right now, fused from every sense, each fact with a confidence) and an **App model** per app and version (modes, panels, controls, commands, readable state), learned once and shareable.
3. **Planning.** The Teach compiler turns a request into a **goal graph**: milestones, the checks that prove each one, known routes, hints, common mistakes and the concepts behind them. It verifies the plan against the live app before teaching starts.
4. **Teaching.** A tutor policy that picks the move (show, guide, watch me try, try alone, coach after) by task kind and by what this learner already knows. Progress is judged on the Mac in well under a second. The cloud is called only for planning, surprises and judging taste.
5. **Memory.** A learner store (mastery per milestone, mistakes, spaced reviews) and an app store (app models, learned button pictures, routes that worked), both on the Mac.

**Why this wins in any app:** a milestone can be checked by whichever sense the app allows. Numbers answers through AppleScript, Google Sheets through the web page, DaVinci through pixels and on-screen text, and the terminal through exit codes. The tutor above never needs to know which sense answered, so every app gets the same lessons, hints and memory.

**What to build first (this week, for the pitch):** the universal senses plus Accessibility, the Situation, goal graphs with milestones, Guide and Watch me try, and three demo lessons on the same code in three very different apps: Numbers (native), Google Sheets (web) and DaVinci Resolve (draws its own interface).

## What "any app, any task" really means

### The app spectrum

Apps differ in how much they let another program see. A Mac teacher has to plan for all of these at once.

| Kind of app | Examples | What another app can read | Share of apps (MacPaw's Screen2AX study) |
| --- | --- | --- | --- |
| Native with good Accessibility | Finder, Mail, Keynote, Numbers, Xcode, System Settings | Every control, its name, value and state, plus change notifications | About a third have full Accessibility data |
| Partial | Electron apps (Slack, VS Code, Notion, Figma's desktop app), Office, many indie apps | Some controls; Chromium-based apps expose more once `AXManualAccessibility` is set | Close to half of popular apps |
| Draws its own interface | DaVinci Resolve, Blender, Unity, games, many audio plugins | Menu bar at best; nothing inside the window | 18% of popular apps, 40% of less-known apps have none |
| Web apps in a browser | Google Sheets, Canva, Notion web, admin consoles | The page's accessibility tree, address, text; canvases (Sheets grid, Canva) are partly opaque | Most daily work |
| Text-first | Terminal, vim, SQL clients | The text on screen; with shell integration, each command and its exit code | Developers, students |
| Scriptable | Apple's iWork, Finder, Mail, Music, Office; Resolve Studio, Adobe apps, Figma, Blender through MCP | Document state directly: cell values, slide count, timeline items, layers | A growing set |

### The task spectrum

| Kind of task | Example | What "done" looks like |
| --- | --- | --- |
| Procedure in one app | Add a slow zoom to a clip | A state in the app (two Zoom keyframes) |
| Workflow across apps | Make a chart in Numbers, put it in Keynote, mail the deck | States in three apps plus a file and a sent mail |
| Keyboard or command line | Undo the last git commit but keep the changes | Command exit codes and repository state |
| Fluency | Learn the five Figma shortcuts you keep doing by hand | Speed and shortcut use over days |
| Concept | Understand what a pivot table is for | Correct predictions and explanations |
| Judgement and taste | Make this slide less cluttered | A rubric judged on before/after crops |
| Troubleshooting | Why does my export look washed out? | The cause found and the fix confirmed |
| Fast or live skill | Get better at a strategy game's build order, or at live looping | Measured after a short session, not during it |
| Off-screen or physical | Wire a breadboard, play a chord | Mostly out of scope; camera input later |

### Where v2 still breaks

- **It teaches a path, not a goal.** Steps are clicks on named controls. A learner who uses a shortcut, the right-click menu or a different panel looks "off plan", and a different app version breaks the lesson.
- **One app per lesson.** Real tasks cross apps, and the checks never leave the front app.
- **Only on-screen senses.** v2 reads Accessibility and pixels. It cannot see a command's exit code, a cell value in a closed sheet, a file appearing or what an app's own API reports.
- **Checks follow the interface, not the outcome.** "The Inspector opened" is checked, "the clip now zooms" mostly is not.
- **Fast and creative skills don't fit.** Interrupting a game or a live performance mid-action is useless, and taste has no single right state.
- **App knowledge is rebuilt every lesson.** What Clicky learns about DaVinci in one lesson isn't kept as a model of the app for the next one.

## Design principles

1. **Teach toward a goal state, not a click path.** Every lesson is milestones that can be observed. Routes are hints, never the test. A learner who finds another way is right, and Clicky saves that route.
2. **Every app is first-class.** No sense is "the fallback". The tutor talks to the Situation, never to Accessibility or pixels directly, so an app that draws its own interface gets the same lessons, hints and memory as Numbers.
3. **Use the richest sense the app allows, and say how sure you are.** Each fact carries its source and a confidence. Two weak signals that agree beat one strong one that might be wrong. When nothing can observe a milestone, Clicky asks the learner ("say done when the preview looks right") instead of pretending.
4. **Plan once, judge on the Mac, call the cloud for surprises.** One planning call writes the goal graph with its checks and hints. Progress is judged locally in under half a second. Cloud calls have a per-lesson budget.
5. **Learning is the product, not the finished task.** The headline number is "did it alone the next day". Doing it for the learner is a choice they make, never the default.
6. **Least help that works.** Hints climb a ladder one rung at a time, and next time the lesson starts from the rung that worked.
7. **Fit the move to the task.** Procedures get guide then watch me try; concepts get predict and explain; taste gets critique against a rubric; fast skills get coaching after the attempt, never interruptions.
8. **Knowledge compounds.** What Clicky learns about an app (its panels, buttons, readable state) and about the learner stays on the Mac and makes the next lesson faster and cheaper. App knowledge can be shared; learner knowledge never leaves without consent.
9. **Watch locally, send little, say what is watched.** Senses run only inside a lesson the learner started, with a visible pill. Frames stay in memory. Typed text is never kept. The screen gate, never-send list and secret hiding apply to every image that leaves the Mac.
10. **Open formats, any model.** Lessons are Agent Skills folders (`.clickyskill`). Any provider can plan or judge, and small judgements can run on Apple's on-device model where the Mac supports it.

## The architecture in one picture

*Diagram: Senses feed one Situation; the tutor teaches toward milestones (Clicky Teach v3 · five layers)*

The tutor in the middle never talks to a sense directly. Senses report into the Situation, the compiler and the session reason about milestones, and memory makes each lesson cheaper than the last.

| Layer | What it holds | New or from today's code |
| --- | --- | --- |
| **Senses** | Adapters that each observe something: input events, windows, pixels, text, elements, Accessibility, web pages, terminal, AppleScript, app MCP servers, files, git | Built from today's recorder monitors, auto-hide Vision code, replay locators, PR 33's outline reader; terminal, scripting, MCP and file senses are new |
| **Situation** | Live facts about the lesson's apps (mode, selection, values, what changed, last command), each with source, time and confidence | New |
| **App model** | Per app and version: modes or pages, panels and their anchor text, controls (with every known way to find them), commands and shortcuts, which state can be read and how | New; seeded from the menu harvest, Show me once recordings and replay pictures |
| **Teach compiler** | Request to goal graph: gathers knowledge, writes milestones, checks, routes, hints and mistakes, verifies them against the live app | New |
| **Goal graph** | The lesson itself, saved as a `.clickyskill` | Replaces v2's step list |
| **Teaching session** | One lesson's state; the tutor policy picks the move; the stuck detector and hint ladder run here | New; uses the walkthrough and replay machinery |
| **Learner store** | Mastery per milestone and concept, mistakes, best hint rung, spaced review dates, preferences | New |
| **Outputs** | Kokoro voice, screen drawing, rings, the blue cursor with precise pointing, the lesson pill, do it for me as the last hint rung | All exist today |

## Senses: how Clicky perceives any app

A sense is a small adapter with one contract: it says what it **can** observe in this app (its capabilities), it reports **facts** into the Situation (each with time, place and confidence), and it can **answer questions** on demand ("what is the value next to Zoom?"). The tutor asks for facts by meaning, and whichever senses can answer do.

### Universal senses (every app, nothing to install)

| Sense | What it reports | Cost | From today's code |
| --- | --- | --- | --- |
| **Input** | Clicks with spot and button, drags, scrolls, key kinds and shortcuts (never typed characters), idle time | Free, listen-only event tap | Recorder and walkthrough monitors |
| **Windows** | Front app, windows and sheets opening and closing, titles, sizes | Free | `OnScreenWindowList` |
| **Pixels** | The lesson window at about 5 frames a second, reduced, in memory only; tile fingerprints turn into "this area changed" events | A few ms per frame | Capture exists; change detection is new |
| **Text** | Vision text recognition, run only on changed tiles and on demand; panel titles, labels, values, error messages | 50 to 150 ms per region | Auto-hide, highlight, replay |
| **Elements** | An on-device detector that finds buttons, fields, icons and groups in a screenshot when the app exposes nothing (the Screen2AX approach: about 0.2 s per screen on an M1 Pro) | 0.2 to 1 s, only when needed | New; train a permissively licensed model, since Screen2AX's license isn't stated and OmniParser's detector is AGPL |
| **Look** | A visual question answered on the Mac: "is the keyframe diamond filled?", "is a dialog asking to save?" Apple's on-device model now takes images on Macs with M3 or later; a small grounding model is an optional download for older Macs | About 1 s | New |

### Structural senses (when the app or system offers structure)

| Sense | What it reports | Where it works |
| --- | --- | --- |
| **Accessibility** | Every control with role, name, value, state and frame; `AXObserver` notifications for focus, value, selection, menus, windows | Native apps fully; Electron and Chromium apps after setting `AXManualAccessibility`; partial elsewhere |
| **Menu bar** | Every command, its path, shortcut and whether it is enabled right now | Most apps, including many that draw their own window contents |
| **Web page** | Address, page title, headings, form fields, cell text through the page's accessibility tree; later an optional Clicky browser extension for exact DOM events | Safari, Chrome, Brave, Arc, Firefox |
| **Terminal** | Each command, where its output starts and its exit code, through shell integration marks (OSC 133, which iTerm2, Ghostty, VS Code and Windows Terminal understand); for Apple's Terminal, an opt-in shell hook Clicky installs that writes the same marks to a local socket | Any shell the learner allows |

### Deep senses (the app's own state, read only, where allowed)

| Sense | What it reports | Examples |
| --- | --- | --- |
| **AppleScript** | Document state through the app's scripting dictionary: cell values and formulas, slide count and titles, selected files, mail drafts | Numbers, Keynote, Pages, Finder, Mail, Music, Microsoft Office |
| **App MCP** | What the app's own MCP server exposes, used read-only for checks | DaVinci Resolve Studio 21.1 (native MCP server), Adobe's local MCP for Photoshop, Illustrator, Premiere and After Effects, Figma, Blender add-ons |
| **Files** | A file appeared, changed or was exported, its type and basic properties (size, duration, resolution) | Every app that saves or exports |
| **Git** | Branch, staged and committed changes, last commit, conflicts | Any repository the learner opens |

Deep senses need a one-time yes from the learner per app ("Clicky would like to read Numbers' document state to check your work"). They never act: lessons don't let Clicky change the learner's document, except the explicit "do it for me" rung.

### The capability probe

At the start of a lesson, a probe of about 300 ms asks every sense what it can do in this app right now: how many named Accessibility elements the window has for its size, whether the menu bar is native, whether a scripting dictionary or MCP server exists, how much text Vision finds, which areas look like canvases. It returns a **sense plan per window area** (DaVinci: menus by Accessibility, Inspector and timeline by text and pixels, timeline contents by MCP if Studio is running). The plan is saved per app version, so the probe runs once.

## Understanding: the Situation, the App model and the goal graph

### The Situation

One live picture of the lesson's apps, refreshed by events, never on a timer. It holds **facts** such as `page = Edit`, `selection = clip "Beach_02" on V1`, `Inspector.Zoom = 1.200`, `lastCommand = git commit (exit 0)`, `file exported: ~/Movies/beach.mp4`, `dialog open: "Save changes?"`. Each fact records which sense said it, when, and how sure it is. When two senses disagree, the more reliable one wins and the disagreement is logged for the app model. Facts expire: a pixel fact is trusted until its area changes, an Accessibility fact until its notification fires.

### The App model

What Clicky knows about an app and version, built up over time:

- **Modes and pages** (DaVinci's Edit and Color pages, Blender's Object and Edit modes, Excel's formula mode) and how to tell which one is on.
- **Panels** with their anchor text and usual place.
- **Controls**, each with every known way to find it: Accessibility path and name, menu path, shortcut, anchor text plus offset, a small picture, a plain description.
- **Commands** from the menu harvest, the scripting dictionary, the MCP tool list and the manual, with shortcuts.
- **Readable state**: which facts this app can give and through which sense ("Numbers cell values: AppleScript, exact"; "Resolve Zoom value: text near the Zoom label, about 98% right").
- **Gotchas** learned from lessons ("the Inspector button toggles; clicking twice closes it").

App models start from the probe and the menu harvest and grow with every lesson, recording and replay. They contain no user content, so they can be shared as **app packs** (a downloaded pack makes the first lesson in a new app fast and cheap).

### The goal graph: what a lesson is

A lesson is a small graph of **milestones**. A milestone is a state, written as a check over the Situation, plus everything needed to teach toward it:

```json
{
  "id": "zoom-end-keyframe",
  "says": "Zoom is about 1.2 at the end of the clip, with a keyframe",
  "after": ["zoom-start-keyframe", "playhead-at-end"],
  "check": { "all": [
    { "fact": "Inspector.Zoom", "near": 1.2, "tolerance": 0.05 },
    { "fact": "Inspector.Zoom.keyframe", "is": "filled" } ] },
  "routes": [
    { "how": "drag the Zoom number to the right", "target": "control:Inspector.Zoom.value" },
    { "how": "click the number and type 1.2", "target": "control:Inspector.Zoom.value" } ],
  "hints": ["Now change how big the clip is at the end.",
            "It's the Zoom row in the Inspector, under Transform.",
            "Drag the number next to Zoom, or click it and type 1.2."],
  "mistakes": [{ "looksLike": { "fact": "Inspector.Zoom.keyframe", "is": "hollow" },
                 "say": "The value changed but no keyframe was added. Is the playhead at the end?" }],
  "concepts": ["keyframes interpolate between values"]
}
```

- **Checks are about outcomes, not interface.** "Zoom is about 1.2 with a keyframe", not "clicked the Zoom field". Interface checks are kept only as early progress signals for hints.
- **Checks name facts, not senses.** `Inspector.Zoom` is answered by Accessibility, MCP or text, whichever the sense plan says. The compiler only writes a check it can observe; if no sense can, it writes a proxy ("a new file appeared") or a learner check ("say done when it looks right").
- **Order is a graph, not a line.** Milestones list what must come before them, so a learner can set the end value first if the result is the same.
- **Routes are hints and replays, never requirements.** When the learner reaches a milestone by a route Clicky didn't know, that route is added to the app model.

The check language has a handful of forms that cover almost every app: `fact is / near / contains / matches`, `appeared / gone`, `changed` (area or value), `command exited`, `file exists with`, `looks like` (picture or a question to the Look sense), `judge` (a rubric for the cloud model, used last), and `learner says`. `all`, `any` and `within N seconds` combine them.

## Planning: from request to lesson

The Teach compiler runs once per new lesson and streams, so the first spoken line arrives in about 3 seconds while the rest is still being written.

1. **Understand the request.** On the Mac: is this teach, show, do or ask; which apps are involved (named, front, or implied by the goal); what kind of task (procedure, workflow, command line, fluency, concept, taste, troubleshooting, fast skill). A saved skill or recording that matches is reused instead of compiling.
2. **Gather knowledge (on the Mac first).** The app models and sense plans of the apps involved; the menu harvest; the scripting dictionary and MCP tool list; the app pack if installed; matching Show me once recordings; the learner's history with these milestones and concepts. Only if that is thin: the app's manual pages and web search, cached per app version.
3. **Compile the goal graph.** One call to the strongest model available. Input: the goal, the Situation as text, the app models (only the parts that matter), one cropped image of the current state, the gathered snippets and a short learner summary. Output: milestones with checks, routes, hint ladders, mistakes and concepts, as JSON lines so the first milestone can start before the last is written.
4. **Verify against the live app.** Every check must name a fact some sense can observe now; every route's target must resolve (menu path exists, control found by any of its clues). Failures get one repair call with the real menu tree and screen map; anything still unknown becomes a **find it together** milestone (Clicky says it isn't sure, looks with the learner, and writes back what they find).
5. **Fit it to the learner.** Milestones the learner has mastered are folded into one ("set up the keyframes like last time"); shaky ones get worked examples; concepts they missed before get a predict question first.
6. **Save and write back.** The goal graph is saved as a `.clickyskill`; after the lesson, the routes that worked, the hints that helped and any new app facts are written back, so the second lesson on the same skill usually needs no cloud call at all.

### Four other ways a lesson is born

- **From a recording** (Show me once): the recorded steps become routes, and the compiler adds milestones and checks by looking at what changed after each step.
- **From a "do it for me" run** (PR 33): the run log becomes routes; "do it, then teach me" replays it as a lesson.
- **From a video or article:** the steps of a tutorial are matched to the app model and compiled like a request.
- **From a shared pack:** an imported `.clickyskill` is re-verified against this Mac's app version before use.

## Teaching runtime: moves, checks, hints, stuck

### Moves, chosen per task kind

The tutor policy is pure rules over the goal graph, the Situation and the learner store, fully unit tested. It picks the next move for each milestone:

| Move | What happens | Used for |
| --- | --- | --- |
| **Show** | Clicky does or replays it while explaining (only in a copy, a sample file, or with the learner's yes) | Brand new, risky or long procedures |
| **Guide** | One milestone at a time; Clicky says the goal, rings where to look, waits for the state | First time through a procedure or workflow |
| **Watch me try** | Clicky says only the goal and watches; hints only when stuck | Second time, or when the learner says "let me try" |
| **Try alone** | Goal only, no hints unless asked, scored for mastery | Next-day check and spaced reviews |
| **Predict and explain** | "What do you think happens to the total if you drag Region to Rows?" before doing it | Concepts |
| **Critique** | The learner makes it; Clicky compares before and after crops against a rubric and suggests one change at a time | Taste and judgement (slides, colour, layout, writing) |
| **Coach after** | Clicky watches quietly with no interruptions, then gives two or three points from what it saw ("you opened the build menu late three times") | Games, live performance, fast editing, anything where interrupting hurts |
| **Diagnose** | Clicky forms guesses about the cause, has the learner check one at a time, confirms the fix | Troubleshooting |

Workflows that cross apps are one goal graph: the session follows the learner from app to app, swapping sense plans as the front app changes, and milestones in other apps (a file exported, a mail sent) are checked by whichever sense covers them.

### Judging progress on the Mac

Every sense event updates the Situation, and only the checks that depend on the changed facts are re-evaluated (debounced to about 100 ms). Feedback timing targets: about 0.3 s after a click in Accessibility or scripted apps, about 0.4 s in apps read from pixels, a hint within 0.5 s (hints are written at plan time, so they never wait for the cloud). A passed milestone gets a short acknowledgement and the next goal; silence is the default while the learner is making progress.

### The hint ladder

Every milestone has the same six rungs. Clicky climbs one rung at a time and records which one worked.

1. **Goal again**, in other words ("now make it bigger at the end").
2. **Where to look**: frame the panel or area.
3. **What to look for**: name the control and describe it ("the small diamond at the end of the Zoom row").
4. **Point**: ring the control, fly the cursor there.
5. **Show**: do this milestone in a replay or on a sample, then undo, and let the learner repeat it.
6. **Do it for me** (PR 33's runner), only when the learner asks; the milestone is marked as not learned.

### Knowing when someone is stuck, in any app

The stuck detector uses signals every app produces, so it doesn't depend on Accessibility:

- **No progress**: nothing that moves toward the current milestone for an adaptive time (starts at 12 s, longer for learners who think before acting, shorter for quick ones).
- **Oscillation**: the same menu or panel opened and closed twice, the same area changed back and forth, undo pressed repeatedly.
- **Wrong place**: two clicks in an area that isn't on any route for this milestone.
- **Error signs**: an alert appeared, error text appeared ("command not found", red text), a command exited non-zero twice.
- **Words**: "help", "I'm lost", "wait what", or a sigh-length pause after a question.

A matched **mistake** pattern beats the ladder: Clicky names the specific slip ("the value changed but no keyframe was added") instead of a generic hint.

### When the plan doesn't match the screen

If the Situation shows something no milestone, route or mistake expects (a dialog nobody planned, a different app version, the learner wandering into another task), the session makes one **fresh look** call with a cropped image and the Situation as text, and gets back one of: a new milestone, a corrected route, "say this and wait", or "the plan is wrong, recompile from here". Fresh looks count against the lesson's cloud budget (at most 6 calls for a first lesson including the compile; 0 to 1 for a repeat).

### What the learner sees

A small lesson pill: the goal, milestone dots, Hint, Show me and Stop. Voice and drawing stay the main channel. A visible dot shows when senses are on; the pill lists which senses this lesson uses ("screen of DaVinci Resolve, keys, Resolve's MCP").

## Memory: the learner and the apps

Two stores, both SQLite on the Mac, both readable and editable by the learner from the panel.

### Learner store (private, never shared without consent)

| Table | Holds |
| --- | --- |
| `milestones` | Every milestone the learner has met, keyed by a stable skill id ("resolve.keyframe-a-property"), with mastery, last seen, best hint rung, time taken |
| `concepts` | Concepts and how well predictions about them went ("keyframes interpolate", "absolute vs relative references") |
| `mistakes` | Slips this learner makes more than once, so the next lesson warns before them |
| `reviews` | FSRS spaced review dates per milestone; a due review becomes a 60-second "try alone" offer |
| `profile` | Pace, preferred help level, voice or text, which apps they use, their own goals ("learn to edit YouTube videos") |
| `attempts` | Event summaries per attempt (no pixels, no typed text) for metrics and TeachBench replays |

Mastery transfers by shared milestones and concepts: learning to keyframe Zoom in Resolve raises "keyframe a property" for Position too, and "keyframes interpolate" for After Effects later.

### App store (shareable, no user content)

App models and sense plans per app version, learned control pictures (from the app's own interface only), routes that worked, gotchas, and installed app packs. Exported as an **app pack**; imported packs are checked against this Mac's app version before use.

### Skill library

Every goal graph, recording and imported `.clickyskill`, searchable by app and goal. A `.clickyskill` is an Agent Skills folder (`SKILL.md` for people and other agents, `skill.json` with the goal graph, a pictures folder), so the same lesson can be opened by other tools that read the open Agent Skills format.

## Worked examples: one architecture, seven very different lessons

The same tutor, goal graph format and hint ladder run every one of these. Only the sense plan changes.

| Lesson | Senses that answer the checks | Milestones (checked states) | Main move |
| --- | --- | --- | --- |
| **Slow zoom on a clip, DaVinci Resolve** | Menu bar by Accessibility; Inspector and timeline by text and pixels; timeline by Resolve's MCP if Studio is running | Edit page on; clip selected; Zoom keyframe at start (diamond filled); Zoom about 1.2 with keyframe at end; played back | Guide, then watch me try |
| **Sum a column and make it currency, Numbers** | AppleScript (exact cell formulas and formats), Accessibility | Cell D12 holds `SUM(D2:D11)`; D2 to D12 formatted as currency | Guide |
| **Same task, Google Sheets in Brave** | Web page (formula bar and cell text), text and pixels for the grid canvas | Formula bar shows `=SUM(D2:D11)` when D12 is selected; cells show a currency symbol | Guide; the goal graph is the Numbers one with different routes |
| **Undo the last commit but keep the changes, terminal** | Terminal marks (command, exit code), Git | `git reset --soft HEAD~1` (or any command) exited 0; HEAD moved back one; changes still staged | Predict first ("what happens to your files?"), then do |
| **Auto layout on a card, Figma desktop** | Partial Accessibility (Electron), text and pixels; Figma's MCP for frame properties where enabled | Frame has auto layout; spacing 16; padding 24; children aligned | Guide; critique for spacing taste |
| **Chart from Numbers into Keynote, then mail the deck** | AppleScript in both apps, Files, Mail by Accessibility | Chart exists in the sheet; slide 3 contains a chart; deck exported as PDF; a draft mail has the PDF attached | Guide across three apps; send stays the learner's click |
| **Opening build order in a strategy game** | Pixels and text only (resource counters, timer); input timing | Measured after the match: barracks before 2:00, no idle workers over 10 s | Coach after, never interrupting |

### What each shows

- **DaVinci** is the hard case for v2 and an ordinary one here: the checks are about the clip's Zoom state, read from on-screen text and the diamond's look, or exactly from the MCP server when available. The first lesson makes one grounding call for the keyframe diamond; after that its picture is in the app model.
- **Numbers vs Google Sheets** is the same lesson with two sense plans. Skills learned in one count in the other (same milestone ids), which is how mastery transfers across apps.
- **Terminal** has no interface to point at; the milestones are exit codes and repository state, and the hint ladder's "point" rung types the command into the prompt for the learner to read and run.
- **Figma** mixes exact checks (auto layout on) with taste (does the spacing look right), so the lesson ends with a critique move.
- **The cross-app workflow** is one goal graph whose milestones live in three apps and the file system. Sending the mail is never checked by Clicky pressing Send.
- **The game** shows the coach-after move: senses record a short summary in memory (counter values and timings, not video), and Clicky talks only after the match.

### Cost and speed per lesson (estimates)

Prices at Anthropic API list rates (Opus 5.5 $4 / $20 and Sonnet 5.5 $2 / $10 per million tokens in / out). On a ChatGPT plan the same calls count against the plan instead.

|  | First lesson on a new skill | Same skill again |
| --- | --- | --- |
| Cloud calls | 1 compile + 0 to 3 grounding or fresh looks + optional judge + close; at most 6 | 0 to 1 |
| Cost | About $0.10 to $0.15 | About $0.00 to $0.01 |
| First spoken line | About 3 s (streamed compile) | Under 1 s |
| Feedback after an action | 0.3 s (scripted or Accessibility), 0.4 s (pixels) | Same |
| Cost with an app pack installed | Often 1 compile call, about $0.08 | About $0.00 |

For comparison, Skydive streams the whole desktop to the cloud the entire time, needs a Pro plan, and counts against a weekly hour allowance.

## What changes in the code

New code lives in a `Teach/` group inside `leanring-buddy/`. Every new file that uses `ObservableObject` or `@Published` imports Combine (the project requires it). Rules (policy, checks, fact fusion, scheduling) are plain Swift with no UI, so they are fully unit tested without running the app.

### New files

| File | Holds |
| --- | --- |
| `Senses/SenseAdapter.swift` | The `SenseAdapter` protocol (capabilities, facts, on-demand questions), `SenseFact`, confidence and expiry |
| `Senses/InputSense.swift`, `WindowSense.swift` | Event tap and window list, moved out of `TaskRecorder` and `ClickAlongWalkthrough` |
| `Senses/PixelSense.swift`, `TextSense.swift` | In-memory `SCStream` of the lesson window, tile fingerprints, Vision text on changed tiles |
| `Senses/ElementSense.swift`, `LookSense.swift` | On-device element detector (Core ML), visual questions through Apple's on-device model or an optional local model |
| `Senses/AccessibilitySense.swift`, `MenuBarSense.swift` | One Accessibility reader with `AXObserver` (none exists in the code today), replacing the eight separate readers; menu harvest |
| `Senses/WebSense.swift`, `TerminalSense.swift` | Browser page tree and address; shell integration marks and the opt-in shell hook |
| `Senses/ScriptingSense.swift`, `AppMCPSense.swift`, `FileSense.swift`, `GitSense.swift` | Read-only AppleScript queries, app MCP clients, FSEvents, git state |
| `CapabilityProbe.swift` | Sense plan per app and window area, cached per app version |
| `Situation.swift` | Fact store, fusion and disagreement rules, change notifications |
| `AppModel.swift`, `AppStore.swift` | App models, learned control clues, routes, gotchas, app pack import and export |
| `GoalGraph.swift`, `CheckEvaluator.swift` | Milestones, checks, routes, hints, mistakes; incremental check evaluation |
| `TeachCompiler.swift` | Knowledge gathering, compile prompt, streaming JSON-lines parser, verification, repair, write-back |
| `TutorPolicy.swift`, `TeachingSession.swift` | Move choice; one lesson's state machine and its events to `CompanionManager` |
| `StuckDetector.swift`, `HintLadder.swift` | Generic stuck signals; rung playback through the drawing conductor |
| `LearnerStore.swift`, `FSRSScheduler.swift` | SQLite learner tables, mastery, reviews |
| `SkillLibrary.swift`, `ClickySkillFile.swift` | Every lesson on disk; `.clickyskill` read and write |
| `LessonPillPanel.swift` | The lesson pill in the light panel style |
| `LessonCallBudget.swift` | Per-lesson cloud budget, crop-first grounding, cached answers |

### Existing files

| File | Change |
| --- | --- |
| `CompanionManager.swift` | One `TeachingSession` at a time; push-to-talk during a lesson goes to the session; teach requests detected before the normal answer path |
| `ClickAlongWalkthrough.swift` | Becomes a thin client of the session (its monitors move to `InputSense`); walkthroughs are lessons in Guide mode |
| `TaskRecorder.swift`, `TaskRecording.swift` | Recordings convert to goal graphs; `RecordedControlReader` moves into `AccessibilitySense` |
| `TaskReplay.swift`, `ReplayVisualLocator.swift` | Locators become the app model's control resolver; replay becomes the Show move |
| `PrecisePointingSnapper.swift`, `ScreenDrawingConductor.swift` | Used by hint rungs 2 to 4 unchanged |
| PR 33 `ComputerActions*.swift` | The Show move and hint rung 6; run logs convert to routes |
| `SensitiveScreenAreaDetector.swift`, `ScreenCaptureExclusion.swift` | Applied to every image a lesson sends; never-send apps can't be lesson apps for pixel senses |
| `CompanionPanelView.swift` | "Your skills" list, learner profile editor, sense permissions per app |

## Phases, metrics, risks and open questions

### Phases

Each phase starts only when the gate before it is met.

**Phase 0: The any-app demo (Dec 15 to 19, one PR).**

- Senses: input, windows, pixels, text, Accessibility, and AppleScript for Numbers. Situation v0.
- Goal graph v0 with milestones, outcome checks and routes; compiler v0 (one call, verification against the menu harvest and the replay locator, find-it-together for unknowns).
- Guide and Watch me try; hint rungs 1, 2 and 4; stuck detector v0 (no progress, two wrong clicks, "help"); the lesson pill.
- Three demo lessons on the same code: Numbers (sum and currency), the same lesson in Google Sheets, and the DaVinci slow zoom. If the week runs short, Google Sheets is dropped first.
- **Gate:** each demo runs three times in a row without a stuck loop on Vamsi's Mac, one other person completes each, and hints on the second run are fewer than on the first.

**Phase 1: Foundations (about 3 weeks).** `AXObserver`, menu bar, web and terminal senses; the capability probe with caching; app models and the app store; the full check evaluator; streaming compile; recordings and do-it runs converted to goal graphs; learner store with FSRS and next-day "try alone". **Gate:** TeachBench v0 (20 tasks across native, web, Electron and draws-its-own apps): 80% of milestones verified before teaching in every tier, check verdicts agree with a person 95% of the time, feedback under 0.5 s.

**Phase 2: Any task (about 4 weeks).** Predict and explain, critique, coach after and diagnose moves; cross-app workflows; app MCP, files and git senses; the element detector and the Look sense; app packs. **Gate:** a 10-person pilot where next-day independent success beats a group that watched Clicky do the task.

**Phase 3: Courses (about 4 weeks).** Multi-lesson paths ("learn DaVinci basics in a week"), daily review offers, an opt-in Coach me that notices slow paths, a team skill library. **Gate:** 7-day review completion and pass rate.

**Phase 4: Reach (later).** Windows senses (UI Automation, Windows.Graphics.Capture, Windows OCR) behind the same adapter protocol, community app packs, public TeachBench results.

### Metrics

| Metric | How it is measured | First target |
| --- | --- | --- |
| **Next-day independent success** (headline) | Try alone the next day, no hints, check passes | Clearly above the "watched AI do it" group |
| Hints on the second run | Lowest rung per milestone, run 1 vs run 2 | Clearly fewer on run 2 |
| Check accuracy per app tier | Verdicts vs a person on recorded attempts, split by native, web, Electron, draws-its-own, terminal | 95% in every tier |
| Milestones verified before teaching | Compiler output vs the live app | 80% or more in every tier |
| Transfer | Mastery of a shared milestone in a second app (Numbers to Sheets) | Fewer hints in the second app than in a fresh one |
| Feedback time | Event log | 0.3 s structural, 0.4 s pixels, hints 0.5 s |
| Cloud cost per lesson | Event log | At most 6 calls first time; 0 to 1 on repeat |

### Risks

| Risk | Mitigation |
| --- | --- |
| A check passes when the learner didn't really do it, or fails when they did | Outcome checks from two senses where possible; disagreement logged; `judge` only as a second opinion; TeachBench accuracy gate per tier |
| The model invents a control or menu that doesn't exist in this version | Verification before teaching; repair call with the real menu tree; find-it-together milestones said out loud |
| Pixel and text senses misread small labels in pro apps | Read panel crops at full resolution, accept matches only inside the expected panel, learn the picture after the first find |
| Deep senses vary by app and edition (Resolve's scripting and MCP are Studio-only since 21.1) | Deep senses are a bonus, never required; every milestone has a universal-sense check or a learner check |
| Watching feels creepy | Senses only during a lesson the learner started, a pill listing every sense in use, no typed text, frames never saved or sent unless a fresh look needs a crop, never-send apps respected |
| Battery and CPU during long lessons | Reduced frames, tiles compared in place, capture slowed when nothing changes, text only on changed tiles |
| Too much to build | Phase 0 is one PR; everything after sits behind a measured gate |

### Open questions for Vamsi

- **Demo trio.** Numbers, Google Sheets and DaVinci (recommended, shows native, web and draws-its-own on one engine), or swap one for the terminal or Figma?
- **DaVinci edition.** Is Resolve Studio available for the demo? It adds exact checks through its MCP server, but the free edition must work on its own, so the demo should show free first.
- **Terminal shell hook.** Is an opt-in hook that Clicky installs in the learner's shell acceptable, or terminal lessons only in apps with built-in shell integration (iTerm2, Ghostty, VS Code)?
- **Learner memory sync** across Macs: stay on one Mac, or optional encrypted sync?
- **Pitch line.** "Skydive does it for you. Clicky teaches you, in any app, and checks it stuck."

## Sources

- [Screen2AX: Vision-Based Approach for Automatic macOS Accessibility Generation](https://arxiv.org/html/2507.16704v1) (MacPaw): share of apps with full, partial and no Accessibility; on-device element detection about 0.2 s per screen.
- [Electron accessibility docs](https://www.electronjs.org/docs/latest/tutorial/accessibility): `AXManualAccessibility` for assistive apps.
- [What's new in the Foundation Models framework, WWDC26](https://developer.apple.com/videos/play/wwdc2026/241/) and [Callstack: on-device AI after WWDC 2026](https://www.callstack.com/blog/on-device-ai-after-wwdc-2026-whats-new): image input for the on-device model, Macs with M3 or later.
- [DaVinci Resolve 21.1: MCP server, scripting moves to Studio](https://www.cined.com/davinci-resolve-21-1-released-ai-assistant-integration-via-mcp-individual-hdr-trims-and-python-scripting-moves-to-studio/) (CineD, Sep 9, 2026).
- [Adobe launches a local MCP for Creative Cloud apps](https://techcrunch.com/2026/11/10/adobe-adds-more-ai-to-its-products-and-launches-an-mcp/) (TechCrunch, Nov 10, 2026) and [Figma's MCP server](https://www.figma.com/blog/4-ways-were-using-our-mcp-server-at-figma/).
- [ScreenSpot-Pro leaderboard, December 2026](https://www.benchmarkalmanac.com/benchmarks/screenspot-pro/): small open models (Qwen3.5 2B to 9B) at about 55 to 65% on pro-app grounding; frontier models far higher.
- Shell integration marks: [VS Code terminal shell integration](https://code.visualstudio.com/docs/terminal/shell-integration), [iTerm2](https://iterm2.com/3.1/documentation-escape-codes.html), [Windows Terminal](https://learn.microsoft.com/en-us/windows/terminal/tutorials/shell-integration).
- [Open Spaced Repetition (FSRS)](https://github.com/open-spaced-repetition) and [agentskills.io](https://agentskills.io/) (the open Agent Skills format).
- [Anthropic pricing](https://www.anthropic.com/pricing).
- Earlier Clicky docs this replaces or builds on: "Teach me anything" (v2), the teaching architecture report, the Show me once plan, the Skydive comparison. Clicky's code on main and PRs 33, 36, 37, 38.
- Learning-science ideas (gradual release, worked examples then fading, retrieval practice, spacing, predict-observe-explain) are summarized from general knowledge, not from pages opened for this doc.
