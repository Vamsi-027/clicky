# Clicky download page

A plain static page (HTML, CSS and a little JavaScript, no build step) where people download Clicky for Mac. Playful look in the app's own blue and white, made with the Hallmark design skill: a little blue cursor mascot with eyes that follow the mouse, hand-drawn rings and notes, keycaps, and Clicky showing off its tricks on the page itself.

- `index.html`, `styles.css`, `site.js`: the page. `tokens.css` holds every colour, font and size (Bricolage Grotesque, Figtree, Caveat for the hand notes); `base.css` the shared base rules.
- Sections: white top bar (mascot logo, centred links in a pale-blue track with a keycap that slides to the hovered or current section, sound button, "Get it free"), hero with the desk scene, blue band of example questions, "Five tricks, zero tutorials" bento, privacy, blue closing band, big "clicky" footer.
- Scroll show-off (`pageShows` in `site.js`): a small eyed Clicky follows the mouse, and as each part reaches the middle of the screen (once each, in order) it flies there and rings, underlines, draws arrows, types notes, sticks a sticky note, checks things off or spotlights, with the app's drawing sounds. White ink on the blue bands. Reduced motion turns it off.
- Sounds: the app's own macOS Pop / Tink / Bottle as WAVs in `media/sounds/`, volume 0.15, start after the visitor's first click or key press; the speaker button turns them off (remembered in localStorage).
- Download buttons (`[data-download]`) start on `github.com/Vamsi-027/clicky/releases/latest` and, when GitHub's API answers, switch to the newest release's `.dmg` and show its version and size. Publish a DMG with `./scripts/release.sh path/to/Clicky.app --unsigned --publish` (or `--publish` once notarized) and the page picks it up with no edit.

Preview locally: `python3 -m http.server --directory site 4173`, then open http://localhost:4173.

Publishing: hosted on Vercel (project Root Directory `site`, Framework Preset "Other", no build). Every push to `main` deploys the site; other branches get preview links. `site/vercel.json` turns on clean URLs and caches `media/` for a week.
