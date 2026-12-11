// Preview behaviour for the redesigned Clicky page: the mascot's eyes, its
// little show on the desk, the replay steps, the hold keys and the sounds.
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
    for (const soundName of ['pop', 'tink']) {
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

async function performOnTheDesk() {
  const exportButton = desk.querySelector('[data-spot="export"]');
  const snacksRow = desk.querySelector('[data-spot="total"]');
  while (true) {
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
    await wait(2600);
    deskMascotLine.textContent = '';
    await clearInk();
    deskMascot.style.translate = '';
    deskMascotLine.textContent = 'Ask me anything.';
    await wait(2400);
  }
}
if (desk && !prefersReducedMotion) performOnTheDesk();

// ── Replay steps tick along ──
const replaySteps = [...document.querySelectorAll('[data-replay] [data-step]')];
// The last list item is Clicky's note, not a step.
let replayStepNow = 0;
function showReplayStep() {
  replaySteps.forEach((step, stepIndex) => {
    step.dataset.state = stepIndex < replayStepNow ? 'done' : stepIndex === replayStepNow ? 'now' : '';
  });
  replayStepNow = (replayStepNow + 1) % (replaySteps.length + 1);
}
showReplayStep();
if (!prefersReducedMotion) setInterval(showReplayStep, 1400);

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
