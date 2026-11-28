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

  /* Where this site is published. The source feed is served from here, so the feed
     URL has to be absolute: AltStore/SideStore/LiveContainer fetch it from the app,
     not from a browser on this page. */
  pagesURL: 'https://raynmahbub.github.io/KlyxSign/',

  /* One-tap "add this source" handlers. Each store app registers the same
     `<scheme>://source?url=<feed>` shape; LiveContainer reuses it for its own
     repository list. An unregistered scheme is a no-op in Mobile Safari, which is
     why every button has a copyable fallback next to it. */
  sourceSchemes: [
    { id: 'altstore',     name: 'AltStore',     scheme: 'altstore://source?url=' },
    { id: 'sidestore',    name: 'SideStore',    scheme: 'sidestore://source?url=' },
    { id: 'livecontainer', name: 'LiveContainer', scheme: 'livecontainer://source?url=' },
  ],

  /* KlyxSign's own scheme takes an .ipa, not a feed: `klyxsign://install?url=<ipa>`.
     It is handled by KlyxDeepLink and performed by DeviceLink's pairing tunnel, so
     no other app is involved. From iOS 27 the phone pairs with itself, which is what
     makes the route computer-free; earlier versions need one pairing file made on a
     desktop, which is why the page says so rather than presenting it as universal. */
  installScheme: { id: 'klyxsign', name: 'KlyxSign', scheme: 'klyxsign://install?url=' },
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
      svg.setAttribute('aria-label', 'QR code for the install link');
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

/* AltStore-family sources are addressed by an `altdirect` link so the same URL can be
   opened from a browser. The repository root is the feed only if a repo.json lives
   there, so we publish the JSON under docs/site/ and point at that page. */
function altDirectURL() {
  return KLYX.pagesURL + KLYX.sourcePath;
}

/* The exact string a user pastes into a store app's "add source" field. */
function sourceFeedURL() {
  return altDirectURL();
}

/* `altstore://source?url=…` etc. The feed URL must be percent-encoded: it is a query
   parameter value, and `https://` inside it would otherwise truncate the argument. */
function sourceDeepLink(scheme) {
  return scheme + encodeURIComponent(sourceFeedURL());
}

/* A Markdown snippet for a repository README or a chat message. Returned as text so the
   copy buttons and the visible <code> blocks always agree. */
function sourceMarkdown(storeName, scheme) {
  return `[Add to ${storeName}](${sourceDeepLink(scheme)})`;
}

/* `klyxsign://install?url=…` for the newest release's .ipa. Returns null when
   there is no release yet, so the button can be hidden rather than pointing at
   nothing -- the same rule source.json follows when it has no versions. */
function klyxInstallLink(source) {
  const latest = source && source.latest;
  if (!latest || !latest.url) return null;
  // encodeURIComponent, exactly once: the .ipa URL is the value of `url=`, and an
  // unencoded `://` or `?` would truncate it at the receiving app.
  return KLYX.installScheme.scheme + encodeURIComponent(latest.url);
}

/* ------------------------------------------------------------------ boot */

document.addEventListener('DOMContentLoaded', () => {
  markCurrentNav();
  injectFooter();
});

/* Expose the small API for page-specific scripts (loaded after this file). */
window.Klyx = {
  KLYX, $, $$, el, formatBytes, formatDate, detectPlatform,
  loadSource, normalizeSource, renderQR, manifestURL, buildManifest,
  altDirectURL, sourceFeedURL, sourceDeepLink, sourceMarkdown, klyxInstallLink,
};
