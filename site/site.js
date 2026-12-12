// Clicky download page. Plain script, no build step, so Vercel serves the
// folder as it is. Everything here is an extra: with scripting off the page
// reads in full and the download buttons still go to the latest GitHub release.
// It runs the download links, the mascot's eyes, its little show on the desk,
// the replay steps, the hold keys, the drawing sounds, the nav and the
// page-wide Clicky that shows off on each section as it scrolls in.
// ── Download buttons: point straight at the newest DMG ──────────────────────
// The buttons start on github.com/…/releases/latest. If GitHub's API answers,
// they link to the .dmg file itself and the line under the hero says which
// version it is. Any failure keeps the release page link, which still works.
const githubLatestReleaseApiUrl = 'https://api.github.com/repos/Vamsi-027/clicky/releases/latest';

async function pointDownloadButtonsAtLatestDmg() {
  try {
    const latestReleaseResponse = await fetch(githubLatestReleaseApiUrl, { headers: { Accept: 'application/vnd.github+json' } });
    if (!latestReleaseResponse.ok) return;
    const latestRelease = await latestReleaseResponse.json();
    const dmgAsset = (latestRelease.assets || []).find((asset) => asset.name.toLowerCase().endsWith('.dmg'));
    if (!dmgAsset) return;

    document.querySelectorAll('[data-download]').forEach((downloadButton) => {
      downloadButton.href = dmgAsset.browser_download_url;
    });

    const releaseMetaLine = document.querySelector('[data-release-meta]');
    if (releaseMetaLine) {
      const dmgSizeInMegabytes = Math.max(1, Math.round(dmgAsset.size / 1_000_000));
      const versionName = (latestRelease.tag_name || '').replace(/^v/i, '');
      releaseMetaLine.textContent = `Version ${versionName}, ${dmgSizeInMegabytes}\u00a0MB. Free and open source. macOS 14.2 or later.`;
    }
  } catch {
    // Offline or rate limited: the release page link stays.
  }
}
pointDownloadButtonsAtLatestDmg();

const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

// ── Drawing sounds: the app's own Pop and Tink, after the first click ──
const penSounds = (() => {
  let audioContext = null;
  const decodedSounds = {};
  let soundsAreOn = localStorage.getItem('clickyDrawingSoundsOn') !== 'false';
  const soundToggleButton = document.querySelector('[data-sound-toggle]');
  function showSoundState() {
    if (!soundToggleButton) return;
    soundToggleButton.setAttribute('aria-pressed', String(soundsAreOn));
    soundToggleButton.title = soundsAreOn ? 'Turn drawing sounds off' : 'Turn drawing sounds on';
  }
  async function unlock() {
    if (audioContext) return;
    audioContext = new AudioContext();
    for (const soundName of ['pop', 'tink', 'bottle']) {
      try {
        const response = await fetch(`media/sounds/${soundName}.wav`);
        decodedSounds[soundName] = await audioContext.decodeAudioData(await response.arrayBuffer());
      } catch (soundLoadError) { /* stays silent */ }
    }
  }
  ['pointerdown', 'keydown'].forEach((eventName) => window.addEventListener(eventName, unlock, { once: true }));
  soundToggleButton?.addEventListener('click', () => {
    soundsAreOn = !soundsAreOn;
    localStorage.setItem('clickyDrawingSoundsOn', String(soundsAreOn));
    showSoundState();
  });
  showSoundState();
  return {
    play(soundName) {
      if (!soundsAreOn || !audioContext || !decodedSounds[soundName]) return;
      const source = audioContext.createBufferSource();
      const volume = audioContext.createGain();
      volume.gain.value = 0.15;
      source.buffer = decodedSounds[soundName];
      source.connect(volume).connect(audioContext.destination);
      source.start();
    },
  };
})();

// ── Eyes that follow the visitor's pointer ──
const pupilRestingCenters = [...document.querySelectorAll('[data-pupil]')].map((pupil) => ({
  pupil, centerX: Number(pupil.getAttribute('cx')), centerY: Number(pupil.getAttribute('cy')),
}));
window.addEventListener('pointermove', (pointerEvent) => {
  pupilRestingCenters.forEach(({ pupil, centerX, centerY }) => {
    const eyeRectangle = pupil.closest('svg').getBoundingClientRect();
    const eyeCenterX = eyeRectangle.left + eyeRectangle.width / 2;
    const eyeCenterY = eyeRectangle.top + eyeRectangle.height * 0.58;
    const angleToPointer = Math.atan2(pointerEvent.clientY - eyeCenterY, pointerEvent.clientX - eyeCenterX) + (35 * Math.PI) / 180;
    pupil.setAttribute('cx', String(centerX + Math.cos(angleToPointer) * 4));
    pupil.setAttribute('cy', String(centerY + Math.sin(angleToPointer) * 4));
  });
});

// ── The mascot's show on the desk ──
const desk = document.querySelector('[data-desk]');
const deskMascot = desk?.querySelector('[data-mascot]');
const deskMascotLine = desk?.querySelector('[data-mascot-line]');
const deskInk = desk?.querySelector('[data-desk-ink]');
const wait = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

function rectangleInsideDesk(element) {
  const deskRectangle = desk.getBoundingClientRect();
  const elementRectangle = element.getBoundingClientRect();
  return { left: elementRectangle.left - deskRectangle.left, top: elementRectangle.top - deskRectangle.top, width: elementRectangle.width, height: elementRectangle.height };
}

function moveMascotNear(element, sayLine) {
  const target = rectangleInsideDesk(element);
  deskMascot.style.translate = `${target.left + Math.min(target.width * 0.55, 90)}px ${target.top + target.height - 14}px`;
  deskMascotLine.textContent = sayLine;
}

function drawPen(pathData, box, viewBox) {
  const svgNamespace = 'http://www.w3.org/2000/svg';
  const penSvg = document.createElementNS(svgNamespace, 'svg');
  penSvg.setAttribute('viewBox', viewBox);
  penSvg.setAttribute('preserveAspectRatio', 'none');
  Object.assign(penSvg.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
  const penPath = document.createElementNS(svgNamespace, 'path');
  penPath.setAttribute('d', pathData);
  penSvg.appendChild(penPath);
  deskInk.appendChild(penSvg);
  const penLength = penPath.getTotalLength();
  penPath.style.strokeDasharray = String(penLength);
  penPath.style.strokeDashoffset = String(penLength);
  penPath.getBoundingClientRect();
  penPath.style.transition = 'stroke-dashoffset 800ms cubic-bezier(0.65, 0, 0.35, 1)';
  penPath.style.strokeDashoffset = '0';
  penSounds.play('pop');
}

function ringAround(element) {
  const target = rectangleInsideDesk(element);
  drawPen('M16 36 C 8 16, 70 4, 122 6 C 172 8, 197 22, 190 39 C 183 55, 118 58, 68 55 C 28 52, 4 43, 12 28 C 18 18, 44 10, 70 9',
    { left: target.left - 14, top: target.top - 12, width: target.width + 28, height: target.height + 24 }, '0 0 200 60');
}

function addInkNote(className, text, left, top) {
  const note = document.createElement('span');
  note.className = className;
  note.textContent = text;
  Object.assign(note.style, { left: `${left}px`, top: `${top}px` });
  deskInk.appendChild(note);
  penSounds.play('tink');
}

async function clearInk() {
  deskInk.querySelectorAll('*').forEach((mark) => mark.classList.add('ink-fade'));
  await wait(480);
  deskInk.replaceChildren();
}

// The desk show plays once when the desk comes into view and leaves its marks up,
// like a finished answer. Pointing at the desk plays it again. No endless loop.
let deskShowIsPlaying = false;
async function performOnTheDesk() {
  if (deskShowIsPlaying) return;
  deskShowIsPlaying = true;
  const exportButton = desk.querySelector('[data-spot="export"]');
  const snacksRow = desk.querySelector('[data-spot="total"]');
  await clearInk();
  moveMascotNear(exportButton, 'Right here, boss.');
  await wait(1000);
  ringAround(exportButton);
  await wait(1700);
  const snacksBox = rectangleInsideDesk(snacksRow);
  moveMascotNear(snacksRow, 'Also… this number.');
  await wait(1000);
  drawPen(`M0 0 L ${snacksBox.width} 0`, { left: snacksBox.left, top: snacksBox.top + snacksBox.height - 4, width: snacksBox.width, height: 6 }, `0 -3 ${snacksBox.width} 6`);
  await wait(700);
  addInkNote('ink-sticky', 'we need to talk', snacksBox.left + snacksBox.width - 150, snacksBox.top + snacksBox.height + 18);
  await wait(1800);
  deskMascotLine.textContent = 'Point here to see it again.';
  deskShowIsPlaying = false;
}
function playOnceWhenSeen(element, play) {
  const seenObserver = new IntersectionObserver((entries) => {
    if (entries.some((entry) => entry.isIntersecting)) { seenObserver.disconnect(); play(); }
  }, { threshold: 0.45 });
  seenObserver.observe(element);
}
if (desk && !prefersReducedMotion) {
  playOnceWhenSeen(desk, performOnTheDesk);
  desk.addEventListener('pointerenter', () => { if (desk.dataset.played) performOnTheDesk(); });
  desk.addEventListener('pointerleave', () => { desk.dataset.played = 'yes'; });
}

// ── Replay steps tick along ──
const replaySteps = [...document.querySelectorAll('[data-replay] [data-step]')];
// The last list item is Clicky's note, not a step.
let replayStepNow = 0;
// Ticks through the steps once when seen, then rests on "your turn". Hover plays it again.
let replayIsPlaying = false;
async function playReplayOnce() {
  if (replayIsPlaying) return;
  replayIsPlaying = true;
  for (replayStepNow = 0; replayStepNow <= replaySteps.length; replayStepNow += 1) {
    replaySteps.forEach((step, stepIndex) => {
      step.dataset.state = stepIndex < replayStepNow ? 'done' : stepIndex === replayStepNow ? 'now' : '';
    });
    await wait(1100);
  }
  replayIsPlaying = false;
}
const replayList = document.querySelector('[data-replay]');
if (replayList && !prefersReducedMotion) {
  playOnceWhenSeen(replayList, playReplayOnce);
  replayList.closest('.tile')?.addEventListener('pointerenter', playReplayOnce);
} else {
  replaySteps.forEach((step) => { step.dataset.state = 'done'; });
}

// ── Hold keys: a pretend push-to-talk ──
const holdKeysButton = document.querySelector('[data-try-keys]');
const holdStatus = document.querySelector('[data-try-status]');
const holdStatusResting = holdStatus?.textContent;
function pressHoldKeys() { holdKeysButton.setAttribute('aria-pressed', 'true'); holdStatus.textContent = 'Listening… well, pretending to.'; }
function releaseHoldKeys() {
  if (holdKeysButton.getAttribute('aria-pressed') !== 'true') return;
  holdKeysButton.setAttribute('aria-pressed', 'false');
  holdStatus.textContent = 'On your Mac I’d answer. Here I just wink.';
  setTimeout(() => { holdStatus.textContent = holdStatusResting; }, 3200);
}
holdKeysButton?.addEventListener('pointerdown', pressHoldKeys);
holdKeysButton?.addEventListener('keydown', (keyEvent) => { if (keyEvent.key === ' ' || keyEvent.key === 'Enter') { keyEvent.preventDefault(); pressHoldKeys(); } });
holdKeysButton?.addEventListener('keyup', (keyEvent) => { if (keyEvent.key === ' ' || keyEvent.key === 'Enter') releaseHoldKeys(); });
['pointerup', 'pointerleave'].forEach((eventName) => holdKeysButton?.addEventListener(eventName, releaseHoldKeys));
window.addEventListener('keydown', (keyEvent) => { if (keyEvent.ctrlKey && keyEvent.altKey) pressHoldKeys(); });
window.addEventListener('keyup', (keyEvent) => { if (keyEvent.key === 'Control' || keyEvent.key === 'Alt') releaseHoldKeys(); });

// ── Nav: a white puck slides under the hovered or current link ──
const navLinkList = document.querySelector('[data-nav-links]');
const navPuck = document.querySelector('[data-nav-puck]');
const headerBar = document.querySelector('[data-bar]');
let currentNavLink = null;
function movePuckTo(navLink) {
  if (!navLink) { navPuck.style.opacity = '0'; return; }
  const listRectangle = navLinkList.parentElement.getBoundingClientRect();
  const linkRectangle = navLink.getBoundingClientRect();
  navPuck.style.width = `${linkRectangle.width}px`;
  navPuck.style.translate = `${linkRectangle.left - listRectangle.left}px 0`;
  navPuck.style.opacity = '1';
}
navLinkList?.querySelectorAll('a').forEach((navLink) => {
  navLink.addEventListener('pointerenter', () => movePuckTo(navLink));
  navLink.addEventListener('focus', () => movePuckTo(navLink));
});
navLinkList?.addEventListener('pointerleave', () => movePuckTo(currentNavLink));
const sectionsInTheNav = [...navLinkList.querySelectorAll('a[href^="#"]')].map((navLink) => ({ navLink, section: document.querySelector(navLink.getAttribute('href')) }));
function markCurrentSection() {
  headerBar.dataset.scrolled = String(window.scrollY > 8);
  let sectionNow = null;
  sectionsInTheNav.forEach((entry) => { if (entry.section && entry.section.getBoundingClientRect().top < window.innerHeight * 0.4) sectionNow = entry; });
  const navLinkNow = sectionNow ? sectionNow.navLink : null;
  if (navLinkNow === currentNavLink) return;
  currentNavLink?.removeAttribute('aria-current');
  currentNavLink = navLinkNow;
  currentNavLink?.setAttribute('aria-current', 'true');
  if (!navLinkList.matches(':hover')) movePuckTo(currentNavLink);
}
window.addEventListener('scroll', markCurrentSection, { passive: true });
markCurrentSection();

// ── The page-wide Clicky: as each part of the page scrolls to the middle of
// the screen, it flies over and shows off what it does in the app: rings,
// underlines, arrows, notes it writes letter by letter, sticky notes, checks
// and a spotlight. Each part is shown once, one at a time, in page order.
const pageBuddy = document.querySelector('[data-buddy]');
const pageBuddyLine = document.querySelector('[data-buddy-line]');
const pageInk = document.querySelector('[data-page-ink]');
const svgNamespace = 'http://www.w3.org/2000/svg';
let pageBuddyTarget = null;
let pageBuddyX = -100, pageBuddyY = -100, pointerX = -100, pointerY = -100;
let showRunNumber = 0;
class ShowInterrupted extends Error {}

window.addEventListener('pointermove', (pointerEvent) => { pointerX = pointerEvent.clientX; pointerY = pointerEvent.clientY; });

function followAlong() {
  // Glide toward the element being shown, else sit beside the visitor's pointer.
  let goalX = pointerX + 18, goalY = pointerY + 14;
  if (pageBuddyTarget) {
    const targetRectangle = pageBuddyTarget.getBoundingClientRect();
    goalX = targetRectangle.left + Math.min(targetRectangle.width * 0.6, targetRectangle.width - 8);
    goalY = targetRectangle.bottom - 6;
  }
  pageBuddyX += (goalX - pageBuddyX) * 0.12;
  pageBuddyY += (goalY - pageBuddyY) * 0.12;
  pageBuddy.style.translate = `${pageBuddyX}px ${pageBuddyY}px`;
  // Keep the speech line on screen: beside the cursor when it fits, slid left when it doesn't.
  const buddyLine = pageBuddy.querySelector('[data-buddy-line]');
  if (buddyLine && buddyLine.textContent) {
    const lineWidth = buddyLine.offsetWidth;
    const screenEdgeGap = 8;
    const preferredLineLeft = 40;
    const rightmostLineLeft = window.innerWidth - screenEdgeGap - lineWidth - pageBuddyX;
    const leftmostLineLeft = screenEdgeGap - pageBuddyX;
    buddyLine.style.left = `${Math.max(leftmostLineLeft, Math.min(preferredLineLeft, rightmostLineLeft))}px`;
  }
  pageBuddy.toggleAttribute('data-on-blue', Boolean(pageBuddyTarget && pageBuddyTarget.closest('.close')));
  requestAnimationFrame(followAlong);
}

function pageBox(element) {
  const rectangle = element.getBoundingClientRect();
  return { left: rectangle.left + window.scrollX, top: rectangle.top + window.scrollY, width: rectangle.width, height: rectangle.height };
}
function checkStillRunning(runNumber) { if (runNumber !== showRunNumber) throw new ShowInterrupted(); }
async function pause(runNumber, milliseconds) { await wait(milliseconds); checkStillRunning(runNumber); }
async function flyTo(runNumber, element, line = '') {
  pageBuddyTarget = element;
  pageBuddyLine.textContent = line;
  await pause(runNumber, 650);
}
async function say(runNumber, line, milliseconds = 1600) { pageBuddyLine.textContent = line; await pause(runNumber, milliseconds); }

function penMark(box, viewBox, pathData, extraClass = '') {
  const holder = document.createElement('div');
  holder.className = extraClass;
  Object.assign(holder.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
  const penSvg = document.createElementNS(svgNamespace, 'svg');
  penSvg.setAttribute('viewBox', viewBox);
  penSvg.setAttribute('preserveAspectRatio', 'none');
  penSvg.style.width = '100%'; penSvg.style.height = '100%';
  const penPath = document.createElementNS(svgNamespace, 'path');
  penPath.setAttribute('d', pathData);
  penSvg.appendChild(penPath);
  holder.appendChild(penSvg);
  pageInk.appendChild(holder);
  const penLength = penPath.getTotalLength();
  penPath.style.strokeDasharray = String(penLength);
  penPath.style.strokeDashoffset = String(penLength);
  penPath.getBoundingClientRect();
  penPath.style.transition = 'stroke-dashoffset 800ms cubic-bezier(0.65, 0, 0.35, 1)';
  penPath.style.strokeDashoffset = '0';
  penSounds.play('pop');
  return holder;
}
function ring(element) {
  const box = pageBox(element);
  return penMark({ left: box.left - 16, top: box.top - 12, width: box.width + 32, height: box.height + 24 }, '0 0 200 60',
    'M16 36 C 8 16, 70 4, 122 6 C 172 8, 197 22, 190 39 C 183 55, 118 58, 68 55 C 28 52, 4 43, 12 28 C 18 18, 44 10, 70 9',
    element.closest('.close') ? 'ink-on-blue' : '');
}
function underline(element) {
  const box = pageBox(element);
  return penMark({ left: box.left - 4, top: box.top + box.height - 2, width: box.width + 8, height: 16 }, '0 0 200 20', 'M4 13 C 40 4, 72 18, 106 10 S 168 5, 196 12');
}
// Kept inside the page width so a check never hangs off a phone screen.
function check(x, y) { const keptInsideX = Math.max(4, Math.min(x, document.documentElement.clientWidth - 34)); return penMark({ left: keptInsideX, top: y, width: 30, height: 26 }, '0 0 30 26', 'M3 14 L 11 22 L 27 3', 'ink-check'); }
function arrow(fromPoint, toPoint) {
  const boxLeft = Math.min(fromPoint.x, toPoint.x) - 40, boxTop = Math.min(fromPoint.y, toPoint.y) - 50;
  const boxWidth = Math.abs(toPoint.x - fromPoint.x) + 80, boxHeight = Math.abs(toPoint.y - fromPoint.y) + 100;
  const startX = fromPoint.x - boxLeft, startY = fromPoint.y - boxTop, endX = toPoint.x - boxLeft, endY = toPoint.y - boxTop;
  const bendX = (startX + endX) / 2, bendY = Math.min(startY, endY) - 40;
  const headAngle = Math.atan2(endY - bendY, endX - bendX);
  const headLeft = `${endX - 14 * Math.cos(headAngle - 0.45)} ${endY - 14 * Math.sin(headAngle - 0.45)}`;
  const headRight = `${endX - 14 * Math.cos(headAngle + 0.45)} ${endY - 14 * Math.sin(headAngle + 0.45)}`;
  return penMark({ left: boxLeft, top: boxTop, width: boxWidth, height: boxHeight }, `0 0 ${boxWidth} ${boxHeight}`,
    `M${startX} ${startY} Q ${bendX} ${bendY} ${endX} ${endY} M${headLeft} L ${endX} ${endY} L ${headRight}`);
}
async function writeNote(runNumber, x, y, text) {
  const note = document.createElement('span');
  note.className = 'ink-write';
  Object.assign(note.style, { left: `${x}px`, top: `${y}px` });
  pageInk.appendChild(note);
  penSounds.play('tink');
  for (const letter of text) { note.textContent += letter; await pause(runNumber, 45); }
  note.dataset.done = '';
  return note;
}
function sticky(x, y, text) {
  const note = document.createElement('span');
  note.className = 'ink-sticky';
  note.textContent = text;
  Object.assign(note.style, { left: `${x}px`, top: `${y}px` });
  pageInk.appendChild(note);
  penSounds.play('tink');
  return note;
}
function spotlight(element) {
  const box = pageBox(element);
  const spot = document.createElement('div');
  spot.className = 'ink-spot';
  Object.assign(spot.style, { left: `${box.left - 8}px`, top: `${box.top - 8}px`, width: `${box.width + 16}px`, height: `${box.height + 16}px` });
  pageInk.appendChild(spot);
  penSounds.play('bottle');
  return spot;
}
async function fadeAllInk() {
  pageInk.querySelectorAll(':scope > *').forEach((mark) => mark.classList.add('ink-going'));
  await wait(480);
  pageInk.querySelectorAll('.ink-going').forEach((mark) => mark.remove());
}
const byId = (selector) => document.querySelector(selector);

const pageShows = [
  { part: byId('.asks'), async show(runNumber) {
    const scamQuestion = byId('[data-show="scam"]');
    await flyTo(runNumber, scamQuestion, 'Ooh, I love this one.');
    ring(scamQuestion);
    await pause(runNumber, 900);
    const box = pageBox(scamQuestion);
    const note = sticky(box.left + box.width - 30, box.top - 58, 'spoiler: it was');
    await pause(runNumber, 700);
    const noteBox = pageBox(note);
    check(noteBox.left + noteBox.width - 8, noteBox.top - 14);
    await say(runNumber, 'I circle it, then I tell you why.', 1800);
  } },
  { part: byId('.tricks .head'), async show(runNumber) {
    const zero = byId('[data-show="zero"]');
    await flyTo(runNumber, zero, 'No manual. I promise.');
    underline(zero);
    await pause(runNumber, 1400);
  } },
  { part: byId('.tile--teach'), async show(runNumber) {
    const sendStep = byId('[data-show="send"]');
    await flyTo(runNumber, sendStep, 'Watch me remember stuff.');
    ring(sendStep);
    await pause(runNumber, 800);
    const box = pageBox(byId('.tile--teach'));
    sticky(box.left + box.width - 120, box.top - 22, 'record it once');
    await say(runNumber, 'You do it once. I guide you every time after.', 2000);
  } },
  { part: byId('.tile--point'), async show(runNumber) {
    const shareButton = byId('.mini__hit');
    await flyTo(runNumber, shareButton, 'Right there. Not near it. On it.');
    await pause(runNumber, 1600);
  } },
  { part: byId('.tile--draw'), async show(runNumber) {
    const tile = byId('.tile--draw');
    const tileBox = pageBox(tile);
    await flyTo(runNumber, byId('.tile--draw h3'), 'Arrows? Got those.');
    const stickyBox = pageBox(byId('.mini__sticky'));
    arrow({ x: tileBox.left + tileBox.width - 40, y: tileBox.top + 40 }, { x: stickyBox.left + stickyBox.width / 2, y: stickyBox.top - 6 });
    await pause(runNumber, 900);
    check(stickyBox.left + stickyBox.width + 6, stickyBox.top - 4);
    await say(runNumber, 'And checks. I’m very proud of my checks.', 1800);
  } },
  { part: byId('.tile--circle'), async show(runNumber) {
    const tile = byId('.tile--circle');
    await flyTo(runNumber, byId('.mini__looped'), 'Let me just…');
    spotlight(tile);
    await say(runNumber, 'Temper means: melt it slowly.', 2200);
  } },
  { part: byId('.tile--tour'), async show(runNumber) {
    const miniPage = byId('.mini--page');
    await flyTo(runNumber, miniPage, 'Your contact is hiding down here.');
    const box = pageBox(miniPage);
    ring(miniPage);
    await pause(runNumber, 700);
    await writeNote(runNumber, box.left + box.width - 150, box.top - 30, 'move it up');
    await pause(runNumber, 1200);
  } },
  { part: byId('.privacy'), async show(runNumber) {
    await flyTo(runNumber, byId('.sent__cover'), 'Your password? I didn’t see a thing.');
    const rows = [...document.querySelectorAll('.refusals li strong')];
    for (const rowTitle of rows) {
      const box = pageBox(rowTitle);
      check(box.left - 40, box.top);
      await pause(runNumber, 380);
    }
    await say(runNumber, 'Covered before anything leaves your Mac.', 1800);
  } },
  { part: byId('.close'), async show(runNumber) {
    const download = byId('.close [data-download]');
    await flyTo(runNumber, download, 'That’s the tour. I live in your menu bar.');
    ring(download);
    await pause(runNumber, 2000);
  } },
].filter((pageShow) => pageShow.part);

const shownParts = new Set();
const partsWaiting = [];
let showRunning = false;
async function runNextShow() {
  if (showRunning) return;
  const nextShow = partsWaiting.shift();
  if (!nextShow) { pageBuddyTarget = null; pageBuddyLine.textContent = ''; return; }
  showRunning = true;
  showRunNumber += 1;
  const runNumber = showRunNumber;
  shownParts.add(nextShow);
  await fadeAllInk();
  try {
    await nextShow.show(runNumber);
    await pause(runNumber, 500);
  } catch (showError) {
    if (!(showError instanceof ShowInterrupted)) throw showError;
  }
  showRunning = false;
  runNextShow();
}
function askToShow(pageShow) {
  if (!pageShow || shownParts.has(pageShow) || partsWaiting.includes(pageShow)) return;
  partsWaiting.push(pageShow);
  partsWaiting.sort((first, second) => pageShows.indexOf(first) - pageShows.indexOf(second));
  runNextShow();
}

if (pageBuddy && !prefersReducedMotion) {
  pageBuddy.setAttribute('data-on', '');
  requestAnimationFrame(followAlong);
  const partInTheMiddleObserver = new IntersectionObserver((entries) => {
    entries.forEach((entry) => { if (entry.isIntersecting) askToShow(pageShows.find((pageShow) => pageShow.part === entry.target)); });
  }, { rootMargin: '-30% 0px -30% 0px' });
  pageShows.forEach((pageShow) => partInTheMiddleObserver.observe(pageShow.part));
  window.addEventListener('scroll', () => {
    // At the very bottom, the close can't reach the middle of the screen.
    if (window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 4) pageShows.slice(-1).forEach(askToShow);
  }, { passive: true });
}
