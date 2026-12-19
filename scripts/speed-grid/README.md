# Clicky Speed Grid

A local speed test for "Do it for me" (Clicky Drive, see `docs/architecture/clicky-drive-speed-plan.md`).

Open `index.html` in a browser, then hold Control+Option and say: "click the blue target on this page ten times, a new one appears after each click". Ten targets appear one at a time on an 8 x 8 grid, so Clicky has to look again before each click. The page's own clock gives the median and p90 time between hits, the total from the first hit to the last, and misses. Ten hits within 30 seconds pass. Set the label (for example "Clicky fast" or "Clicky watch") before each run; runs are kept in the browser's local storage.

Compare the result with the `⏱️ Do it run` line in Xcode's console, which splits each step into reading, capturing, the model, the cursor flight and the wait.

The idea comes from Open Voice Cursor's Speed Grid (github.com/voice-cursor/open-voice-cursor, MIT). This page is written from scratch, so its numbers are comparable in spirit, not to the millisecond. For reference, that project measured Skydive at 704 ms and Open Voice Cursor at 912 ms between hits.
