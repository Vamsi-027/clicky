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
