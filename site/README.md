# Clicky download page

A plain static page (HTML, CSS and a little JavaScript, no build step) where people download Clicky for Mac. Playful look in the app's own blue and white, made with the Hallmark design skill: a little blue cursor mascot with eyes that follow the mouse, hand-drawn rings and notes, keycaps, and Clicky showing off its tricks on the page itself.

- `index.html`, `styles.css`, `site.js`: the page. `tokens.css` holds every colour, font and size; `base.css` the shared base rules. Two self-hosted fonts in `fonts/` (OFL): Shantell Sans, a marker hand whose informal axis is calm for headings and scribbly for Clicky's notes, and Figtree for body text.
- Sections: white top bar (mascot logo, centred links in a pale-blue track with a keycap that slides to the hovered or current section, "Get it free"), hero with the desk scene, blue band of example questions, "Ten tricks, zero tutorials" stage (pick a trick, Clicky plays it once on a pretend screen; every feature in the app README) and a three-point "quick" strip, "A cursor with feelings" (the nine cursor moods from the app, each face drawn in SVG by `drawMoodFace` with the `--mood-*` color tokens, played once when seen and on hover), privacy, blue closing band, big "clicky" footer.
- Scroll show-off (`pageShows` in `site.js`): a small eyed Clicky follows the mouse, and as each part reaches the middle of the screen (once each, in order) it flies there and rings, underlines, draws arrows, types notes, sticks a sticky note, checks things off or spotlights. White ink on the blue bands. Nothing loops forever: the desk show and the replay steps play once when seen and again on hover. Reduced motion turns it all off.
- Download buttons (`[data-download]`) start on `github.com/Vamsi-027/clicky/releases/latest` and, when GitHub's API answers, switch to the newest release's `.dmg` and show its version. Publish a DMG with `./scripts/release.sh path/to/Clicky.app --unsigned --publish` (or `--publish` once notarized) and the page picks it up with no edit.

Also: `404.html` (Clicky looking a bit lost), `media/share.png` (1200x630 social card), `theme-color` and a `::selection` colour. The page follows the Unvibe rules too (no gradients, no eyebrows, one brand blue for the action and Clicky's ink, every text pair WCAG AA).

Preview locally: `python3 -m http.server --directory site 4173`, then open http://localhost:4173.

Publishing: hosted on Vercel (project Root Directory `site`, Framework Preset "Other", no build). Every push to `main` deploys the site; other branches get preview links. `site/vercel.json` turns on clean URLs and caches `media/` for a week.
