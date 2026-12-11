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
    tryStatusLine.textContent = 'Listening. Well, Clicky would be. This page can’t hear you.';
  } else if (hasTriedTheKeysOnce) {
    tryStatusLine.textContent = 'Let go, and on your Mac Clicky would look, answer and point.';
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
// point at things. Here it says hi, flies to the download button, then
// follows your mouse and chimes in over the buttons. Mouse only, and never
// with reduced motion.
const buddyCursor = document.querySelector('[data-buddy]');
const buddyPill = document.querySelector('[data-buddy-pill]');
const canShowBuddyCursor = buddyCursor && !window.matchMedia('(pointer: coarse)').matches
  && !window.matchMedia('(prefers-reduced-motion: reduce)').matches;

if (canShowBuddyCursor) {
  const buddyOffsetFromPointer = { x: 16, y: 12 };
  const buddyCurrentPosition = { x: 0, y: 0 };
  const buddyTargetPosition = { x: 0, y: 0 };
  let isBuddyFollowingThePointer = false;
  let buddyLineWhileHolding = '';

  function sayInBuddyPill(lineToSay) {
    buddyPill.textContent = lineToSay;
    buddyCursor.classList.toggle('has-pill', Boolean(lineToSay));
  }

  function moveBuddyTowardItsTarget() {
    // Eases a part of the way each frame, so a long flight starts fast and settles gently.
    buddyCurrentPosition.x += (buddyTargetPosition.x - buddyCurrentPosition.x) * 0.14;
    buddyCurrentPosition.y += (buddyTargetPosition.y - buddyCurrentPosition.y) * 0.14;
    buddyCursor.style.transform = `translate(${buddyCurrentPosition.x}px, ${buddyCurrentPosition.y}px)`;
    requestAnimationFrame(moveBuddyTowardItsTarget);
  }

  function pointBuddyAt(elementToPointAt) {
    const elementRectangle = elementToPointAt.getBoundingClientRect();
    // Just right of the element, tip at its middle, so the pill covers nothing.
    buddyTargetPosition.x = elementRectangle.right + 2;
    buddyTargetPosition.y = elementRectangle.top + elementRectangle.height / 2 - 8;
  }

  const heroTitle = document.getElementById('hero-title');
  const heroDownloadButton = document.querySelector('.hero [data-download]');
  if (heroTitle && heroDownloadButton) {
    const heroTitleRectangle = heroTitle.getBoundingClientRect();
    buddyCurrentPosition.x = buddyTargetPosition.x = heroTitleRectangle.right + 12;
    buddyCurrentPosition.y = buddyTargetPosition.y = heroTitleRectangle.top + 20;
    requestAnimationFrame(moveBuddyTowardItsTarget);
    setTimeout(() => {
      if (isBuddyFollowingThePointer) return;
      buddyCursor.classList.add('is-on');
      sayInBuddyPill('Hi, I’m Clicky');
    }, 900);
    setTimeout(() => {
      if (isBuddyFollowingThePointer) return;
      pointBuddyAt(heroDownloadButton);
      sayInBuddyPill('Start here');
    }, 2400);
  }

  function buddyLineForHoveredElement(hoveredElement) {
    if (!hoveredElement) return '';
    if (hoveredElement.closest('[data-download]')) return 'Good choice';
    if (hoveredElement.closest('[data-try-keys]')) return 'Press and hold';
    if (hoveredElement.closest('[role="tab"]')) return 'Click, I’ll wait';
    return '';
  }

  window.addEventListener('pointermove', (pointerEvent) => {
    if (pointerEvent.pointerType !== 'mouse') return;
    isBuddyFollowingThePointer = true;
    buddyCursor.classList.add('is-on');
    buddyTargetPosition.x = pointerEvent.clientX + buddyOffsetFromPointer.x;
    buddyTargetPosition.y = pointerEvent.clientY + buddyOffsetFromPointer.y;
    sayInBuddyPill(buddyLineWhileHolding || buddyLineForHoveredElement(pointerEvent.target));
  });
  document.documentElement.addEventListener('pointerleave', () => buddyCursor.classList.remove('is-on'));

  // Holding the keys makes the cursor answer like it would on a Mac.
  if (tryKeysButton) {
    new MutationObserver(() => {
      buddyLineWhileHolding = tryKeysButton.classList.contains('is-held') ? 'Listening…' : '';
      if (buddyLineWhileHolding) { buddyCursor.classList.add('is-on'); sayInBuddyPill(buddyLineWhileHolding); }
      else if (!isBuddyFollowingThePointer) sayInBuddyPill('');
    }).observe(tryKeysButton, { attributes: true, attributeFilter: ['class'] });
  }
}
