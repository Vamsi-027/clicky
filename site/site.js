// Clicky download page. Plain script, no build step, so GitHub Pages can
// serve the folder as it is. Everything here is an extra: with scripting off
// the download buttons still go to the latest GitHub release.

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

// ── Demo clip slot ──────────────────────────────────────────────────────────
// Until media/clicky-demo.mp4 exists, show the quiet "clip goes here" note
// instead of a broken video player.
const demoFigure = document.querySelector('[data-slot="demo"]');
const demoVideo = document.querySelector('[data-demo-video]');
if (demoFigure && demoVideo) {
  const showEmptyDemoSlot = () => demoFigure.classList.add('is-empty');
  demoVideo.addEventListener('error', showEmptyDemoSlot, { once: true });
  if (demoVideo.error) showEmptyDemoSlot();
  demoVideo.addEventListener('loadeddata', () => demoFigure.classList.remove('is-empty'), { once: true });
}

// ── Try the keys ────────────────────────────────────────────────────────────
// Holding control + option on the page (or pressing the big keys) shows what
// would happen on a Mac with Clicky running.
const tryKeysButton = document.querySelector('[data-try-keys]');
const tryStatusLine = document.querySelector('[data-try-status]');
const idleTryStatusText = tryStatusLine ? tryStatusLine.textContent : '';
let areTryKeysHeld = false;
let hasTriedTheKeysOnce = false;

function setTryKeysHeld(shouldBeHeld) {
  if (!tryKeysButton || !tryStatusLine || shouldBeHeld === areTryKeysHeld) return;
  areTryKeysHeld = shouldBeHeld;
  tryKeysButton.classList.toggle('is-held', shouldBeHeld);
  if (shouldBeHeld) {
    hasTriedTheKeysOnce = true;
    tryStatusLine.textContent = 'Listening. Well, pretending to. Now let go.';
  } else if (hasTriedTheKeysOnce) {
    tryStatusLine.textContent = 'On your Mac it would answer you. Here it explains this page.';
  } else {
    tryStatusLine.textContent = idleTryStatusText;
  }
}

function isControlAndOptionHeld(keyboardEvent) {
  return keyboardEvent.getModifierState('Control') && keyboardEvent.getModifierState('Alt');
}

window.addEventListener('keydown', (keyboardEvent) => setTryKeysHeld(isControlAndOptionHeld(keyboardEvent)));
window.addEventListener('keyup', (keyboardEvent) => setTryKeysHeld(isControlAndOptionHeld(keyboardEvent)));
window.addEventListener('blur', () => setTryKeysHeld(false));

if (tryKeysButton) {
  tryKeysButton.addEventListener('pointerdown', (pointerEvent) => {
    tryKeysButton.setPointerCapture(pointerEvent.pointerId);
    setTryKeysHeld(true);
  });
  ['pointerup', 'pointercancel'].forEach((pointerEventName) => {
    tryKeysButton.addEventListener(pointerEventName, () => setTryKeysHeld(false));
  });
  // Space or Enter on the focused keys works like pressing them.
  tryKeysButton.addEventListener('keydown', (keyboardEvent) => {
    if (keyboardEvent.key === ' ' || keyboardEvent.key === 'Enter') { keyboardEvent.preventDefault(); setTryKeysHeld(true); }
  });
  tryKeysButton.addEventListener('keyup', (keyboardEvent) => {
    if (keyboardEvent.key === ' ' || keyboardEvent.key === 'Enter') setTryKeysHeld(false);
  });
}

// ── Drawing sounds ──────────────────────────────────────────────────────────
// The same sounds the app plays as marks appear (ScreenDrawingPenSound):
// macOS's Pop for lines, rings, arrows and checks, Tink for notes and sticky
// notes, Bottle for the spotlight, at the app's quiet volume. They are WAV
// copies of /System/Library/Sounds in media/sounds/. Browsers keep a page
// silent until the visitor clicks or presses a key, so sounds start then. The
// switch in the top bar turns them off and is remembered.
const clickyPenSounds = (() => {
  const soundPreferenceStorageKey = 'clickyDrawingSoundsOn';
  const appSoundVolume = 0.15;
  const soundFileNames = { pop: 'media/sounds/pop.wav', tink: 'media/sounds/tink.wav', bottle: 'media/sounds/bottle.wav' };
  const soundToggleButton = document.querySelector('[data-sound-toggle]');
  const AudioContextClass = window.AudioContext || window.webkitAudioContext;
  const decodedSoundsByName = {};
  let audioContext = null;
  let haveSoundFilesStartedLoading = false;
  let areSoundsOn = true;
  try { areSoundsOn = localStorage.getItem(soundPreferenceStorageKey) !== 'off'; } catch { /* storage blocked: keep the default */ }

  function showSoundSwitchState() {
    if (!soundToggleButton) return;
    soundToggleButton.setAttribute('aria-pressed', String(areSoundsOn));
    soundToggleButton.title = areSoundsOn ? 'Turn drawing sounds off' : 'Turn drawing sounds on';
  }
  showSoundSwitchState();

  async function loadSoundFiles() {
    haveSoundFilesStartedLoading = true;
    await Promise.all(Object.entries(soundFileNames).map(async ([soundName, soundFilePath]) => {
      try {
        const soundFileResponse = await fetch(soundFilePath);
        if (!soundFileResponse.ok) return;
        decodedSoundsByName[soundName] = await audioContext.decodeAudioData(await soundFileResponse.arrayBuffer());
      } catch {
        // Missing file or opened from disk without a server: that sound stays silent.
      }
    }));
  }

  function unlockAudioAfterAGesture() {
    if (!AudioContextClass) return;
    if (!audioContext) audioContext = new AudioContextClass();
    if (audioContext.state === 'suspended') audioContext.resume();
    if (!haveSoundFilesStartedLoading) loadSoundFiles();
  }
  ['pointerdown', 'keydown', 'touchend'].forEach((gestureEventName) => {
    window.addEventListener(gestureEventName, unlockAudioAfterAGesture, { passive: true });
  });

  function playAppSound(soundName) {
    const decodedSound = decodedSoundsByName[soundName];
    if (!areSoundsOn || !audioContext || audioContext.state !== 'running' || !decodedSound) return;
    // A new source each time, so marks close together each get their own
    // sound instead of cutting the previous one off, like the app's copies.
    const soundSource = audioContext.createBufferSource();
    soundSource.buffer = decodedSound;
    const soundVolume = audioContext.createGain();
    soundVolume.gain.value = appSoundVolume;
    soundSource.connect(soundVolume).connect(audioContext.destination);
    soundSource.start();
  }

  if (soundToggleButton) {
    soundToggleButton.addEventListener('click', () => {
      areSoundsOn = !areSoundsOn;
      try { localStorage.setItem(soundPreferenceStorageKey, areSoundsOn ? 'on' : 'off'); } catch { /* storage blocked */ }
      showSoundSwitchState();
    });
  }

  return {
    playLineSound: () => playAppSound('pop'),
    playNoteSound: () => playAppSound('tink'),
    playSpotlightSound: () => playAppSound('bottle'),
  };
})();

// ── One reveal: the marks draw themselves in as each item scrolls in ────────
if ('IntersectionObserver' in window) {
  const revealObserver = new IntersectionObserver((observedEntries) => {
    observedEntries.forEach((observedEntry) => {
      if (!observedEntry.isIntersecting) return;
      observedEntry.target.classList.add('is-in');
      if (observedEntry.target.classList.contains('ink')) clickyPenSounds.playLineSound();
      revealObserver.unobserve(observedEntry.target);
    });
  }, { rootMargin: '0px 0px -15% 0px' });
  document.querySelectorAll('[data-reveal]').forEach((revealElement) => revealObserver.observe(revealElement));
} else {
  document.querySelectorAll('[data-reveal]').forEach((revealElement) => revealElement.classList.add('is-in'));
}

// ── The blue cursor ─────────────────────────────────────────────────────────
// On a Mac, Clicky's blue cursor sits beside your pointer and flies off to
// point at things while it talks. Here it explains each part of the page as
// you scroll to it, drawing the same marks the app draws on screen (ring,
// arrow, written note, sticky note, check, spotlight, highlight loop), then
// goes back to following your mouse. Never with reduced motion.
const buddyCursor = document.querySelector('[data-buddy]');
const buddyPill = document.querySelector('[data-buddy-pill]');
const inkLayer = document.querySelector('[data-ink-layer]');
const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const canShowBuddyCursor = Boolean(buddyCursor) && Boolean(inkLayer) && !prefersReducedMotion;

if (canShowBuddyCursor) {
  const buddyOffsetFromPointer = { x: 16, y: 12 };
  const buddyCurrentPosition = { x: 0, y: 0 };
  const buddyTargetPosition = { x: 0, y: 0 };
  const lastPointerPosition = { x: 0, y: 0 };
  const canFollowTheMouse = !window.matchMedia('(pointer: coarse)').matches;
  let hasPointerMovedOnThePage = false;
  let elementBuddyIsPointingAt = null;
  let isExplainingASection = false;
  let explanationRunNumber = 0;
  let buddyLineWhileHolding = '';

  function sayInBuddyPill(lineToSay) {
    buddyPill.textContent = lineToSay;
    buddyCursor.classList.toggle('has-pill', Boolean(lineToSay));
  }

  function setBuddyTargetBesideElement(elementToPointAt) {
    // Just right of the element, tip at its middle, so the pill covers nothing.
    // Near the right edge there is no room for the pill, so it points up at
    // the element's bottom instead.
    const elementRectangle = elementToPointAt.getBoundingClientRect();
    const roomNeededForThePill = 330;
    if (elementRectangle.right + roomNeededForThePill < window.innerWidth) {
      buddyTargetPosition.x = elementRectangle.right + 2;
      buddyTargetPosition.y = elementRectangle.top + elementRectangle.height / 2 - 8;
    } else {
      buddyTargetPosition.x = Math.min(elementRectangle.left + elementRectangle.width / 2, window.innerWidth - roomNeededForThePill);
      buddyTargetPosition.y = elementRectangle.bottom - 4;
    }
  }

  function moveBuddyTowardItsTarget() {
    // While pointing, the target follows the element, so the cursor stays on
    // it as you keep scrolling. Each frame eases a part of the way, so a long
    // flight starts fast and settles gently.
    if (elementBuddyIsPointingAt) setBuddyTargetBesideElement(elementBuddyIsPointingAt);
    buddyCurrentPosition.x += (buddyTargetPosition.x - buddyCurrentPosition.x) * 0.12;
    buddyCurrentPosition.y += (buddyTargetPosition.y - buddyCurrentPosition.y) * 0.12;
    buddyCursor.style.transform = `translate(${buddyCurrentPosition.x}px, ${buddyCurrentPosition.y}px)`;
    requestAnimationFrame(moveBuddyTowardItsTarget);
  }

  function followThePointerAgain() {
    elementBuddyIsPointingAt = null;
    buddyTargetPosition.x = lastPointerPosition.x + buddyOffsetFromPointer.x;
    buddyTargetPosition.y = lastPointerPosition.y + buddyOffsetFromPointer.y;
  }

  function buddyLineForHoveredElement(hoveredElement) {
    if (!hoveredElement || !hoveredElement.closest) return '';
    if (hoveredElement.closest('[data-download]')) return 'Good choice';
    if (hoveredElement.closest('[data-try-keys]')) return 'Press and hold';
    return '';
  }

  window.addEventListener('pointermove', (pointerEvent) => {
    if (pointerEvent.pointerType !== 'mouse' || !canFollowTheMouse) return;
    lastPointerPosition.x = pointerEvent.clientX;
    lastPointerPosition.y = pointerEvent.clientY;
    hasPointerMovedOnThePage = true;
    // While it explains, the cursor stays on what it is explaining.
    if (isExplainingASection) return;
    buddyCursor.classList.add('is-on');
    followThePointerAgain();
    sayInBuddyPill(buddyLineWhileHolding || buddyLineForHoveredElement(pointerEvent.target));
  });

  // ── Marks, in page coordinates so they stay on their element as it scrolls ──
  class SectionExplanationInterrupted extends Error {}

  function throwIfExplanationInterrupted(runNumber) {
    if (runNumber !== explanationRunNumber) throw new SectionExplanationInterrupted();
  }

  async function waitDuringExplanation(runNumber, waitInMilliseconds) {
    await new Promise((resolve) => setTimeout(resolve, waitInMilliseconds));
    throwIfExplanationInterrupted(runNumber);
  }

  function pageRectangleOf(element, paddingAroundElement = 0) {
    const elementRectangle = element.getBoundingClientRect();
    return {
      left: elementRectangle.left + window.scrollX - paddingAroundElement,
      top: elementRectangle.top + window.scrollY - paddingAroundElement,
      width: elementRectangle.width + paddingAroundElement * 2,
      height: elementRectangle.height + paddingAroundElement * 2,
    };
  }

  function placeMarkElement(markElement, pageRectangle) {
    markElement.style.left = `${pageRectangle.left}px`;
    markElement.style.top = `${pageRectangle.top}px`;
    if (pageRectangle.width !== undefined) markElement.style.width = `${pageRectangle.width}px`;
    if (pageRectangle.height !== undefined) markElement.style.height = `${pageRectangle.height}px`;
    inkLayer.appendChild(markElement);
    requestAnimationFrame(() => requestAnimationFrame(() => markElement.classList.add('is-in')));
    return markElement;
  }

  function drawPenPath(markElement, svgViewBox, pathData, drawDurationInMilliseconds) {
    // A pen reveal: the stroke is dashed to its own length and the dash slides in.
    const svgNamespace = 'http://www.w3.org/2000/svg';
    const markSvg = document.createElementNS(svgNamespace, 'svg');
    markSvg.setAttribute('viewBox', svgViewBox);
    markSvg.setAttribute('preserveAspectRatio', 'none');
    const markPath = document.createElementNS(svgNamespace, 'path');
    markPath.setAttribute('d', pathData);
    markSvg.appendChild(markPath);
    markElement.appendChild(markSvg);
    const pathLength = markPath.getTotalLength();
    markPath.style.strokeDasharray = `${pathLength}`;
    markPath.style.strokeDashoffset = `${pathLength}`;
    markPath.getBoundingClientRect();
    markPath.style.transition = `stroke-dashoffset ${drawDurationInMilliseconds}ms cubic-bezier(0.3, 0.7, 0.4, 1)`;
    requestAnimationFrame(() => { markPath.style.strokeDashoffset = '0'; });
    clickyPenSounds.playLineSound();
    return markPath;
  }

  function addLabelToMark(markElement, labelText, labelPlacement) {
    const markLabel = document.createElement('span');
    markLabel.className = 'mark__label';
    markLabel.textContent = labelText;
    Object.assign(markLabel.style, labelPlacement);
    markElement.appendChild(markLabel);
  }

  function ringAround(element) {
    const ringMark = document.createElement('div');
    ringMark.className = 'mark mark--ring';
    placeMarkElement(ringMark, pageRectangleOf(element, 12));
    drawPenPath(ringMark, '0 0 200 100', 'M20 58 C 8 26, 70 4, 122 6 C 176 8, 198 34, 190 62 C 182 92, 116 98, 66 94 C 24 90, 2 72, 10 46 C 16 28, 44 14, 74 12', 900);
    return ringMark;
  }

  function underlineUnder(element) {
    const elementPageRectangle = pageRectangleOf(element);
    const underlineMark = document.createElement('div');
    underlineMark.className = 'mark';
    placeMarkElement(underlineMark, { left: elementPageRectangle.left - 4, top: elementPageRectangle.top + elementPageRectangle.height + 2, width: elementPageRectangle.width + 8, height: 14 });
    drawPenPath(underlineMark, '0 0 200 20', 'M4 13 C 40 4, 72 18, 106 10 S 168 5, 196 12', 700);
    return underlineMark;
  }

  function arrowBetween(startPoint, endPoint, labelText = '') {
    // A curved arrow in page coordinates, bowing up, with a head at the end.
    const boxLeft = Math.min(startPoint.x, endPoint.x) - 40;
    const boxTop = Math.min(startPoint.y, endPoint.y) - 60;
    const boxWidth = Math.abs(endPoint.x - startPoint.x) + 80;
    const boxHeight = Math.abs(endPoint.y - startPoint.y) + 120;
    const startX = startPoint.x - boxLeft; const startY = startPoint.y - boxTop;
    const endX = endPoint.x - boxLeft; const endY = endPoint.y - boxTop;
    const bendX = (startX + endX) / 2; const bendY = Math.min(startY, endY) - 50;
    const arrowAngle = Math.atan2(endY - bendY, endX - bendX);
    const headLength = 14;
    const headLeftX = endX - headLength * Math.cos(arrowAngle - 0.5); const headLeftY = endY - headLength * Math.sin(arrowAngle - 0.5);
    const headRightX = endX - headLength * Math.cos(arrowAngle + 0.5); const headRightY = endY - headLength * Math.sin(arrowAngle + 0.5);
    const arrowMark = document.createElement('div');
    arrowMark.className = 'mark';
    placeMarkElement(arrowMark, { left: boxLeft, top: boxTop, width: boxWidth, height: boxHeight });
    drawPenPath(arrowMark, `0 0 ${boxWidth} ${boxHeight}`, `M${startX} ${startY} Q ${bendX} ${bendY} ${endX} ${endY} M${headLeftX} ${headLeftY} L ${endX} ${endY} L ${headRightX} ${headRightY}`, 800);
    if (labelText) addLabelToMark(arrowMark, labelText, { left: `${bendX - 40}px`, top: `${bendY - 4}px` });
    return arrowMark;
  }

  async function writeNote(runNumber, pagePoint, noteText) {
    const writtenNote = document.createElement('div');
    writtenNote.className = 'mark mark--write';
    placeMarkElement(writtenNote, { left: pagePoint.x, top: pagePoint.y });
    clickyPenSounds.playNoteSound();
    for (let letterCount = 1; letterCount <= noteText.length; letterCount += 1) {
      writtenNote.textContent = noteText.slice(0, letterCount);
      await waitDuringExplanation(runNumber, 45);
    }
    return writtenNote;
  }

  function stickyNote(pagePoint, noteText) {
    const stickyNoteMark = document.createElement('div');
    stickyNoteMark.className = 'mark mark--sticky';
    stickyNoteMark.textContent = noteText;
    clickyPenSounds.playNoteSound();
    return placeMarkElement(stickyNoteMark, { left: pagePoint.x, top: pagePoint.y });
  }

  function checkMarkAt(pagePoint) {
    const checkMark = document.createElement('div');
    checkMark.className = 'mark mark--check';
    placeMarkElement(checkMark, { left: pagePoint.x, top: pagePoint.y, width: 34, height: 30 });
    drawPenPath(checkMark, '0 0 34 30', 'M3 16 L 12 26 L 31 3', 450);
    return checkMark;
  }

  function spotlightOn(element) {
    const spotlightMark = document.createElement('div');
    spotlightMark.className = 'mark mark--spotlight';
    clickyPenSounds.playSpotlightSound();
    return placeMarkElement(spotlightMark, pageRectangleOf(element, 14));
  }

  function coverOver(element) {
    // The auto-hide box the app draws over a secret before sending.
    const coverMark = document.createElement('div');
    coverMark.className = 'mark mark--cover';
    clickyPenSounds.playLineSound();
    return placeMarkElement(coverMark, pageRectangleOf(element, 3));
  }

  function eraseMark(markElement) {
    markElement.classList.add('is-gone');
    setTimeout(() => markElement.remove(), 500);
  }

  function eraseAllMarks() {
    inkLayer.querySelectorAll('.mark').forEach(eraseMark);
  }

  async function pointBuddyAt(runNumber, elementToPointAt) {
    elementBuddyIsPointingAt = elementToPointAt;
    buddyCursor.classList.add('is-on');
    await waitDuringExplanation(runNumber, 600);
  }

  async function sayLine(runNumber, lineToSay, readingTimeInMilliseconds = 1700) {
    // Typed out like the answer bubble next to the cursor in the app.
    for (let letterCount = 1; letterCount <= lineToSay.length; letterCount += 2) {
      sayInBuddyPill(lineToSay.slice(0, letterCount));
      await waitDuringExplanation(runNumber, 22);
    }
    sayInBuddyPill(lineToSay);
    await waitDuringExplanation(runNumber, readingTimeInMilliseconds);
  }

  // ── What Clicky says and draws for each part of the page ──────────────────
  const heroDownloadButton = document.querySelector('.hero [data-download]');
  const holdKeys = document.querySelector('[data-try-keys]');

  const sectionExplanations = [
    {
      section: document.querySelector('.hero'),
      async explain(runNumber) {
        await pointBuddyAt(runNumber, document.getElementById('hero-title'));
        await sayLine(runNumber, 'Hi! I’m Clicky. Let me show you around.', 1500);
        await pointBuddyAt(runNumber, heroDownloadButton);
        ringAround(heroDownloadButton);
        await sayLine(runNumber, 'This button gets you me. Free.');
        const chatGPTPlan = document.querySelector('[data-plan="chatgpt"]');
        const ownKeyPlan = document.querySelector('[data-plan="key"]');
        if (chatGPTPlan && ownKeyPlan) {
          await pointBuddyAt(runNumber, chatGPTPlan);
          ringAround(chatGPTPlan);
          await sayLine(runNumber, 'Sign in with your ChatGPT plan. No extra bill.');
          await pointBuddyAt(runNumber, ownKeyPlan);
          ringAround(ownKeyPlan);
          await sayLine(runNumber, 'Or paste your own API key instead.');
        }
        const holdKeysPageRectangle = pageRectangleOf(holdKeys);
        await pointBuddyAt(runNumber, holdKeys);
        const heldNote = await writeNote(runNumber, { x: holdKeysPageRectangle.left + holdKeysPageRectangle.width + 150, y: holdKeysPageRectangle.top - 34 }, 'hold, then just talk');
        const heldNoteRectangle = pageRectangleOf(heldNote);
        arrowBetween({ x: heldNoteRectangle.left - 6, y: heldNoteRectangle.top + heldNoteRectangle.height }, { x: holdKeysPageRectangle.left + holdKeysPageRectangle.width - 10, y: holdKeysPageRectangle.top + 6 });
        await sayLine(runNumber, 'Hold control and option, ask out loud, let go.');
      },
    },
    {
      section: document.querySelector('[data-stage="point"]')?.closest('section'),
      async explain(runNumber) {
        const exportButton = document.querySelector('[data-target="export"]');
        await pointBuddyAt(runNumber, exportButton);
        ringAround(exportButton);
        await sayLine(runNumber, 'Export as PDF is right here. I land on the real button.');
      },
    },
    {
      section: document.querySelector('[data-stage="draw"]')?.closest('section'),
      async explain(runNumber) {
        const previewsRow = document.querySelector('[data-target="previews"]');
        const focusRow = document.querySelector('[data-target="focus"]');
        await pointBuddyAt(runNumber, previewsRow);
        ringAround(previewsRow.lastElementChild);
        await sayLine(runNumber, 'Set Show previews to Never.', 1100);
        const focusRowRectangle = pageRectangleOf(focusRow);
        const focusNote = await writeNote(runNumber, { x: focusRowRectangle.left + focusRowRectangle.width * 0.42, y: focusRowRectangle.top + focusRowRectangle.height + 22 }, 'leave this one on');
        const focusNoteRectangle = pageRectangleOf(focusNote);
        arrowBetween({ x: focusNoteRectangle.left - 4, y: focusNoteRectangle.top + 6 }, { x: focusRowRectangle.left + focusRowRectangle.width * 0.33, y: focusRowRectangle.top + focusRowRectangle.height - 4 });
        checkMarkAt({ x: focusRowRectangle.left + focusRowRectangle.width - 90, y: focusRowRectangle.top + 4 });
        await sayLine(runNumber, 'And keep Hide during Focus on.');
      },
    },
    {
      section: document.querySelector('[data-stage="circle"]')?.closest('section'),
      async explain(runNumber) {
        const circledWord = document.querySelector('[data-target="kokoro"]');
        const highlightLoop = ringAround(circledWord);
        setTimeout(() => eraseMark(highlightLoop), 1300);
        await pointBuddyAt(runNumber, circledWord);
        await sayLine(runNumber, 'You circled Kokoro. Let me look that up…', 900);
        const circledWordRectangle = pageRectangleOf(circledWord);
        await writeNote(runNumber, { x: circledWordRectangle.left, y: circledWordRectangle.top + circledWordRectangle.height + 46 }, 'an open speech model that runs on your Mac');
        await sayLine(runNumber, 'It’s a small open voice model. That’s me talking.');
      },
    },
    {
      section: document.querySelector('[data-stage="tour"]')?.closest('section'),
      async explain(runNumber) {
        const samplePage = document.querySelector('[data-target="page"]');
        const contactHeading = document.querySelector('[data-target="contact"]');
        samplePage.scrollTop = 0;
        await pointBuddyAt(runNumber, samplePage.querySelector('h3'));
        await sayLine(runNumber, 'Nice intro. Clear and short.', 1100);
        samplePage.scrollTop = contactHeading.parentElement.offsetTop - samplePage.offsetTop - 16;
        await waitDuringExplanation(runNumber, 700);
        await pointBuddyAt(runNumber, contactHeading);
        ringAround(contactHeading);
        await sayLine(runNumber, 'But your contact is buried down here. Move it up top.');
      },
    },
    {
      section: document.querySelector('[data-stage="private"]')?.closest('section'),
      async explain(runNumber) {
        const passwordValue = document.querySelector('[data-target="password"]');
        const keyValue = document.querySelector('[data-target="key"]');
        await pointBuddyAt(runNumber, passwordValue);
        coverOver(passwordValue);
        await waitDuringExplanation(runNumber, 250);
        coverOver(keyValue);
        await sayLine(runNumber, 'Your password and key get covered before I send anything.');
      },
    },
    {
      section: document.querySelector('.close'),
      async explain(runNumber) {
        const closingDownloadButton = document.querySelector('.close [data-download]');
        await pointBuddyAt(runNumber, closingDownloadButton);
        ringAround(closingDownloadButton);
        await sayLine(runNumber, 'That’s the tour. Come get me!', 2200);
      },
    },
  ].filter((sectionExplanation) => sectionExplanation.section);

  // Sections are explained one after another, in page order, each once.
  // On a short page several reach the screen together, so they wait their
  // turn instead of cutting each other off. Scrolling a section fully off
  // the screen stops its explanation, and it can be explained when it is back.
  const explainedSections = new Set();
  const sectionsWaitingForTheirTurn = [];
  let sectionBeingExplained = null;
  let sectionNowExplainedOrLastExplained = null;

  function isSectionOnScreen(sectionExplanation) {
    const sectionRectangle = sectionExplanation.section.getBoundingClientRect();
    return sectionRectangle.bottom > 0 && sectionRectangle.top < window.innerHeight;
  }

  function askToExplainSection(sectionExplanation) {
    if (!sectionExplanation || explainedSections.has(sectionExplanation)) return;
    if (sectionBeingExplained === sectionExplanation || sectionsWaitingForTheirTurn.includes(sectionExplanation)) return;
    sectionsWaitingForTheirTurn.push(sectionExplanation);
    sectionsWaitingForTheirTurn.sort((first, second) => sectionExplanations.indexOf(first) - sectionExplanations.indexOf(second));
    explainNextWaitingSection();
  }

  function explainNextWaitingSection() {
    while (!sectionBeingExplained && sectionsWaitingForTheirTurn.length > 0) {
      const nextSectionExplanation = sectionsWaitingForTheirTurn.shift();
      if (isSectionOnScreen(nextSectionExplanation)) explainSection(nextSectionExplanation);
    }
  }

  async function explainSection(sectionExplanation) {
    explanationRunNumber += 1;
    const runNumber = explanationRunNumber;
    eraseAllMarks();
    explainedSections.add(sectionExplanation);
    sectionBeingExplained = sectionExplanation;
    sectionNowExplainedOrLastExplained = sectionExplanation;
    isExplainingASection = true;
    try {
      await sectionExplanation.explain(runNumber);
      await waitDuringExplanation(runNumber, 400);
    } catch (explanationError) {
      if (!(explanationError instanceof SectionExplanationInterrupted)) throw explanationError;
      // Cut short: it can be explained again when it comes back.
      explainedSections.delete(sectionExplanation);
      if (sectionBeingExplained === sectionExplanation) sectionBeingExplained = null;
      return;
    }
    // Done: the marks stay to read, and the cursor goes back to the mouse
    // until the next section's turn.
    sectionBeingExplained = null;
    isExplainingASection = false;
    sayInBuddyPill('');
    if (hasPointerMovedOnThePage) followThePointerAgain();
    askForSectionsAlreadyOnAPageThatCannotScrollFurther();
    explainNextWaitingSection();
  }

  // When the whole page fits (or it is already scrolled to the end), the
  // later sections never reach the middle, so they take their turn now.
  function askForSectionsAlreadyOnAPageThatCannotScrollFurther() {
    const isAtTheBottomOfThePage = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 8;
    if (isAtTheBottomOfThePage) sectionExplanations.filter(isSectionOnScreen).forEach(askToExplainSection);
  }

  function stopTheCurrentExplanation() {
    explanationRunNumber += 1;
    if (sectionBeingExplained) explainedSections.delete(sectionBeingExplained);
    sectionBeingExplained = null;
    isExplainingASection = false;
    eraseAllMarks();
    sayInBuddyPill('');
  }

  // A section asks for its turn when it reaches the middle of the screen.
  const sectionInTheMiddleObserver = new IntersectionObserver((observedEntries) => {
    observedEntries.forEach((observedEntry) => {
      if (!observedEntry.isIntersecting) return;
      askToExplainSection(sectionExplanations.find((candidate) => candidate.section === observedEntry.target));
    });
  }, { rootMargin: '-35% 0px -35% 0px' });

  // A section scrolled fully off the screen stops being explained.
  const sectionLeftTheScreenObserver = new IntersectionObserver((observedEntries) => {
    observedEntries.forEach((observedEntry) => {
      if (observedEntry.isIntersecting || !sectionBeingExplained || sectionBeingExplained.section !== observedEntry.target) return;
      stopTheCurrentExplanation();
      if (hasPointerMovedOnThePage) followThePointerAgain();
      explainNextWaitingSection();
    });
  });

  // The last sections can't reach the middle of a short page, so reaching
  // the bottom asks for every section still on screen.
  window.addEventListener('scroll', () => {
    const isAtTheBottomOfThePage = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 8;
    if (isAtTheBottomOfThePage) askForSectionsAlreadyOnAPageThatCannotScrollFurther();
  }, { passive: true });

  // Starts beside the headline, then says hi once the page has settled.
  const heroTitle = document.getElementById('hero-title');
  if (heroTitle) {
    const heroTitleRectangle = heroTitle.getBoundingClientRect();
    buddyCurrentPosition.x = buddyTargetPosition.x = heroTitleRectangle.right + 12;
    buddyCurrentPosition.y = buddyTargetPosition.y = heroTitleRectangle.top + 20;
  }
  requestAnimationFrame(moveBuddyTowardItsTarget);
  setTimeout(() => {
    sectionExplanations.forEach((sectionExplanation) => {
      sectionInTheMiddleObserver.observe(sectionExplanation.section);
      sectionLeftTheScreenObserver.observe(sectionExplanation.section);
    });
  }, 700);

  // Holding the keys is asking: Clicky listens, and on letting go it
  // explains the part of the page you are on again.
  if (tryKeysButton) {
    let wereTryKeysHeld = false;
    new MutationObserver(() => {
      const areKeysHeldNow = tryKeysButton.classList.contains('is-held');
      buddyLineWhileHolding = areKeysHeldNow ? 'Listening…' : '';
      if (areKeysHeldNow) {
        stopTheCurrentExplanation();
        buddyCursor.classList.add('is-on');
        sayInBuddyPill(buddyLineWhileHolding);
      } else if (wereTryKeysHeld && sectionNowExplainedOrLastExplained) {
        explainedSections.delete(sectionNowExplainedOrLastExplained);
        askToExplainSection(sectionNowExplainedOrLastExplained);
      }
      wereTryKeysHeld = areKeysHeldNow;
    }).observe(tryKeysButton, { attributes: true, attributeFilter: ['class'] });
  }
}
