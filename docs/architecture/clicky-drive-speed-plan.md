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
| Step 2a, gpt-6.1-terra, secrets check on | 10 of 10 | 2.0 to 2.2 s |
| Step 2a, gpt-6.1-terra, secrets check off | 10 of 10 | 1.8 to 1.9 s |

Phase 1's gate passed (Fast is about 1.6 s per click under Watch). In the last row a click splits into about 1.35 s of model time, 0.07 s reading the window and screen, and 0.37 s for the cursor flight, the click and the settle wait. The secrets check cost about 0.29 s per look when it read both displays in full.

### Step 2a: least thinking + secrets on what changed (built Dec 18)

- In Fast, Do it asks OpenAI for reasoning effort "none" (Open Voice Cursor's Quick mode on terra); a model that refuses it gets "low", remembered for the launch.
- The secrets check reads only the display that is sent, and only the bands of it that changed since the last look (SensitiveTextReuse.swift), so it can stay on.

Step 2a result: reasoning "none" is taken by gpt-6.1-terra but saves at most 0.1 s against "low". Reading only the changed bands costs about the same as the whole display (Vision has a ~0.2 s floor per call), so the secrets check still adds about 0.2 s a click. The model request (about 1.3 s) is now most of each click.

### Step 2b: smaller requests on one open connection (built Dec 18, not yet measured)

- One Responses API WebSocket per Do it task (LinkedModelConversation.swift). It opens when the run starts, during the first look. Each later turn names the reply before it (`previous_response_id`) and sends only what's new: the steps done since that reply, what the user said, the new screenshot, and the outline's changes. `store: false` holds; the server keeps the earlier turns in memory for that connection only. OpenAI's Sign in with ChatGPT notes allow WebSocket continuation within one authenticated connection.
- Controls keep their numbers between looks (`ComputerActionElementNumbering`: role, name and which one of its kind), so unchanged outline lines read the same and are left out (ComputerActionOutlineChanges.swift). The header always goes; a new window or page, changes longer than half the outline, or every fourth look send the whole outline.
- A turn whose earlier turns were lost (connection closed, `previous_response_not_found`, any error on a linked turn) is sent again in full on a fresh chain; twice in a row, or no connection at all, and the run goes back to HTTP (and later runs this launch skip the WebSocket).
- When Clicky stops reading a reply after its first screen-changing action, the reply still finishes on the server; the next turn waits for it (at most 5 s) and tells the model only the done steps ran.
- Measured: the link works on the ChatGPT plan, but no faster (2.1 to 2.2 s between clicks): the screenshot is 0.18 of 0.19 MB and every picture stays in the connection's conversation. So linked turns now send the screenshot only when the outline isn't enough (the model asks with look(), a pixel click, a thin outline, a new page).
- The ⏱️ turn line says how each request went out, e.g. "sent WebSocket, builds on the last reply, outline changes (4 lines)".

- Measured with screenshots only when needed (Dec 18): 10/10, median 1.28 to 1.41 s between clicks, linked turns 0.00 MB, the model's first action line about 0.65 to 0.9 s. Inside the 1 to 1.5 s gate (secrets off).
- Real task (secrets on): the Dune trailer on YouTube in 13.0 s with 5 model turns, but 2 of them were only wait(3): Clicky looked before the page had loaded.

### Step 2d: wait for the page to load (built Dec 18, not yet measured)

- After a click, key, link or opened page, a still screen only counts once the browser says its page has loaded (`AXLoaded` and `AXLoadingProgress` on the page's `AXWebArea`), up to 6 s.
- A click on a link in a browser waits for 0.35 s of stillness instead of 0.12 s, because a web app's next view (YouTube) arrives after a network pause with nothing moving and without the browser reporting a load.
- The prompt says Clicky already waits for pages, so wait() is only for a screen that is clearly still loading.
- Expected: the YouTube task drops from 5 model turns to 3, about 10 s.
- First run (Dec 18): the page-load wait held the opened page (931 ms, "after page load"), but YouTube filled in its results after saying loaded, so the model still waited once; the video click waited the full 2.6 s because the playing video kept the screen moving. So after opening a page or a link, Clicky now also waits until the page's element count stops growing (two readings 0.25 s apart), and from 1 s a ready page ends the wait even while a video plays.
- Second run (Dec 18): 16.7 s and 4 turns (no wasted key press), but the opened results page sat at 150 elements for half a second on a network wait, so the model still saw it empty and waited; and after the video click, comments loading under the video kept the page "growing" until the 4 s limit.

### Step 2e: smarter page-ready rule and the model's wait() (built Dec 18, not yet measured)

- Only on-screen page elements are counted (inside the window's visible part), so content filling in below the fold doesn't hold the wait.
- An opened page must hold still for a full second (four readings). After a link click, once the page says loaded, growth stops holding the wait after 1.5 s, so a playing video's page ends the wait at about 1.5 s instead of 4 s.
- The model's `wait(s)` in a browser first waits for the page or screen to change at all, then settles, never past s. Before, it ended after 0.6 s of stillness and the model could see the same empty page again.
- Third run (Dec 18): 13.0 s, 5 turns. Brave shows only about 140 page elements on YouTube even after the results load, so the element count can't see them arrive; the model still waited twice.

### Step 3a: several actions per look (built Dec 18, not yet measured)

- From Open Voice Cursor (MIT): one reply may plan up to 6 actions on controls already on screen. After a click, key or scroll, the next action runs only if a 72 x 32 pt patch around its target still matches the turn's look (at most 8% changed); a key press or untargeted typing, or a failed check, stops and looks again. open_url, open_app and look() always end the reply. done(...) may follow a click, so "click the video, done" is one turn.
- Expected: fewer model turns on forms, menus already open, and finishing tasks; the Speed Grid is unchanged (each target appears only after the click).

### Phase 2: live eyes, several actions per look (next)

- One ScreenCaptureKit stream kept in memory while a run is on, so looking costs about 0 ms.
- (Done in step 2a) The secrets check runs only on the parts of the screen that changed, and reuses earlier results for the rest.
- (Done in step 2b) After the first step, only the changes to the Accessibility outline are sent.
- A pre-click check, ported from Open Voice Cursor (MIT): before each click, compare the window and a 72 x 32 pixel patch with what the model saw. If 8% or more changed, drop the click and look again. That makes it safe to run up to 6 actions per look.
- The gate: the median is under 2 s per click, with fewer model turns.

### Phase 3: fast link to the model

- (Done in step 2b) One Responses API WebSocket per task. Each turn sends only the new picture and what happened, chained to the last reply, with HTTPS as the fallback.
- A Fast driving setting: no reasoning (effort none), the fast service tier where the account allows it, and a fast driving model such as gpt-6.1-terra.
- The prompt is in cache order: fixed rules first, new things last.
- The gate: about 1 to 1.5 s per click on the Speed Grid.

## How to run the speed test

1. Open `scripts/speed-grid/index.html` in a browser, and set the label to "Clicky fast" or "Clicky watch".
2. Hold Control+Option and say: "click the blue target on this page ten times, a new one appears after each click".
3. Read the page's result and the `⏱️ Do it run` line in Xcode's console.
4. Press "Slow down" on the pill (or run once in Watch), set the label to "Clicky watch", and repeat. Do three runs of each.
5. Then run the five tasks in both paces: the Dune trailer on YouTube, JPEG to PNG in Preview, dark mode, reply to an email, and a Notes note called Groceries.
