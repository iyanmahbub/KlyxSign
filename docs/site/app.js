/* ==========================================================================
   app.js — shared logic for the KlyxSign portal.

   No framework, no build step. Everything here is defensive: the portal is a
   static page served from GitHub Pages and must degrade to a readable message
   rather than a blank screen when source.json is missing or stale.
   ========================================================================== */

'use strict';

const KLYX = {
  bundleID: 'com.klyxsign.app',
  scheme: 'klyxsign',
  minimumOS: 16,
  repo: 'raynmahbub/KlyxSign',
  sourcePath: 'source.json',

  /* Where this site is published. KlyxSign serves its own absolute source.json feed;
     compatible clients fetch that URL independently of this browser page. */
  pagesURL: 'https://raynmahbub.github.io/KlyxSign/',

  /* Optional source clients for KlyxSign's own feed. Feather takes its URL in the path. */
  sourceSchemes: [
    { id: 'altstore', name: 'AltStore', scheme: 'altstore://source?url=' },
    { id: 'sidestore', name: 'SideStore', scheme: 'sidestore://source?url=' },
    { id: 'feather', name: 'Feather', scheme: 'feather://source/' },
    { id: 'livecontainer', name: 'LiveContainer', scheme: 'livecontainer://source?url=' },
    { id: 'sideinstaller', name: 'SideInstaller', scheme: 'sideinstaller://source?url=' },
  ],

  /* BariStore's current rootshell build uses a manual source URL plus its official
     setup instructions; no custom-URL source handler is documented. */
  installScheme: { id: 'klyxsign', name: 'KlyxSign', scheme: 'klyxsign://install?url=' },
  bariStore: {
    site: 'https://barismd.github.io/BariStore/',
    rootshell: 'https://apps.apple.com/app/id6755794662',
    localDevVPN: 'https://apps.apple.com/app/id6755608044',
  },
};

/* ------------------------------------------------------------------ utils */

function $(sel, root = document) { return root.querySelector(sel); }
function $$(sel, root = document) { return Array.from(root.querySelectorAll(sel)); }

function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === null || v === undefined) continue;
    if (k === 'class') node.className = v;
    else if (k === 'text') node.textContent = v;
    else if (k.startsWith('on') && typeof v === 'function') node.addEventListener(k.slice(2), v);
    else node.setAttribute(k, v);
  }
  for (const child of [].concat(children)) {
    if (child) node.append(child);
  }
  return node;
}

function formatBytes(n) {
  if (!Number.isFinite(n) || n <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB'];
  let i = 0;
  while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
  return `${n.toFixed(n >= 100 || i === 0 ? 0 : 1)} ${units[i]}`;
}

function formatDate(iso) {
  if (!iso) return '—';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
}

/* -------------------------------------------------------------- platform */

/**
 * Best-effort client classification. Used only to *order* the instructions;
 * every path is always available, because UA detection is unreliable.
 *
 * "Safari on iOS can open itms-services://" is the only distinction that changes
 * behaviour, so that is the one worth detecting.
 */
function detectPlatform() {
  const ua = navigator.userAgent;
  const isIOS = /iPad|iPhone|iPod/.test(ua) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1); // iPadOS 13+
  const isAndroid = /Android/.test(ua);
  const isMac = /Macintosh/.test(ua) && !isIOS;
  const isWindows = /Windows/.test(ua);

  return {
    isIOS,
    isAndroid,
    isMac,
    isWindows,
    desktop: isMac || isWindows || (!isIOS && !isAndroid),
    // Opera/Chrome/Firefox/Edge on iOS all use WebKit but cannot install OTA builds;
    // only Safari can hand itms-services:// to the system.
    canOTA: isIOS && !/CriOS|FxiOS|EdgiOS|OPiOS/.test(ua),
  };
}

/* ------------------------------------------------------------ source.json */

async function loadSource() {
  const candidates = [
    new URL(KLYX.sourcePath, location.href).href,
    new URL(`../${KLYX.sourcePath}`, location.href).href,
  ];

  let lastError = null;
  for (const url of candidates) {
    try {
      const res = await fetch(url, { cache: 'no-store' });
      if (!res.ok) { lastError = new Error(`HTTP ${res.status} for ${url}`); continue; }
      const data = await res.json();
      return normalizeSource(data);
    } catch (err) {
      lastError = err;
    }
  }
  throw lastError || new Error('source.json could not be loaded');
}

/**
 * Coerces whatever is in source.json into one shape. The file is rewritten by CI,
 * so tolerate both the rich shape and a bare AltStore-style source.
 */
function normalizeSource(raw) {
  if (!raw || typeof raw !== 'object') throw new Error('source.json is not an object');

  let latest = raw.latest || null;
  const versions = Array.isArray(raw.versions) ? raw.versions.slice() : [];

  // AltStore-style: { apps: [{ versions: [{ version, downloadURL, ... }] }] }
  if (!latest && Array.isArray(raw.apps) && raw.apps.length) {
    const app = raw.apps[0];
    const v = Array.isArray(app.versions) ? app.versions[0] : null;
    if (v) {
      latest = {
        version: v.version || v.marketingVersion || '0.0.0',
        tag: v.tag || (v.version ? `v${v.version}` : ''),
        url: v.downloadURL || v.url || null,
        sha256: v.sha256 || (v.date ? null : null),
        size: v.size || 0,
        published: v.date || v.published || null,
        minOS: v.minOS || app.minOSVersion || KLYX.minimumOS,
      };
    }
  }

  return {
    name: raw.name || 'KlyxSign',
    subtitle: raw.subtitle || '',
    repository: raw.repository || `https://github.com/${KLYX.repo}`,
    latest,
    versions: versions.filter(v => v && (v.url || v.tag)),
  };
}

/* ------------------------------------------------------------------- QR */

/**
 * Renders `text` as a QR code into `container` using the vendored MIT encoder.
 * Returns false when the library is unavailable, so callers can show a link.
 */
function renderQR(container, text) {
  if (!container) return false;
  if (typeof qrcode !== 'function') return false;

  try {
    // Type 0 = auto-detect version; 'M' is the standard error-correction level.
    const qr = qrcode(0, 'M');
    qr.addData(text);
    qr.make();

    // Render as an <img> of an SVG data URI: crisp at any size, no canvas sizing bugs.
    container.innerHTML = qr.createSvgTag({ cellSize: 4, margin: 0, scalable: true });
    const svg = container.querySelector('svg');
    if (svg) {
      svg.setAttribute('width', '100%');
      svg.setAttribute('height', '100%');
      svg.setAttribute('role', 'img');
      svg.setAttribute('aria-label', 'QR code for the selected handoff link');
    }
    return true;
  } catch (err) {
    console.warn('QR rendering failed', err);
    return false;
  }
}

/* ------------------------------------------------- itms-services plumbing */

/** Builds the OTA manifest URL for a hosted .plist. */
function manifestURL(plistURL) {
  return `itms-services://?action=download-manifest&url=${encodeURIComponent(plistURL)}`;
}

/** Builds the .plist body that points at an IPA. */
function buildManifest({ ipaURL, bundleID, version, title }) {
  const esc = (s) => String(s).replace(/[<>&"']/g, (c) => (
    { '<': '&lt;', '>': '&gt;', '&': '&amp;', '"': '&quot;', "'": '&apos;' }[c]
  ));

  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key>
          <string>software-package</string>
          <key>url</key>
          <string>${esc(ipaURL)}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key>
        <string>${esc(bundleID)}</string>
        <key>bundle-version</key>
        <string>${esc(version)}</string>
        <key>kind</key>
        <string>software</string>
        <key>title</key>
        <string>${esc(title)}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
`;
}

/* ------------------------------------------------------------- navigation */

function markCurrentNav() {
  const here = location.pathname.split('/').pop() || 'index.html';
  $$('.site-nav a').forEach((a) => {
    const target = a.getAttribute('href');
    if (!target) return;
    if (target === here || (here === '' && target === 'index.html')) {
      a.setAttribute('aria-current', 'page');
    }
  });
}

/* ---------------------------------------------------------------- footer */

function injectFooter() {
  const footer = $('footer.site-footer');
  if (!footer) return;
  footer.innerHTML = `
    <p>
      KlyxSign is built on <a href="https://github.com/LiveContainer/LiveContainer">LiveContainer</a>
      (AGPL-3.0) and <a href="https://github.com/murk-sus/SayoSign">SayoSign</a> (GPL-3.0), whose
      copyright notices and licences are preserved. Distribution is subject to those licences:
      complete corresponding source is available at
      <a href="https://github.com/${KLYX.repo}">github.com/${KLYX.repo}</a>. Attribution for
      both upstream projects is in <code>NOTICE</code>.
    </p>
    <p>
      This portal runs entirely in your browser. Files you inspect are never uploaded.
    </p>
  `;
}

/* --------------------------------------------------------- source feed */

/* KlyxSign publishes its own source.json at the Pages feed URL. */
function publishedFeedURL() {
  return KLYX.pagesURL + KLYX.sourcePath;
}

/* The exact URL used by optional source clients and the portal's feed link. */
function sourceFeedURL() {
  return publishedFeedURL();
}

/* Build a documented handler for the KlyxSign feed. Query handlers encode it once;
   Feather's documented route places the plain HTTPS feed in the path. */
function sourceDeepLink(scheme) {
  if (scheme === 'feather://source/') return scheme + sourceFeedURL();
  return scheme + encodeURIComponent(sourceFeedURL());
}

/* A Markdown snippet for a repository README or a chat message. Returned as text so the
   copy buttons and the visible <code> blocks always agree. */
function sourceMarkdown(storeName, scheme) {
  return `[Add to ${storeName}](${sourceDeepLink(scheme)})`;
}

/* KlyxSign's own route requests inspection/preflight; it cannot install itself. */
function klyxInstallLink(source) {
  const latest = source && source.latest;
  if (!latest || !latest.url || !isPublicHTTPSURL(latest.url)) return null;
  return KLYX.installScheme.scheme + encodeURIComponent(latest.url);
}

function klyxCredentialImportLink() {
  return 'klyxsign://import-cert';
}

function isPublicHTTPSURL(raw) {
  try {
    const url = new URL(raw);
    return url.protocol === 'https:' && Boolean(url.hostname) && !url.username && !url.password
      && !url.hash && !/\s/.test(raw);
  } catch (_) {
    return false;
  }
}

function renderSourceSection() {
  const actions = $('#source-actions');
  if (!actions) return;
  actions.replaceChildren();
  for (const store of KLYX.sourceSchemes) {
    actions.appendChild(el('a', {
      class: 'btn',
      href: sourceDeepLink(store.scheme),
      text: `Add to ${store.name}`,
      'aria-label': `Add the KlyxSign source to ${store.name}`,
    }));
  }

  $('#source-feed').textContent = sourceFeedURL();
  $('#source-open').href = sourceFeedURL();
  $('#source-open').textContent = sourceFeedURL();

  const snippets = KLYX.sourceSchemes
    .map(store => sourceMarkdown(store.name, store.scheme))
    .concat([`BariStore (manual source URL): ${sourceFeedURL()}`])
    .concat([`Raw feed: ${sourceFeedURL()}`])
    .join('\n');
  $('#source-snippets').querySelector('code').textContent = snippets;

  $('#source-note').textContent =
    'These optional clients open KlyxSign’s own source.json feed. BariStore uses a manually entered HTTPS feed in rootshell; ' +
    'its current build has no documented baristore:// source handler.';
}

function renderBootstrapLinks() {
  const feed = sourceFeedURL();
  const sourceLink = sourceDeepLink('sideinstaller://source?url=');
  const importCredentials = klyxCredentialImportLink();

  const setLink = (id, url, disabled = false) => {
    const anchor = $(`#${id}`);
    if (!anchor) return;
    if (url) anchor.href = url;
    else anchor.removeAttribute('href');
    anchor.setAttribute('aria-disabled', disabled || !url ? 'true' : 'false');
    anchor.classList.toggle('disabled', disabled || !url);
  };

  setLink('credential-import-btn', importCredentials);

  const feedInput = $('#baristore-feed-url');
  if (feedInput) feedInput.value = feed;
  const selector = $('#bootstrap-qr-target');
  if (!selector) return;

  const targets = {
    'klyxsign-feed': feed,
    'sideinstaller-source': sourceLink,
    'baristore-setup': KLYX.bariStore.site,
    'baristore-feed': feed,
    'credential-import': importCredentials,
  };
  const target = targets[selector.value] || null;
  const qr = $('#bootstrap-qr');
  const targetText = $('#bootstrap-qr-link');
  if (targetText) {
    targetText.textContent = target || 'No public link is available yet.';
    targetText.href = target || '#';
    targetText.setAttribute('aria-disabled', target ? 'false' : 'true');
  }
  if (target && !renderQR(qr, target)) qr.textContent = 'QR unavailable';
  else if (!target) qr.textContent = 'No release yet';
}

function copyBariStoreFeed() {
  const field = $('#baristore-feed-url');
  const status = $('#baristore-copy-status');
  if (!field || !status) return;
  field.focus();
  field.select();
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(field.value).then(() => {
      status.textContent = 'Feed URL copied. Paste it into BariStore’s source manager.';
    }).catch(() => {
      status.textContent = 'Feed URL selected. Copy it and paste into BariStore’s source manager.';
    });
  } else {
    status.textContent = 'Feed URL selected. Copy it and paste into BariStore’s source manager.';
  }
}

/* ------------------------------------------------------------------ boot */

document.addEventListener('DOMContentLoaded', () => {
  markCurrentNav();
  injectFooter();
  renderSourceSection();
  renderBootstrapLinks();
  $('#baristore-copy-btn')?.addEventListener('click', copyBariStoreFeed);
  $('#bootstrap-qr-target')?.addEventListener('change', () => renderBootstrapLinks());
});

/* Expose the small API for page-specific scripts (loaded after this file). */
window.Klyx = {
  KLYX, $, $$, el, formatBytes, formatDate, detectPlatform,
  loadSource, normalizeSource, renderQR, manifestURL, buildManifest,
  publishedFeedURL, sourceFeedURL, sourceDeepLink, sourceMarkdown, klyxInstallLink,
  klyxCredentialImportLink, isPublicHTTPSURL, renderBootstrapLinks,
};
