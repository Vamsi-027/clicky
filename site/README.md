# Clicky download page

A plain static page (HTML, CSS and a little JavaScript, no build step) where people download Clicky for Mac. It follows the app's own look: light, blue and white, the blue cursor, keycaps, the dotted graph-paper strip from onboarding, and the app's ring, underline and label-pill marks.

- `index.html`, `styles.css`, `site.js`: the page. `tokens.css` holds every colour, font and size; `base.css` the shared base rules (both from the Hallmark design skill).
- Download buttons start on `github.com/Vamsi-027/clicky/releases/latest` and, when GitHub's API answers, switch to the newest release's `.dmg` file and show its version and size. Publish a DMG with `./scripts/release.sh path/to/Clicky.app --unsigned --publish` (or `--publish` once it's notarized) and the page picks it up with no edit.
- The demo clip goes in `media/clicky-demo.mp4`. Until it exists the page shows a quiet "the demo clip goes here" note.
- While the DMG is unsigned, the install steps tell people to use System Settings, Privacy & Security, Open Anyway. Edit step 2 and 3 in `index.html` once releases are notarized.

Preview locally: `python3 -m http.server --directory site 4173`, then open http://localhost:4173.

Publishing: hosted on Vercel. Import `Vamsi-027/clicky` in Vercel once with Root Directory `site` and Framework Preset "Other" (no build command, no output directory). Every push to `main` then deploys the site, and every other branch gets a preview link. `site/vercel.json` turns on clean URLs and caches `media/` for a week.
