// Clicky download page. Plain script, no build step, so Vercel serves the
// folder as it is. Everything here is an extra: with scripting off the page
// reads in full and the download buttons still go to the latest GitHub release.
// It runs the download links, the mascot's eyes, its little show on the desk,
// the tricks stage, the hold keys, the nav and the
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
      const versionName = (latestRelease.tag_name || '').replace(/^v/i, '');
      releaseMetaLine.textContent = `Version ${versionName}. Free. macOS 14.2 or later.`;
    }
  } catch {
    // Offline or rate limited: the release page link stays.
  }
}
pointDownloadButtonsAtLatestDmg();

const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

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

// ── Tricks stage: pick a trick and Clicky plays it on a pretend screen ──
// Each scene is a short script of the same moves the app makes: fly the
// cursor, say a line, ring, underline, check, type. When the section is first
// seen it plays every trick once, in order, then stops. Picking a trick stops
// that and plays just the one picked. Nothing loops.
const trickPicker = document.querySelector('[data-picker]');
const trickStage = document.querySelector('[data-stage]');
if (trickPicker && trickStage) {
  const trickButtons = [...trickPicker.querySelectorAll('[data-trick]')];
  const stageScenesArea = trickStage.querySelector('.stage__scenes');
  const stageInk = trickStage.querySelector('[data-stage-ink]');
  const stageCursor = trickStage.querySelector('[data-stage-cursor]');
  const stageLine = trickStage.querySelector('[data-stage-line]');
  const stageAppName = trickStage.querySelector('[data-stage-app]');
  const stageTitle = trickStage.querySelector('[data-stage-title]');
  const stageText = trickStage.querySelector('[data-stage-text]');
  const trickDescriptions = {
    circle: 'Hold ⌃ ⌥ and loop anything on screen with the mouse. Clicky reads what you circled, searches the web, and explains it.',
    news: 'News, scores, prices, weather. When a question needs fresh facts, it searches the web before it answers.',
    type: 'In a meeting? Tap Control twice and type your question. Answers stay quiet, and your chats stay in a history.',
    point: 'Not a guess near the button. The cursor snaps onto the real control, on any screen.',
    draw: 'Rings, arrows, notes, close-ups and checks, drawn in step with each sentence it says.',
    board: 'Ask how something works and it opens a whiteboard: a living diagram with dots that travel the arrows. Charts, tables and math too, page by page.',
    tour: 'It reads the whole page top to bottom, then scrolls back to each part as it explains.',
    teach: 'Do a task in any app while Clicky watches. Next time, say “replay send invoice” and it walks you through, one click at a time. It never clicks for you.',
    doit: 'Say “play the Dune trailer” or “reply to this email” and it works your apps like a person would. It asks first before sending, buying or deleting.',
    dictate: 'Hold right Option and talk, and your words land in whatever box you’re in. Or say “write a reply to this” and it writes it.',
  };
  let stageRunNumber = 0;
  class StageInterrupted extends Error {}

  const bit = (sceneElement, name) => sceneElement.querySelector(`[data-s="${name}"]`);
  function stageBox(element) {
    const areaRectangle = stageScenesArea.getBoundingClientRect();
    const elementRectangle = element.getBoundingClientRect();
    return { left: elementRectangle.left - areaRectangle.left, top: elementRectangle.top - areaRectangle.top, width: elementRectangle.width, height: elementRectangle.height };
  }
  async function stagePause(runNumber, milliseconds) {
    await wait(milliseconds);
    if (runNumber !== stageRunNumber) throw new StageInterrupted();
  }
  let cursorLeft = 24, cursorTop = 300;
  async function stageFly(runNumber, element, line = '') {
    const box = stageBox(element);
    cursorLeft = box.left + Math.min(box.width * 0.6, box.width - 6);
    cursorTop = box.top + box.height - 10;
    stageCursor.style.translate = `${cursorLeft}px ${cursorTop}px`;
    stageLine.textContent = line;
    await stagePause(runNumber, 750);
  }
  async function stageSay(runNumber, line, milliseconds = 1500) {
    stageLine.textContent = line;
    await stagePause(runNumber, milliseconds);
  }
  function stagePen(box, viewBox, pathData, extraClass = '') {
    const holder = document.createElement('div');
    holder.className = extraClass;
    Object.assign(holder.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
    const penSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    penSvg.setAttribute('viewBox', viewBox);
    penSvg.setAttribute('preserveAspectRatio', 'none');
    penSvg.style.width = '100%'; penSvg.style.height = '100%';
    const penPath = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    penPath.setAttribute('d', pathData);
    penSvg.appendChild(penPath);
    holder.appendChild(penSvg);
    stageInk.appendChild(holder);
    const penLength = penPath.getTotalLength();
    penPath.style.strokeDasharray = String(penLength);
    penPath.style.strokeDashoffset = String(penLength);
    penPath.getBoundingClientRect();
    penPath.style.transition = 'stroke-dashoffset 700ms cubic-bezier(0.65, 0, 0.35, 1)';
    penPath.style.strokeDashoffset = '0';
  }
  function stageRing(element) {
    const box = stageBox(element);
    stagePen({ left: box.left - 14, top: box.top - 10, width: box.width + 28, height: box.height + 20 }, '0 0 200 60',
      'M16 36 C 8 16, 70 4, 122 6 C 172 8, 197 22, 190 39 C 183 55, 118 58, 68 55 C 28 52, 4 43, 12 28 C 18 18, 44 10, 70 9');
  }
  function stageUnderline(element) {
    const box = stageBox(element);
    stagePen({ left: box.left - 4, top: box.top + box.height - 2, width: box.width + 8, height: 14 }, '0 0 200 20', 'M4 13 C 40 4, 72 18, 106 10 S 168 5, 196 12');
  }
  function stageCheck(element) {
    const box = stageBox(element);
    stagePen({ left: box.left + box.width + 8, top: box.top + box.height / 2 - 13, width: 30, height: 26 }, '0 0 30 26', 'M3 14 L 11 22 L 27 3', 'ink-check');
  }
  function stageSticky(element, text) {
    const box = stageBox(element);
    const note = document.createElement('span');
    note.className = 'ink-sticky';
    note.textContent = text;
    const noteLeft = Math.min(box.left + box.width * 0.3, stageScenesArea.clientWidth - 150);
    Object.assign(note.style, { left: `${Math.max(8, noteLeft)}px`, top: `${box.top + box.height + 14}px` });
    stageInk.appendChild(note);
  }
  async function stageType(runNumber, fieldElement, text) {
    fieldElement.textContent = '';
    for (const letter of text) { fieldElement.textContent += letter; await stagePause(runNumber, 38); }
  }
  const show = (element) => element.removeAttribute('data-hidden');

  const trickScripts = {
    async circle(runNumber, scene) {
      const word = bit(scene, 'temper');
      await stageFly(runNumber, word, 'Let me just…');
      stageRing(word);
      await stagePause(runNumber, 900);
      show(bit(scene, 'answer'));
      await stageSay(runNumber, 'Temper means: melt it slowly.', 2200);
    },
    async news(runNumber, scene) {
      await stageFly(runNumber, bit(scene, 'ask'), 'Fresh facts? I’ll look it up.');
      show(bit(scene, 'search'));
      await stagePause(runNumber, 1200);
      bit(scene, 'search').setAttribute('data-hidden', '');
      show(bit(scene, 'result'));
      await stageFly(runNumber, bit(scene, 'result'), 'Bulls won. Close one, too.');
      stageCheck(bit(scene, 'result').querySelector('strong'));
      await stagePause(runNumber, 1600);
    },
    async type(runNumber, scene) {
      const keyOne = bit(scene, 'k1'), keyTwo = bit(scene, 'k2');
      await stageFly(runNumber, keyTwo, 'Quiet mode.');
      for (const key of [keyOne, keyTwo]) { key.setAttribute('data-pressed', ''); await stagePause(runNumber, 220); key.removeAttribute('data-pressed'); await stagePause(runNumber, 120); }
      await stageType(runNumber, bit(scene, 'field'), 'what does ROI mean?');
      await stagePause(runNumber, 400);
      show(bit(scene, 'answer'));
      await stageSay(runNumber, 'Answered without a peep.', 1800);
    },
    async point(runNumber, scene) {
      const shareButton = bit(scene, 'share');
      await stageFly(runNumber, shareButton, 'Right there. Not near it. On it.');
      stageRing(shareButton);
      await stagePause(runNumber, 1800);
    },
    async draw(runNumber, scene) {
      const previewsRow = bit(scene, 'previews');
      await stageFly(runNumber, previewsRow, 'This one’s your culprit.');
      stageRing(previewsRow.querySelector('dd'));
      await stagePause(runNumber, 700);
      stageSticky(previewsRow.parentElement, 'turn this off');
      await stagePause(runNumber, 600);
      stageCheck(previewsRow.querySelector('dt'));
      await stageSay(runNumber, 'Circle, note, check. In time with my voice.', 2000);
    },
    async board(runNumber, scene) {
      for (const name of ['b1', 'b2', 'b3']) { show(bit(scene, name)); await stagePause(runNumber, 300); }
      await stageFly(runNumber, bit(scene, 'b2'), 'Here’s how I work.');
      scene.setAttribute('data-playing', '');
      await stageSay(runNumber, 'Dots show what goes where.', 1800);
      show(bit(scene, 'math'));
      await stageFly(runNumber, bit(scene, 'math'), 'Math too.');
      await stagePause(runNumber, 1400);
      scene.removeAttribute('data-playing');
    },
    async tour(runNumber, scene) {
      const page = bit(scene, 'page');
      const scroller = page.firstElementChild;
      await stageFly(runNumber, page, 'Reading the whole page first.');
      scroller.style.translate = `0 ${-(scroller.scrollHeight - page.clientHeight + 16)}px`;
      await stagePause(runNumber, 1700);
      const contact = bit(scene, 'contact');
      await stageFly(runNumber, contact, 'Your contact is hiding down here.');
      stageRing(contact);
      await stageSay(runNumber, 'Move it up where people see it.', 1800);
    },
    async teach(runNumber, scene) {
      const steps = [...bit(scene, 'steps').children];
      for (let stepNow = 0; stepNow < steps.length; stepNow += 1) {
        steps.forEach((step, stepIndex) => { step.dataset.state = stepIndex < stepNow ? 'done' : stepIndex === stepNow ? 'now' : ''; });
        await stageFly(runNumber, steps[stepNow], stepNow === steps.length - 1 ? 'Your turn. I’ll wait.' : `Step ${stepNow + 1}. Click here.`);
        await stagePause(runNumber, 500);
      }
      stageRing(steps[steps.length - 1]);
      await stagePause(runNumber, 1400);
    },
    async doit(runNumber, scene) {
      const field = bit(scene, 'field');
      await stageFly(runNumber, field, 'On it.');
      await stageType(runNumber, field, 'Dune trailer');
      const video = bit(scene, 'video');
      await stageFly(runNumber, video, 'Playing the first one.');
      video.setAttribute('data-playing', '');
      stageRing(video.querySelector('b'));
      await stageSay(runNumber, 'Sending or buying? I ask you first.', 2000);
    },
    async dictate(runNumber, scene) {
      const key = bit(scene, 'key');
      await stageFly(runNumber, key, 'Talk, I’ll type.');
      key.setAttribute('data-pressed', '');
      await stageType(runNumber, bit(scene, 'field'), 'Sounds good, see you at 1!');
      key.removeAttribute('data-pressed');
      await stageSay(runNumber, 'Your words, in the box.', 1600);
    },
  };

  function resetScene(scene) {
    scene.querySelectorAll('[data-s="answer"], [data-s="search"], [data-s="result"], [data-s="b1"], [data-s="b2"], [data-s="b3"], [data-s="math"]').forEach((element) => element.setAttribute('data-hidden', ''));
    scene.querySelectorAll('[data-state]').forEach((element) => { element.dataset.state = ''; });
    scene.querySelectorAll('[data-playing], [data-pressed]').forEach((element) => element.removeAttribute(element.hasAttribute('data-playing') ? 'data-playing' : 'data-pressed'));
    scene.removeAttribute('data-playing');
    scene.querySelectorAll('.scene__field').forEach((field) => { field.textContent = ''; });
    const scroller = scene.querySelector('.scene__pagescroll');
    if (scroller) scroller.style.translate = '0 0';
  }
  function finishScene(scene) {
    // Reduced motion: show where each trick ends up, with no movement.
    scene.querySelectorAll('[data-hidden]').forEach(show);
    scene.querySelectorAll('[data-s="search"]').forEach((element) => element.setAttribute('data-hidden', ''));
    scene.querySelectorAll('.replay li').forEach((step) => { step.dataset.state = 'done'; });
    const fieldTexts = { type: 'what does ROI mean?', doit: 'Dune trailer', dictate: 'Sounds good, see you at 1!' };
    scene.querySelectorAll('.scene__field').forEach((field) => { field.textContent = fieldTexts[scene.dataset.scene] || ''; });
  }

  function selectTrick(trickName) {
    trickButtons.forEach((button) => {
      const isPicked = button.dataset.trick === trickName;
      button.setAttribute('aria-selected', String(isPicked));
      button.tabIndex = isPicked ? 0 : -1;
    });
    const scene = trickStage.querySelector(`[data-scene="${trickName}"]`);
    trickStage.querySelectorAll('[data-scene]').forEach((otherScene) => otherScene.toggleAttribute('data-on', otherScene === scene));
    stageAppName.textContent = scene.dataset.app;
    stageTitle.textContent = trickButtons.find((button) => button.dataset.trick === trickName).textContent.trim();
    stageText.textContent = trickDescriptions[trickName];
    stageInk.replaceChildren();
    stageLine.textContent = '';
    return scene;
  }
  async function playTrick(trickName) {
    stageRunNumber += 1;
    const runNumber = stageRunNumber;
    const scene = selectTrick(trickName);
    resetScene(scene);
    if (prefersReducedMotion) { finishScene(scene); return; }
    // A newer pick throws StageInterrupted out of here; callers drop it.
    await stagePause(runNumber, 350);
    await trickScripts[trickName](runNumber, scene);
  }
  let tourOfAllTricksIsRunning = false;
  let visitorHasPickedATrick = false;
  async function playEveryTrickOnce() {
    if (visitorHasPickedATrick) return;
    tourOfAllTricksIsRunning = true;
    for (const button of trickButtons) {
      if (!tourOfAllTricksIsRunning) return;
      try { await playTrick(button.dataset.trick); await wait(700); } catch { return; }
    }
    tourOfAllTricksIsRunning = false;
  }
  function pickTrick(button) {
    visitorHasPickedATrick = true;
    tourOfAllTricksIsRunning = false;
    playTrick(button.dataset.trick).catch(() => {});
  }
  trickButtons.forEach((button, buttonIndex) => {
    button.setAttribute('aria-controls', 'trick-stage');
    button.addEventListener('click', () => pickTrick(button));
    button.addEventListener('keydown', (keyEvent) => {
      const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[keyEvent.key];
      if (!step) return;
      keyEvent.preventDefault();
      const nextButton = trickButtons[(buttonIndex + step + trickButtons.length) % trickButtons.length];
      nextButton.focus();
      pickTrick(nextButton);
    });
  });
  trickStage.id = 'trick-stage';
  // The page-wide Clicky steps aside while the visitor is on the stage, so only one cursor is on it.
  trickStage.addEventListener('pointerenter', () => document.querySelector('[data-buddy]')?.style.setProperty('visibility', 'hidden'));
  trickStage.addEventListener('pointerleave', () => document.querySelector('[data-buddy]')?.style.removeProperty('visibility'));
  trickStage.querySelectorAll('[data-scene]').forEach(resetScene);
  selectTrick(trickButtons[0].dataset.trick);
  if (prefersReducedMotion) finishScene(trickStage.querySelector('[data-scene][data-on]'));
  else playOnceWhenSeen(trickStage, playEveryTrickOnce);
  // A link to #teach or #doit (the nav) picks that trick.
  function pickTrickFromAddress() {
    const linkedButton = trickButtons.find((button) => `#${button.id}` === window.location.hash);
    if (linkedButton) pickTrick(linkedButton);
  }
  window.addEventListener('hashchange', pickTrickFromAddress);
  pickTrickFromAddress();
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
  return note;
}
function spotlight(element) {
  const box = pageBox(element);
  const spot = document.createElement('div');
  spot.className = 'ink-spot';
  Object.assign(spot.style, { left: `${box.left - 8}px`, top: `${box.top - 8}px`, width: `${box.width + 16}px`, height: `${box.height + 16}px` });
  pageInk.appendChild(spot);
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
  { part: byId('.moods .head'), async show(runNumber) {
    const feelings = byId('[data-show="feelings"]');
    await flyTo(runNumber, feelings, 'I have nine. Don’t make me sorry.');
    ring(feelings);
    await pause(runNumber, 1400);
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

/* ── Cursor moods ────────────────────────────────────────
   Each card draws Clicky's cursor (the triangle with eyes) in one mood, ported from
   the app's mood mockup: a 32-unit cursor space, y down, tip at the top, body around
   (16, 18). A card plays its mood once when the grid is seen and again on hover, then
   holds the mood's clearest frame; nothing loops. Reduced motion shows only that frame. */
const moodNavyInk = '#0E1C36';
const moodFaceOutline = '#fff';
const moodPlayback = {
  calm: { startSeconds: 0, endSeconds: 2.6 },
  listening: { startSeconds: 0, endSeconds: 4.4 },
  thinking: { startSeconds: 0, endSeconds: 3.6 },
  pointing: { startSeconds: 0, endSeconds: 1.1 },
  working: { startSeconds: 0, endSeconds: 2.8 },
  happy: { startSeconds: 0, endSeconds: 1.87 },
  unsure: { startSeconds: 0, endSeconds: 1.2 },
  startled: { startSeconds: 1.6, endSeconds: 2.87 },
  sorry: { startSeconds: 0, endSeconds: 3.0 },
};
const smoothStep = (fraction) => fraction * fraction * (3 - 2 * fraction);

function moodColors(moodName) {
  const rootStyle = getComputedStyle(document.documentElement);
  return [rootStyle.getPropertyValue(`--mood-${moodName}-top`).trim(), rootStyle.getPropertyValue(`--mood-${moodName}-bottom`).trim()];
}

function blinkOpenness(seconds, blinkPeriodSeconds, blinkOffsetSeconds) {
  const secondsIntoPeriod = (seconds + blinkOffsetSeconds) % blinkPeriodSeconds;
  return secondsIntoPeriod < 0.14 ? Math.abs(1 - secondsIntoPeriod / 0.07) : 1;
}

// One eye: white ellipse, navy pupil with a glint, cut by a (tilted) lid from the top.
function moodEyeMarkup(centerX, centerY, eyePose, clipIdentifier, side) {
  if (eyePose.happy) {
    const halfWidth = 1.85;
    return `<path d="M${centerX - halfWidth} ${centerY + 0.7} Q${centerX} ${centerY - halfWidth * 1.6} ${centerX + halfWidth} ${centerY + 0.7}" fill="none" stroke="#fff" stroke-width="1.15" stroke-linecap="round"/>`;
  }
  const widthScale = eyePose.widthScale ?? 1;
  const openRadiusY = eyePose.radius * eyePose.openness;
  const lidTiltDegrees = (side < 0 ? -1 : 1) * eyePose.lidTilt;
  const lidTopY = centerY - openRadiusY + 2 * openRadiusY * eyePose.lid;
  return `<clipPath id="${clipIdentifier}"><rect x="${centerX - eyePose.radius * 2}" y="${lidTopY}" width="${eyePose.radius * 4}" height="${eyePose.radius * 4}" transform="rotate(${lidTiltDegrees} ${centerX} ${lidTopY})"/></clipPath>
  <g clip-path="url(#${clipIdentifier})"><ellipse cx="${centerX}" cy="${centerY}" rx="${eyePose.radius * widthScale}" ry="${openRadiusY}" fill="#fff"/>
  <circle cx="${centerX + eyePose.pupilX * widthScale}" cy="${centerY + eyePose.pupilY}" r="${eyePose.pupilRadius * Math.min(1, eyePose.openness * 1.2)}" fill="${moodNavyInk}"/>
  <circle cx="${centerX + eyePose.pupilX + eyePose.pupilRadius * 0.35}" cy="${centerY + eyePose.pupilY - eyePose.pupilRadius * 0.4}" r="${eyePose.pupilRadius * 0.28}" fill="#fff" opacity=".9"/></g>`;
}

// The body outline: rays from the triangle's middle, blended toward a circle (round),
// pinched sides (pinch) and sagging bottom (sag), then softened, like the app's
// ClickyCursorBodyOutline.
function moodBodyPath(corners, bodyShape) {
  const middleX = (corners[0][0] + corners[1][0] + corners[2][0]) / 3;
  const middleY = (corners[0][1] + corners[1][1] + corners[2][1]) / 3;
  const rayCount = 96;
  function triangleRadius(angle) {
    const directionX = Math.cos(angle), directionY = Math.sin(angle);
    let nearestHit = 1e9;
    for (let cornerIndex = 0; cornerIndex < 3; cornerIndex++) {
      const edgeStart = corners[cornerIndex], edgeEnd = corners[(cornerIndex + 1) % 3];
      const edgeX = edgeEnd[0] - edgeStart[0], edgeY = edgeEnd[1] - edgeStart[1];
      const denominator = directionX * edgeY - directionY * edgeX;
      if (Math.abs(denominator) < 1e-9) continue;
      const distanceAlongRay = ((edgeStart[0] - middleX) * edgeY - (edgeStart[1] - middleY) * edgeX) / denominator;
      const fractionAlongEdge = ((edgeStart[0] - middleX) * directionY - (edgeStart[1] - middleY) * directionX) / denominator;
      if (distanceAlongRay > 0 && fractionAlongEdge >= -1e-6 && fractionAlongEdge <= 1 + 1e-6) nearestHit = Math.min(nearestHit, distanceAlongRay);
    }
    return nearestHit;
  }
  const rayRadii = [];
  for (let rayIndex = 0; rayIndex < rayCount; rayIndex++) rayRadii.push(triangleRadius(rayIndex / rayCount * 2 * Math.PI));
  const smallestRadius = Math.min(...rayRadii), largestRadius = Math.max(...rayRadii);
  const averageRadius = rayRadii.reduce((total, radius) => total + radius, 0) / rayCount;
  let outlinePoints = rayRadii.map((triangleRayRadius, rayIndex) => {
    const angle = rayIndex / rayCount * 2 * Math.PI;
    const towardCorner = (triangleRayRadius - smallestRadius) / (largestRadius - smallestRadius);
    let radius = triangleRayRadius * (1 - bodyShape.pinch * (1 - towardCorner) * 0.45);
    radius += (averageRadius * 1.02 - radius) * bodyShape.round;
    let pointX = middleX + Math.cos(angle) * radius, pointY = middleY + Math.sin(angle) * radius;
    if (bodyShape.sag) {
      const belowMiddle = Math.max(0, pointY - middleY);
      pointY += bodyShape.sag * belowMiddle * belowMiddle * 0.04;
      pointX += (pointX - middleX) * bodyShape.sag * belowMiddle * 0.03;
    }
    return [pointX, pointY];
  });
  for (let softeningPass = 0; softeningPass < (bodyShape.soft ?? 1); softeningPass++) {
    outlinePoints = outlinePoints.map((point, pointIndex) => {
      const previous = outlinePoints[(pointIndex - 1 + rayCount) % rayCount], next = outlinePoints[(pointIndex + 1) % rayCount];
      return [(previous[0] + 2 * point[0] + next[0]) / 4, (previous[1] + 2 * point[1] + next[1]) / 4];
    });
  }
  return 'M' + outlinePoints.map((point) => `${point[0].toFixed(2)} ${point[1].toFixed(2)}`).join(' L') + 'Z';
}

// Draws one mood at `seconds` into the card's svg. `blinks` is off for the held frame.
function drawMoodFace(faceElement, moodName, seconds, blinks) {
  const [topColor, bottomColor] = moodColors(moodName);
  const sine = Math.sin;
  const openness = blinks ? blinkOpenness(seconds, 3.2, 0.4) : 1;
  let rotationDegrees = -35, offsetX = 0, offsetY = 0, headTurn = 0, voiceLevel = 0, eyeShiftX = 0, headShake = 0, headDown = 0, shrug = 0, startleSpikes = 0;
  const restingEye = { radius: 2.55, openness: 1, lid: 0, lidTilt: 0, pupilX: 0, pupilY: -0.6, pupilRadius: 1.2, happy: false };
  const eyes = [{ ...restingEye }, { ...restingEye }];
  const setBothEyes = (eyeChanges) => { eyes[0] = { ...eyes[0], ...eyeChanges }; eyes[1] = { ...eyes[1], ...eyeChanges }; };
  let corners = [[16, 3], [29, 26], [3, 26]];
  let bodyShape = { round: 0, pinch: 0, soft: 2 };
  let gradientAngleDegrees = 0, eyeCenterY = 19.4, tappingLeft = 0, tappingRight = 0;

  switch (moodName) {
    case 'calm':
      offsetY = sine(seconds * 2) * 0.5; bodyShape = { round: 0.04, pinch: 0, soft: 2 };
      setBothEyes({ pupilX: sine(seconds * 0.7) * 0.6, pupilY: -0.4, openness });
      break;
    case 'listening': {
      const secondsIntoCycle = seconds % 6;
      headTurn = secondsIntoCycle < 0.7 ? smoothStep(secondsIntoCycle / 0.7) : secondsIntoCycle < 5.2 ? 1 : secondsIntoCycle < 6 ? 1 - smoothStep((secondsIntoCycle - 5.2) / 0.8) : 0;
      voiceLevel = Math.abs(sine(seconds * 7)) * Math.abs(sine(seconds * 1.9)) * headTurn;
      setBothEyes({ radius: 2.75, pupilRadius: 1.2, pupilX: -0.6 * headTurn, pupilY: -0.5, openness });
      eyes[0].widthScale = 1 - 0.4 * headTurn; eyes[0].radius = 2.75 * (1 - 0.1 * headTurn); eyeShiftX = 2.0 * headTurn;
      rotationDegrees = -35 + 12 * headTurn + sine(seconds * 1.4) * 1.5 * headTurn; offsetY = voiceLevel * 0.7;
      corners = [[16, 2], [29, 26], [3, 26]]; bodyShape = { round: 0.12 + 0.05 * voiceLevel, pinch: 0, soft: 3 };
      break;
    }
    case 'thinking': {
      const lookingUp = sine(seconds * 0.7) > -0.3 ? 1 : 0.4;
      corners = [[16, 2], [28, 26], [4, 26]];
      setBothEyes({ radius: 2.7, pupilRadius: 1.15, pupilX: 0.9 * lookingUp, pupilY: -1.4, openness });
      rotationDegrees = -29 + sine(seconds * 0.9) * 2; offsetY = sine(seconds * 0.9) * 0.4; gradientAngleDegrees = seconds * 30; eyeCenterY = 18.6;
      bodyShape = { round: 0.14, pinch: 0, soft: 3 };
      break;
    }
    case 'pointing': {
      const arrival = smoothStep(Math.min(1, seconds / 0.8));
      offsetX = 3 * (1 - arrival); offsetY = 3 * (1 - arrival);
      setBothEyes({ pupilX: -1, pupilY: -1, openness });
      bodyShape = { round: 0, pinch: 0, soft: 1 };
      break;
    }
    case 'happy': {
      const bounceHeight = Math.abs(sine(seconds * 4.2));
      const squash = bounceHeight < 0.2 ? (0.2 - bounceHeight) * 5 : 0;
      offsetY = -bounceHeight * 2.6;
      corners = [[16, 3 + 3 * squash - bounceHeight * 1.5], [29 + 2 * squash, 26], [3 - 2 * squash, 26]];
      setBothEyes({ happy: true }); rotationDegrees = -35 + sine(seconds * 4.2) * 3;
      bodyShape = { round: 0.5 + 0.15 * squash, pinch: 0, soft: 3 };
      break;
    }
    case 'unsure': {
      const secondsIntoCycle = seconds % 3.2;
      shrug = secondsIntoCycle < 0.3 ? 0 : secondsIntoCycle < 0.65 ? smoothStep((secondsIntoCycle - 0.3) / 0.35) : secondsIntoCycle < 1.7 ? 1 : secondsIntoCycle < 2.1 ? 1 - smoothStep((secondsIntoCycle - 1.7) / 0.4) : 0;
      rotationDegrees = -18 + 4 * shrug;
      corners = [[16, 3 + 1.6 * shrug], [29 + 1.0 * shrug, 26 - 2.4 * shrug], [3 - 1.0 * shrug, 26 - 2.4 * shrug]]; offsetY = 0.8 * shrug;
      setBothEyes({ pupilX: sine(seconds * 1.6) > 0 ? 0.8 : -0.8, pupilY: -0.4, openness, radius: 2.65 }); eyeCenterY = 19.4 + 0.4 * shrug;
      bodyShape = { round: 0.14, pinch: 0, soft: 3 };
      break;
    }
    case 'startled': {
      const secondsIntoCycle = seconds % 2.6;
      const jump = secondsIntoCycle < 0.55 ? sine(secondsIntoCycle / 0.55 * Math.PI) : 0;
      offsetY = -jump * 3; offsetX = secondsIntoCycle < 0.7 ? sine(secondsIntoCycle * 45) * 0.5 * (1 - secondsIntoCycle / 0.7) : 0;
      corners = [[16, 3 - jump * 4], [29 + jump * 1.5, 26], [3 - jump * 1.5, 26]]; startleSpikes = jump;
      setBothEyes({ radius: 3.3, pupilRadius: 0.75, pupilY: -0.2, openness: secondsIntoCycle > 2.3 ? openness : 1 });
      bodyShape = { round: 0, pinch: 0.3 + 0.7 * jump, soft: 1 };
      break;
    }
    case 'sorry': {
      const secondsIntoCycle = seconds % 4;
      const shakeStrength = secondsIntoCycle > 0.3 && secondsIntoCycle < 2.1 ? sine((secondsIntoCycle - 0.3) / 1.8 * Math.PI) : 0;
      headShake = sine((secondsIntoCycle - 0.3) * 8.5) * shakeStrength;
      const sigh = secondsIntoCycle > 2.1 && secondsIntoCycle < 3.2 ? sine((secondsIntoCycle - 2.1) / 1.1 * Math.PI) : 0;
      headDown = secondsIntoCycle < 0.4 ? smoothStep(secondsIntoCycle / 0.4) : secondsIntoCycle < 3.4 ? 1 : 1 - smoothStep((secondsIntoCycle - 3.4) / 0.6);
      corners = [[16, 6], [29, 27], [3, 27]]; offsetY = 1.0 + sigh * 0.8 + 2.2 * headDown; rotationDegrees = -41 + headShake * 3; eyeShiftX = 1.8 * headShake;
      setBothEyes({ lid: 0.42 + 0.1 * headDown, lidTilt: 16, pupilY: 0.5 + 0.5 * headDown, pupilX: -0.2 + 0.5 * headShake, openness });
      eyeCenterY = 21 + 1.8 * headDown;
      bodyShape = { round: 0.18, pinch: 0, soft: 4, sag: 0.35 + 0.25 * sigh };
      break;
    }
    case 'working': {
      tappingLeft = Math.max(0, sine(seconds * 11)); tappingRight = Math.max(0, -sine(seconds * 11));
      rotationDegrees = -4; offsetY = -0.3 * (tappingLeft + tappingRight); corners = [[16, 3], [28.5, 24.5], [3.5, 24.5]];
      setBothEyes({ pupilX: 0.2 * sine(seconds * 0.9), pupilY: 1.2, openness, radius: 2.6, pupilRadius: 1.2 }); eyeCenterY = 17.8;
      bodyShape = { round: 0.12, pinch: 0, soft: 3 };
      break;
    }
  }

  const id = `mood-${moodName}`;
  const gradientStartX = 50 + 50 * Math.cos(gradientAngleDegrees * Math.PI / 180), gradientStartY = 50 + 50 * Math.sin(gradientAngleDegrees * Math.PI / 180);
  const narrowing = 1 - 0.22 * headTurn;
  let behindBody = '', inFront = '', onFace = '';

  if (headTurn > 0.02) {
    // Sound waves coming in toward the ear, and the ear itself.
    const earX = 16 - 7.5 * narrowing + offsetX, earY = 20 + offsetY;
    for (let waveIndex = 0; waveIndex < 3; waveIndex++) {
      const waveProgress = (seconds * 0.9 + waveIndex / 3) % 1;
      const waveRadius = 10 - waveProgress * 7;
      const waveOpacity = (1 - waveProgress) * (0.25 + 0.75 * voiceLevel / Math.max(headTurn, 0.01)) * headTurn;
      const arcStart = 150 * Math.PI / 180, arcEnd = 210 * Math.PI / 180;
      behindBody += `<path d="M${earX + waveRadius * Math.cos(arcStart)} ${earY + waveRadius * Math.sin(arcStart)} A${waveRadius} ${waveRadius} 0 0 1 ${earX + waveRadius * Math.cos(arcEnd)} ${earY + waveRadius * Math.sin(arcEnd)}" fill="none" stroke="${bottomColor}" stroke-width="1" stroke-linecap="round" opacity="${waveOpacity.toFixed(2)}"/>`;
    }
    inFront += `<g opacity="${headTurn}"><ellipse cx="${16 - 7.2 * narrowing + offsetX}" cy="${20 + offsetY}" rx="${2.1 * headTurn}" ry="3" fill="${bottomColor}" stroke="#fff" stroke-width="1"/><path d="M${16 - 7.6 * narrowing + offsetX} ${18.6 + offsetY} Q${16 - 8.6 * narrowing + offsetX} ${20 + offsetY} ${16 - 7.6 * narrowing + offsetX} ${21.4 + offsetY}" fill="none" stroke="#fff" stroke-width="0.6" stroke-linecap="round" opacity=".8"/></g>`;
  }
  if (moodName === 'happy') onFace += '<ellipse cx="9.4" cy="22.4" rx="1.6" ry="0.9" fill="#fff" opacity=".45"/><ellipse cx="22.6" cy="22.4" rx="1.6" ry="0.9" fill="#fff" opacity=".45"/>';
  if (moodName === 'unsure') {
    onFace += `<path d="M11 ${eyeCenterY - 3.4 - 1.2 * shrug} Q12.9 ${eyeCenterY - 5.0 - 1.6 * shrug} 14.7 ${eyeCenterY - 3.8 - 1.2 * shrug}" fill="none" stroke="#fff" stroke-width="0.9" stroke-linecap="round"/><path d="M17.4 ${eyeCenterY - 3.6} L20.9 ${eyeCenterY - 3.6 + 0.4 * shrug}" fill="none" stroke="#fff" stroke-width="0.9" stroke-linecap="round"/>`;
    if (shrug > 0.05) onFace += `<g opacity="${shrug}"><ellipse cx="${3.4 - 0.8 * shrug}" cy="${24.2 - 3.4 * shrug}" rx="${2.2 * shrug}" ry="${1.9 * shrug}" fill="${bottomColor}" stroke="#fff" stroke-width="0.8"/><ellipse cx="${28.6 + 0.8 * shrug}" cy="${24.2 - 3.4 * shrug}" rx="${2.2 * shrug}" ry="${1.9 * shrug}" fill="${bottomColor}" stroke="#fff" stroke-width="0.8"/></g>`;
    onFace += `<text x="25" y="5" font-size="7" font-weight="700" fill="${bottomColor}" font-family="Figtree, sans-serif">?</text>`;
  }
  if (moodName === 'working') {
    const keys = [0, 1, 2, 3, 4, 5].map((keyIndex) => `<rect x="${7.4 + keyIndex * 3}" y="29.4" width="2.4" height="1.2" rx="0.4" fill="#fff" opacity="${(keyIndex === 1 && tappingLeft > 0.6) || (keyIndex === 4 && tappingRight > 0.6) ? 1 : 0.55}"/>`).join('');
    onFace += `<rect x="5.5" y="28.4" width="21" height="3.6" rx="1.4" fill="${moodNavyInk}" opacity=".85"/>${keys}
    <ellipse cx="11" cy="${27.6 - 1.6 * tappingLeft}" rx="2.4" ry="2" fill="${bottomColor}" stroke="#fff" stroke-width="0.8"/><ellipse cx="21" cy="${27.6 - 1.6 * tappingRight}" rx="2.4" ry="2" fill="${bottomColor}" stroke="#fff" stroke-width="0.8"/>`;
    onFace += [0, 1, 2].map((sparkIndex) => { const sparkProgress = (seconds * 0.8 + sparkIndex / 3) % 1; return `<path d="M${25 + sparkIndex * 2} ${6 - sparkProgress * 5} l0.9 0.9 l-0.9 0.9 l-0.9 -0.9z" fill="${topColor}" opacity="${(1 - sparkProgress) * 0.9}"/>`; }).join('');
  }
  if (moodName === 'thinking') {
    onFace += '<path d="M11.2 15.0 Q12.9 13.2 14.6 14.6" fill="none" stroke="#fff" stroke-width="0.9" stroke-linecap="round"/><path d="M17.6 14.2 Q19.4 12.4 21.0 13.8" fill="none" stroke="#fff" stroke-width="0.9" stroke-linecap="round"/>';
    onFace += `<g fill="${bottomColor}">${[0, 1, 2].map((dotIndex) => { const dotPulse = Math.max(0, sine(seconds * 4 - dotIndex)); return `<circle cx="${24 + dotIndex * 2.6}" cy="${1 - dotIndex * 1.4}" r="${0.6 + 0.25 * dotPulse}" opacity="${0.4 + 0.6 * dotPulse}"/>`; }).join('')}</g>`;
  }
  if (startleSpikes > 0.05) {
    onFace += [[16, -3], [31, 27], [1, 27], [24, 10], [8, 10]].map(([spikeX, spikeY]) => `<line x1="${spikeX}" y1="${spikeY}" x2="${16 + (spikeX - 16) * (1 + 0.25 * startleSpikes)}" y2="${18 + (spikeY - 18) * (1 + 0.25 * startleSpikes)}" stroke="${bottomColor}" stroke-width="1" stroke-linecap="round" opacity="${startleSpikes}"/>`).join('');
  }

  faceElement.innerHTML = `<defs><linearGradient id="${id}-fill" x1="${gradientStartX}%" y1="${gradientStartY}%" x2="${100 - gradientStartX}%" y2="${100 - gradientStartY}%"><stop offset="0" stop-color="${topColor}"/><stop offset="1" stop-color="${bottomColor}"/></linearGradient></defs>
  ${behindBody}
  <g transform="translate(${offsetX} ${offsetY}) translate(16 18) scale(${narrowing - 0.18 * Math.abs(headShake)} ${1 - 0.14 * headDown}) translate(-16 -18)"><g transform="rotate(${rotationDegrees} 16 18)">
  <path d="${moodBodyPath(corners, bodyShape)}" fill="url(#${id}-fill)" stroke="${moodFaceOutline}" stroke-width="1.3" stroke-linejoin="round"/>
  ${moodEyeMarkup(12.9 + eyeShiftX, eyeCenterY, eyes[0], `${id}-left-eye`, -1)}${moodEyeMarkup(19.1 + eyeShiftX * 0.8, eyeCenterY, eyes[1], `${id}-right-eye`, 1)}
  ${onFace}
  </g></g>${inFront}`;
}

const moodCards = [...document.querySelectorAll('[data-mood]')];
const moodCardsPlaying = new Set();
function holdMoodFrame(moodCard) {
  const moodName = moodCard.dataset.mood;
  drawMoodFace(moodCard.querySelector('[data-mood-face]'), moodName, moodPlayback[moodName].endSeconds, false);
}
function playMood(moodCard) {
  if (moodCardsPlaying.has(moodCard)) return;
  moodCardsPlaying.add(moodCard);
  const moodName = moodCard.dataset.mood;
  const { startSeconds, endSeconds } = moodPlayback[moodName];
  const face = moodCard.querySelector('[data-mood-face]');
  const playStartedAt = performance.now();
  function nextFrame(now) {
    const seconds = startSeconds + (now - playStartedAt) / 1000;
    if (seconds >= endSeconds) { holdMoodFrame(moodCard); moodCardsPlaying.delete(moodCard); return; }
    drawMoodFace(face, moodName, seconds, true);
    requestAnimationFrame(nextFrame);
  }
  requestAnimationFrame(nextFrame);
}
moodCards.forEach(holdMoodFrame);
if (moodCards.length && !prefersReducedMotion) {
  // Each row (states, then reactions) plays its faces one after another once it is seen.
  document.querySelectorAll('.moods__row').forEach((moodRow) => {
    playOnceWhenSeen(moodRow, async () => {
      for (const moodCard of moodRow.querySelectorAll('[data-mood]')) { playMood(moodCard); await wait(220); }
    });
  });
  moodCards.forEach((moodCard) => moodCard.addEventListener('pointerenter', () => playMood(moodCard)));
}
