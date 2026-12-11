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
    tryStatusLine.textContent = 'On your Mac it would answer you. Here it shows off.';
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

// ── Switcher: Point / Draw / Tour a page ─────────────────────────────────────
// Tabs move with the arrow keys. Without script every pane shows in order.
document.querySelectorAll('[data-switch]').forEach((switchArea) => {
  const switchTabs = [...switchArea.querySelectorAll('[role="tab"]')];
  function selectSwitchTab(tabToSelect, shouldMoveFocus) {
    switchTabs.forEach((switchTab) => {
      const isSelected = switchTab === tabToSelect;
      switchTab.setAttribute('aria-selected', String(isSelected));
      switchTab.tabIndex = isSelected ? 0 : -1;
      document.getElementById(switchTab.getAttribute('aria-controls')).hidden = !isSelected;
    });
    if (shouldMoveFocus) tabToSelect.focus();
  }
  switchTabs.forEach((switchTab, switchTabIndex) => {
    switchTab.addEventListener('click', () => selectSwitchTab(switchTab, false));
    switchTab.addEventListener('keydown', (keyboardEvent) => {
      const stepByKey = { ArrowRight: 1, ArrowLeft: -1 }[keyboardEvent.key];
      if (!stepByKey) return;
      keyboardEvent.preventDefault();
      selectSwitchTab(switchTabs[(switchTabIndex + stepByKey + switchTabs.length) % switchTabs.length], true);
    });
  });
});

// ── One reveal: the marks draw themselves in as each item scrolls in ────────
if ('IntersectionObserver' in window) {
  const revealObserver = new IntersectionObserver((observedEntries) => {
    observedEntries.forEach((observedEntry) => {
      if (!observedEntry.isIntersecting) return;
      observedEntry.target.classList.add('is-in');
      revealObserver.unobserve(observedEntry.target);
    });
  }, { rootMargin: '0px 0px -15% 0px' });
  document.querySelectorAll('[data-reveal]').forEach((revealElement) => revealObserver.observe(revealElement));
} else {
  document.querySelectorAll('[data-reveal]').forEach((revealElement) => revealElement.classList.add('is-in'));
}

// ── The blue cursor ─────────────────────────────────────────────────────────
// On a Mac, Clicky's blue cursor sits beside your pointer and flies off to
// point at things. Here it says hi, flies to the download button, follows
// your mouse with short lines, and can run a show-off tour that draws on this
// page with the same marks the app draws on screen. Never with reduced motion.
const buddyCursor = document.querySelector('[data-buddy]');
const buddyPill = document.querySelector('[data-buddy-pill]');
const inkLayer = document.querySelector('[data-ink-layer]');
const tourBar = document.querySelector('[data-tour-bar]');
const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const canShowBuddyCursor = Boolean(buddyCursor) && !prefersReducedMotion;

if (canShowBuddyCursor) {
  const buddyOffsetFromPointer = { x: 16, y: 12 };
  const buddyCurrentPosition = { x: 0, y: 0 };
  const buddyTargetPosition = { x: 0, y: 0 };
  const canFollowTheMouse = !window.matchMedia('(pointer: coarse)').matches;
  let isBuddyFollowingThePointer = false;
  let buddyLineWhileHolding = '';
  let isShowOffTourRunning = false;
  let showOffTourRunNumber = 0;

  function sayInBuddyPill(lineToSay) {
    buddyPill.textContent = lineToSay;
    buddyCursor.classList.toggle('has-pill', Boolean(lineToSay));
  }

  function moveBuddyTowardItsTarget() {
    // Eases a part of the way each frame, so a long flight starts fast and settles gently.
    buddyCurrentPosition.x += (buddyTargetPosition.x - buddyCurrentPosition.x) * 0.12;
    buddyCurrentPosition.y += (buddyTargetPosition.y - buddyCurrentPosition.y) * 0.12;
    buddyCursor.style.transform = `translate(${buddyCurrentPosition.x}px, ${buddyCurrentPosition.y}px)`;
    requestAnimationFrame(moveBuddyTowardItsTarget);
  }
  requestAnimationFrame(moveBuddyTowardItsTarget);

  function pointBuddyAt(elementToPointAt) {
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

  const heroTitle = document.getElementById('hero-title');
  const heroDownloadButton = document.querySelector('.hero [data-download]');
  if (heroTitle && heroDownloadButton) {
    const heroTitleRectangle = heroTitle.getBoundingClientRect();
    buddyCurrentPosition.x = buddyTargetPosition.x = heroTitleRectangle.right + 12;
    buddyCurrentPosition.y = buddyTargetPosition.y = heroTitleRectangle.top + 20;
    setTimeout(() => {
      if (isBuddyFollowingThePointer || isShowOffTourRunning) return;
      buddyCursor.classList.add('is-on');
      sayInBuddyPill('Hi, I’m Clicky');
    }, 900);
    setTimeout(() => {
      if (isBuddyFollowingThePointer || isShowOffTourRunning) return;
      pointBuddyAt(heroDownloadButton);
      sayInBuddyPill('Start here');
    }, 2400);
  }

  function buddyLineForHoveredElement(hoveredElement) {
    if (!hoveredElement || !hoveredElement.closest) return '';
    if (hoveredElement.closest('[data-download]')) return 'Good choice';
    if (hoveredElement.closest('[data-show-off]')) return 'Ooh, yes please';
    if (hoveredElement.closest('[data-try-keys]')) return 'Press and hold';
    if (hoveredElement.closest('[role="tab"]')) return 'Click, I’ll wait';
    return '';
  }

  window.addEventListener('pointermove', (pointerEvent) => {
    if (pointerEvent.pointerType !== 'mouse' || !canFollowTheMouse || isShowOffTourRunning) return;
    isBuddyFollowingThePointer = true;
    buddyCursor.classList.add('is-on');
    buddyTargetPosition.x = pointerEvent.clientX + buddyOffsetFromPointer.x;
    buddyTargetPosition.y = pointerEvent.clientY + buddyOffsetFromPointer.y;
    sayInBuddyPill(buddyLineWhileHolding || buddyLineForHoveredElement(pointerEvent.target));
  });
  document.documentElement.addEventListener('pointerleave', () => {
    if (!isShowOffTourRunning) buddyCursor.classList.remove('is-on');
  });

  // ── Show-off tour ─────────────────────────────────────────────────────────
  // Each step is what the app does on a Mac: point, ring, arrow, write, sticky
  // note, check, spotlight, the highlight trail and scrolling a page while it
  // explains. The marks go in a layer in page coordinates, so they stay on
  // their element while the page scrolls.
  class ShowOffTourStopped extends Error {}

  function throwIfTourStopped(tourRunNumber) {
    if (tourRunNumber !== showOffTourRunNumber) throw new ShowOffTourStopped();
  }

  async function waitDuringTour(tourRunNumber, waitInMilliseconds) {
    await new Promise((resolve) => setTimeout(resolve, waitInMilliseconds));
    throwIfTourStopped(tourRunNumber);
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
    return markPath;
  }

  function addLabelToMark(markElement, labelText, labelPlacement) {
    const markLabel = document.createElement('span');
    markLabel.className = 'mark__label';
    markLabel.textContent = labelText;
    Object.assign(markLabel.style, labelPlacement);
    markElement.appendChild(markLabel);
  }

  function ringAround(element, labelText = '') {
    const ringPadding = 12;
    const ringMark = document.createElement('div');
    ringMark.className = 'mark mark--ring';
    placeMarkElement(ringMark, pageRectangleOf(element, ringPadding));
    drawPenPath(ringMark, '0 0 200 100', 'M20 58 C 8 26, 70 4, 122 6 C 176 8, 198 34, 190 62 C 182 92, 116 98, 66 94 C 24 90, 2 72, 10 46 C 16 28, 44 14, 74 12', 900);
    if (labelText) addLabelToMark(ringMark, labelText, { left: '70%', top: 'calc(100% + 6px)' });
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

  async function writeNote(tourRunNumber, pagePoint, noteText) {
    const writtenNote = document.createElement('div');
    writtenNote.className = 'mark mark--write';
    placeMarkElement(writtenNote, { left: pagePoint.x, top: pagePoint.y });
    for (let letterCount = 1; letterCount <= noteText.length; letterCount += 1) {
      writtenNote.textContent = noteText.slice(0, letterCount);
      await waitDuringTour(tourRunNumber, 45);
    }
    return writtenNote;
  }

  function stickyNote(pagePoint, noteText) {
    const stickyNoteMark = document.createElement('div');
    stickyNoteMark.className = 'mark mark--sticky';
    stickyNoteMark.textContent = noteText;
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
    return placeMarkElement(spotlightMark, pageRectangleOf(element, 14));
  }

  function highlightTrailAround(element) {
    // The highlight gesture: a quick loop around the thing, fading as it goes.
    const trailMark = ringAround(element);
    setTimeout(() => trailMark.classList.add('is-gone'), 1300);
    return trailMark;
  }

  function eraseAllMarks() {
    inkLayer.querySelectorAll('.mark').forEach((markElement) => {
      markElement.classList.add('is-gone');
      setTimeout(() => markElement.remove(), 500);
    });
  }

  async function flyBuddyTo(tourRunNumber, elementToPointAt) {
    pointBuddyAt(elementToPointAt);
    await waitDuringTour(tourRunNumber, 650);
  }

  async function sayLine(tourRunNumber, lineToSay, readingTimeInMilliseconds = 1600) {
    // Typed out like the answer bubble next to the cursor in the app.
    for (let letterCount = 1; letterCount <= lineToSay.length; letterCount += 2) {
      sayInBuddyPill(lineToSay.slice(0, letterCount));
      await waitDuringTour(tourRunNumber, 22);
    }
    sayInBuddyPill(lineToSay);
    await waitDuringTour(tourRunNumber, readingTimeInMilliseconds);
  }

  async function scrollPageTo(tourRunNumber, element) {
    isScrollingForTheTour = true;
    sayInBuddyPill('');
    element.scrollIntoView({ behavior: 'smooth', block: 'center' });
    await waitDuringTour(tourRunNumber, 900);
    isScrollingForTheTour = false;
  }

  let isScrollingForTheTour = false;

  async function runShowOffTour(tourRunNumber) {
    const holdKeys = document.querySelector('[data-try-keys]');
    const visibleReplyLine = document.querySelector('.pane:not([hidden]) .graphite .t') || document.querySelector('.graphite');
    const replyPane = document.querySelector('.pane:not([hidden]) .graphite') || document.querySelector('.graphite');
    const firstSentRow = document.querySelector('.sent__lead td');
    const zeroKilobytesFigure = document.querySelector('.sent .figure');
    const nothingStatement = document.querySelector('.statement');
    const lastInstallStep = document.querySelector('.steps li:last-child');
    const closingDownloadButton = document.querySelector('.close [data-download]');

    await scrollPageTo(tourRunNumber, heroTitle);
    buddyCursor.classList.add('is-on');
    await flyBuddyTo(tourRunNumber, heroTitle);
    await sayLine(tourRunNumber, 'Hi! I’m Clicky. Mind if I show off a little?', 1400);

    await flyBuddyTo(tourRunNumber, heroDownloadButton);
    ringAround(heroDownloadButton);
    await sayLine(tourRunNumber, 'This button gets you me. Ringing it so you don’t miss it.');

    const holdKeysPageRectangle = pageRectangleOf(holdKeys);
    await flyBuddyTo(tourRunNumber, holdKeys);
    const notePoint = { x: holdKeysPageRectangle.left + holdKeysPageRectangle.width + 150, y: holdKeysPageRectangle.top - 34 };
    const heldNote = await writeNote(tourRunNumber, notePoint, 'hold, then just talk');
    const heldNoteRectangle = pageRectangleOf(heldNote);
    arrowBetween({ x: heldNoteRectangle.left - 6, y: heldNoteRectangle.top + heldNoteRectangle.height }, { x: holdKeysPageRectangle.left + holdKeysPageRectangle.width - 10, y: holdKeysPageRectangle.top + 6 });
    await sayLine(tourRunNumber, 'Hold control and option, ask out loud, let go. That’s it.');
    eraseAllMarks();

    await scrollPageTo(tourRunNumber, replyPane);
    spotlightOn(replyPane);
    await flyBuddyTo(tourRunNumber, visibleReplyLine);
    underlineUnder(visibleReplyLine);
    await sayLine(tourRunNumber, 'The model answers in lines like this. I turn them into pointing and ink, like right now.', 1800);
    eraseAllMarks();

    await scrollPageTo(tourRunNumber, firstSentRow);
    highlightTrailAround(firstSentRow);
    await flyBuddyTo(tourRunNumber, firstSentRow);
    await sayLine(tourRunNumber, 'Circle anything while you ask, and I’ll look it up.', 1200);
    await flyBuddyTo(tourRunNumber, zeroKilobytesFigure);
    const zeroKilobytesRectangle = pageRectangleOf(zeroKilobytesFigure);
    checkMarkAt({ x: zeroKilobytesRectangle.left - 44, y: zeroKilobytesRectangle.top - 4 });
    await sayLine(tourRunNumber, 'And a question like that? I send zero screenshots. Zero bytes.');
    eraseAllMarks();

    await scrollPageTo(tourRunNumber, nothingStatement);
    const nothingRectangle = pageRectangleOf(nothingStatement.firstElementChild || nothingStatement);
    await flyBuddyTo(tourRunNumber, nothingStatement.firstElementChild || nothingStatement);
    stickyNote({ x: nothingRectangle.left + nothingRectangle.width + 40, y: nothingRectangle.top - 10 }, 'pinky promise');
    await sayLine(tourRunNumber, 'I run on your ChatGPT plan or your own key. My voice stays on your Mac.');

    const lastStepRectangle = pageRectangleOf(lastInstallStep);
    await flyBuddyTo(tourRunNumber, lastInstallStep);
    arrowBetween({ x: lastStepRectangle.left + lastStepRectangle.width * 0.82, y: lastStepRectangle.top - 60 }, { x: lastStepRectangle.left + lastStepRectangle.width * 0.5, y: lastStepRectangle.top + lastStepRectangle.height / 2 }, 'the one tricky bit');
    await sayLine(tourRunNumber, 'macOS asks once. This step lets me in.');
    eraseAllMarks();

    await scrollPageTo(tourRunNumber, closingDownloadButton);
    await flyBuddyTo(tourRunNumber, closingDownloadButton);
    ringAround(closingDownloadButton);
    await sayLine(tourRunNumber, 'That’s the tour. Come get me!', 2600);
    eraseAllMarks();
  }

  function stopShowOffTour() {
    if (!isShowOffTourRunning) return;
    showOffTourRunNumber += 1;
    isShowOffTourRunning = false;
    isScrollingForTheTour = false;
    eraseAllMarks();
    sayInBuddyPill('');
    if (tourBar) tourBar.hidden = true;
  }

  async function startShowOffTour() {
    stopShowOffTour();
    showOffTourRunNumber += 1;
    const tourRunNumber = showOffTourRunNumber;
    isShowOffTourRunning = true;
    if (tourBar) tourBar.hidden = false;
    try {
      await runShowOffTour(tourRunNumber);
    } catch (tourError) {
      if (!(tourError instanceof ShowOffTourStopped)) throw tourError;
      return;
    }
    if (tourRunNumber === showOffTourRunNumber) stopShowOffTour();
  }

  document.querySelectorAll('[data-show-off]').forEach((showOffButton) => {
    showOffButton.addEventListener('click', startShowOffTour);
  });
  document.querySelector('[data-tour-stop]')?.addEventListener('click', stopShowOffTour);

  // Like the app, the visitor scrolling or pressing Escape stops the tour.
  window.addEventListener('wheel', () => { if (!isScrollingForTheTour) stopShowOffTour(); }, { passive: true });
  window.addEventListener('touchmove', stopShowOffTour, { passive: true });
  window.addEventListener('keydown', (keyboardEvent) => { if (keyboardEvent.key === 'Escape') stopShowOffTour(); });

  // Holding the keys is asking; letting go is when Clicky answers, so it shows off.
  if (tryKeysButton) {
    let wereTryKeysHeld = false;
    new MutationObserver(() => {
      const areKeysHeldNow = tryKeysButton.classList.contains('is-held');
      buddyLineWhileHolding = areKeysHeldNow ? 'Listening…' : '';
      if (areKeysHeldNow) {
        stopShowOffTour();
        buddyCursor.classList.add('is-on');
        sayInBuddyPill(buddyLineWhileHolding);
      } else if (wereTryKeysHeld) {
        startShowOffTour();
      }
      wereTryKeysHeld = areKeysHeldNow;
    }).observe(tryKeysButton, { attributes: true, attributeFilter: ['class'] });
  }
}
