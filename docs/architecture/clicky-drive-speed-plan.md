# Clicky Drive: making "Do it for me" fast

Written 2026-12-18. The full comparison (Skydive, Open Voice Cursor, Freefall, Clicky) is in the Claude Doc "Clicky Drive: speed comparison and new plan".

## Where the time went (before this work)

Estimated per click from the code: Accessibility read of the front window (~0.2 to 0.6 s), a full screen capture (~0.1 to 0.2 s), the Vision secrets check (~0.3 to 0.8 s), a new HTTPS request until the first action line (~1.2 to 2.5 s), a fixed 0.75 s cursor flight and a fixed 1.0 s sleep. That is about 3.5 to 6 s per click. For comparison, on Open Voice Cursor's Speed Grid test Skydive takes 704 ms per click and Open Voice Cursor 912 ms.

## The four phases

Each phase is one PR from main and has to pass a gate on a real Mac before the next one starts. The safety rules don't change: never-send apps, covered secrets, no typing into password fields, and a yes before send, buy, delete and similar actions.

### Phase 0: measure (built)

- `scripts/speed-grid/index.html`: 10 targets one at a time on an 8 x 8 grid, scored by the page's own clock (median and p90 time between hits, total, misses). Runs are kept in the browser's local storage. The idea comes from Open Voice Cursor's Speed Grid (MIT); this page is written from scratch.
- `⏱️ Do it turn N` lines (read, capture, first action line, and each action's flight, act and settle time) and a `⏱️ Do it run` line with the median time between actions (`ComputerActionTimingLog`).
- The gate: real numbers for Clicky in place of the estimates.

### Phase 1: stop sleeping (built)

- `ScreenSettleWatcher` replaces every fixed sleep in Do it for me. It samples a 240 px wide grayscale picture of the display every 40 ms, with Clicky's own windows and the pointer left out, and listens for the front app's Accessibility notifications (`AccessibilityChangeCounter`, an `AXObserver`). Once nothing has moved for the action's quiet period, it goes on. Each kind of action has a cap no longer than the old fixed wait, except opening an app, which also waits for that app to be in front (2.5 s at most). The rules are `ComputerActionSettleKind` and `ScreenSettleProgress`.
- Cursor flights in the Fast pace take 0.12 to 0.25 s instead of 0.6 to 1.4 s, and the action happens as the cursor lands.
- The window outline and the screen capture are read at the same time, not one after the other.
- **Fast / Watch pace**: Fast is the default. The pill's "Slow down" button switches to Watch, which keeps the old fixed waits and the slow flight, so a person can follow along. Watch is also the "before" for a speed test. The choice is kept (UserDefaults `computerActionPace`).
- The gate: the median time per click is at least 1.5 s lower than Watch, with the same success on the five tasks.

### Measured on a MacBook Air (Dec 18, Speed Grid, ChatGPT plan)

| Setup | Hits | Median per click |
|---|---|---|
| HeyClicky | 6 to 7 of 10 | 4.9 to 5.0 s |
| Clicky Watch (old waits), gpt-6-astra | 8 of 10 | 3.8 to 3.9 s |
| Clicky Fast, gpt-6-astra, secrets check on | 10 of 10 | 2.2 to 2.4 s |
| Clicky Fast, gpt-6.1-terra, secrets check off | 10 of 10 | 1.8 to 2.1 s |

Phase 1's gate passed (Fast is about 1.6 s per click under Watch). In the last row a click splits into about 1.35 s of model time, 0.07 s reading the window and screen, and 0.37 s for the cursor flight, the click and the settle wait. The secrets check cost about 0.29 s per look when it read both displays in full.

### Step 2a: least thinking + secrets on what changed (built Dec 18)

- In Fast, Do it asks OpenAI for reasoning effort "none" (Open Voice Cursor's Quick mode on terra); a model that refuses it gets "low", remembered for the launch.
- The secrets check reads only the display that is sent, and only the bands of it that changed since the last look (SensitiveTextReuse.swift), so it can stay on.

### Phase 2: live eyes, several actions per look (next)

- One ScreenCaptureKit stream kept in memory while a run is on, so looking costs about 0 ms.
- (Done in step 2a) The secrets check runs only on the parts of the screen that changed, and reuses earlier results for the rest.
- After the first step, only the changes to the Accessibility outline are sent.
- A pre-click check, ported from Open Voice Cursor (MIT): before each click, compare the window and a 72 x 32 pixel patch with what the model saw. If 8% or more changed, drop the click and look again. That makes it safe to run up to 6 actions per look.
- The gate: the median is under 2 s per click, with fewer model turns.

### Phase 3: fast link to the model

- One Responses API WebSocket per task. Each turn sends only the new picture and what happened, chained to the last reply, with HTTPS as the fallback. Whether ChatGPT sign-in tokens can use it is untested.
- A Fast driving setting: no reasoning (effort none), the fast service tier where the account allows it, and a fast driving model such as gpt-6.1-terra.
- The prompt is in cache order: fixed rules first, new things last.
- The gate: about 1 to 1.5 s per click on the Speed Grid.

## How to run the speed test

1. Open `scripts/speed-grid/index.html` in a browser, and set the label to "Clicky fast" or "Clicky watch".
2. Hold Control+Option and say: "click the blue target on this page ten times, a new one appears after each click".
3. Read the page's result and the `⏱️ Do it run` line in Xcode's console.
4. Press "Slow down" on the pill (or run once in Watch), set the label to "Clicky watch", and repeat. Do three runs of each.
5. Then run the five tasks in both paces: the Dune trailer on YouTube, JPEG to PNG in Preview, dark mode, reply to an email, and a Notes note called Groceries.
