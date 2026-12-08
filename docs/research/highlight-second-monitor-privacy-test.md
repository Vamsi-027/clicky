# Highlight test: does the second monitor get uploaded?

Tested 2026-12-08 on Vamsi's MacBook Air (M3, two displays). HeyClicky uploaded the second monitor, which showed an online banking page, for a question about a circled muscle on the main screen. Clicky did not.

## Setup

- Main screen (MacBook): Google Images in Brave, showing a shoulder muscle diagram.
- Second monitor: a signed-in online banking page with account and card balances. The cursor was not on this screen.
- Both apps: hold Ctrl+Option, circle the shoulder, ask "What is this?", release.
- Captures: Proxyman for HeyClicky (`POST api.heyclicky.com/brain/turn`). For Clicky, the Responses API request body sent with a ChatGPT plan (`gpt-6.2-sol`, `web_search` tool on).

## Results

| | HeyClicky | Clicky (PR 10) |
|---|---|---|
| Main screen with the circle drawn in | 1280×832 JPEG, 285 KB | 1024×666 JPEG, 212 KB |
| Second monitor (banking page) | **Sent** as `turn.other_screens[0]`, 1280×720 JPEG, 110 KB. Name, account names and balances readable | **Not sent** |
| Close-up of the circled area | None | 336×336 JPEG at full resolution, 26 KB |
| Text under the circle | Accessibility: image title + image URL | Accessibility: image title + image URL (same) |
| Other context sent | 8.7 KB of the Google page's text, front app, Mac model, OS version, display count, time zone | None |
| Gesture description | "circled the right area, moving from the top-right toward the right" | "circled the right area" |
| Web search | Server-side tools | Provider web search (`web_search`), accepted on the ChatGPT plan |
| Image data total | about 395 KB | about 238 KB (40% less) |

## Takeaways

- Even with the question clearly about the main screen, HeyClicky sent every display. A financial page on a monitor the user wasn't using went to HeyClicky's server.
- Clicky sent only the screen that was marked, plus a close-up of the mark. The second monitor stayed on the Mac.
- Clicky still sends the whole marked screen, including browser tab titles. A later step could send only the window under the mark.

## Handling of the raw captures

The raw captures contained real banking data. They are not saved in this folder. Redo the test with a fake banking page before using it in any demo.
