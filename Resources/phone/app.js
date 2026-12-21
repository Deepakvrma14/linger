'use strict';
// Linger on the iPhone: what runs on the Mac, kept in step with it over one connection.

const $ = (s, el = document) => el.querySelector(s);
const encoder = new TextEncoder();

const base64url = {
  bytes(s) { s = s.replace(/-/g, '+').replace(/_/g, '/'); while (s.length % 4) s += '='; return Uint8Array.from(atob(s), c => c.charCodeAt(0)); },
  text(buffer) { let s = ''; for (const b of new Uint8Array(buffer)) s += String.fromCharCode(b); return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''); },
};

/** Kept on the phone: who it is for the Mac, the last list it saw, and a few choices. */
const kept = {
  read(key, storage = localStorage) { try { return JSON.parse(storage.getItem('linger.' + key)); } catch { return null; } },
  write(key, value, storage = localStorage) { if (value == null) storage.removeItem('linger.' + key); else storage.setItem('linger.' + key, JSON.stringify(value)); },
};

const app = {
  socket: null, isIn: false, tries: 0, retry: null, lastHeard: 0,
  phase: 'connecting',      // connecting, pair, faceid, locked, in
  apart: null,              // why the Mac can't be used right now
  state: kept.read('state'), lastSync: kept.read('lastSync'),
  open: null, openAsked: 0, number: 0, isPhoneSize: true, cols: 0, rows: 0,
  challenge: null, credential: null, pushKey: null,
  fontSize: kept.read('fontSize') || 11,
};

const isApp = navigator.standalone === true || matchMedia('(display-mode: standalone)').matches || location.search.includes('app');

// MARK: Screens

function show(name) {
  for (const id of ['install', 'pair', 'faceid', 'locked', 'list', 'terminal']) $('#' + id).hidden = id !== name;
  app.screen = name;
  if (name === 'terminal') requestAnimationFrame(sizeChanged);
}

function toast(words) {
  const t = $('#toast');
  t.textContent = words; t.hidden = false;
  clearTimeout(toast.timer); toast.timer = setTimeout(() => { t.hidden = true; }, 4000);
}

function time(ms) { return new Date(ms).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }); }

/** The line under the title: together with the Mac, or why not. */
function status() {
  const together = app.isIn && !app.apart;
  document.body.classList.toggle('together', together);
  document.body.classList.toggle('apart', !together);
  let words;
  if (together) words = 'In sync with your Mac';
  else if (!navigator.onLine) words = 'Your iPhone is offline. Nothing can reach your Mac until it’s back online.';
  else if (app.apart === 'sleep') words = `Your Mac went to sleep${app.lastSync ? ' at ' + time(app.lastSync) : ''}. It can’t be used until it’s awake.`;
  else if (app.apart === 'quit') words = `Linger was closed on your Mac${app.lastSync ? ' at ' + time(app.lastSync) : ''}. Open it there to go on.`;
  else if (app.apart === 'off') words = 'Phone access was turned off on your Mac. Turn it on there, in Linger › iPhone…';
  else if (app.apart === 'away') words = 'Can’t reach your Mac. It’s offline, asleep, or Linger is closed.' + (app.lastSync ? ` Last in sync at ${time(app.lastSync)}.` : '');
  else words = 'Connecting to your Mac…';
  for (const el of document.querySelectorAll('.status .words')) el.textContent = words;
}

// MARK: The connection

function connect() {
  clearTimeout(app.retry);
  if (app.socket && app.socket.readyState <= 1) return;
  if (!navigator.onLine) { lost(); return; }
  const socket = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/live');
  socket.binaryType = 'arraybuffer';
  app.socket = socket;
  socket.onopen = () => { app.lastHeard = Date.now(); hello(); };
  socket.onmessage = e => {
    app.lastHeard = Date.now();
    if (typeof e.data === 'string') { try { said(JSON.parse(e.data)); } catch (error) { console.error(error); } }
    else screen(e.data);
  };
  socket.onclose = () => { if (app.socket === socket) { app.socket = null; lost(); } };
}

/** True when it went. */
function send(message) {
  if (!app.socket || app.socket.readyState !== 1) return false;
  app.socket.send(JSON.stringify(message));
  return true;
}

function hello() {
  const me = kept.read('phone');
  if (!me) { app.phase = 'pair'; $('#pair-note').textContent = ''; show('pair'); $('#code').focus(); return; }
  const token = kept.read('token', sessionStorage);
  send(Object.assign({ t: 'hello', phone: me.phone, key: me.key }, token ? { unlock: token } : {}));
}

function lost() {
  app.isIn = false;
  if (!app.apart) app.apart = 'away';
  status();
  if (!kept.read('phone')) {
    app.phase = 'pair'; show('pair');
    const n = $('#pair-note'); n.textContent = 'Can’t reach your Mac right now. Check that it’s awake and Linger is open there.'; n.className = 'note bad';
  } else {
    // Face ID is asked again once the Mac is back. Until then, the last list it sent, dimmed.
    app.phase = 'connecting'; show(app.open ? 'terminal' : 'list');
  }
  const wait = [1, 2, 4, 8, 15][Math.min(app.tries++, 4)] * 1000;
  app.retry = setTimeout(connect, wait);
}

/** What the Mac says. */
function said(m) {
  switch (m.t) {
    case 'welcome':
      kept.write('phone', { phone: m.phone, key: m.key });
      app.challenge = m.challenge; app.phase = 'faceid';
      $('#faceid-note').textContent = ''; show('faceid');
      break;
    case 'locked':
      app.challenge = m.challenge; app.credential = m.credential; app.phase = 'locked'; app.isIn = false;
      $('#locked-note').textContent = ''; show('locked');
      break;
    case 'unlocked':
      kept.write('token', m.token, sessionStorage);
      app.pushKey = m.pushKey; app.isIn = true; app.apart = null; app.tries = 0; app.phase = 'in';
      status();
      send({ t: 'shown', is: document.visibilityState === 'visible' });
      // A notification may have asked for a terminal before Face ID.
      if (app.open) openTerminal(app.open); else show('list');
      notifications();
      break;
    case 'state':
      app.state = m; app.lastSync = Date.now();
      kept.write('state', m); kept.write('lastSync', app.lastSync);
      render();
      break;
    case 'watching':
      if (m.id === app.open) begin(m);
      break;
    case 'opened': openTerminal(m.id); break;
    case 'closeAsks': askToClose(m.id, m.why); break;
    case 'refused':
      if (app.phase === 'pair') { const n = $('#pair-note'); n.textContent = m.words; n.className = 'note bad'; $('#code').value = ''; $('#code').focus(); }
      else if (app.phase === 'faceid') $('#faceid-note').textContent = m.words;
      else if (app.phase === 'locked') $('#locked-note').textContent = m.words;
      else toast(m.words);
      break;
    case 'bye':
      if (m.why === 'removed') {
        kept.write('phone', null); kept.write('token', null, sessionStorage); kept.write('state', null);
        app.state = null; app.open = null; app.phase = 'pair'; app.isIn = false;
        const n = $('#pair-note'); n.textContent = 'This iPhone was removed on your Mac. Pair it again with a new code.'; n.className = 'note';
        show('pair');
      } else {
        // The connection is done with: once the Mac is back, a new one starts and Face ID is asked if it has been a while.
        app.apart = m.why; app.isIn = false; status();
        if (app.socket) app.socket.close();
      }
      break;
  }
}

// MARK: Pairing and Face ID

$('#code').addEventListener('input', e => {
  const digits = e.target.value.replace(/\D/g, '').slice(0, 6);
  e.target.value = digits;
  if (digits.length === 6) { $('#pair-note').textContent = 'Checking…'; $('#pair-note').className = 'note'; send({ t: 'pair', code: digits, name: 'iPhone' }); }
});

$('#faceid-yes').addEventListener('click', async () => {
  const me = kept.read('phone');
  if (!me || !app.challenge) return;
  if (!window.PublicKeyCredential) { $('#faceid-note').textContent = 'Face ID can’t be used here. Tap Not Now to go on without it.'; return; }
  try {
    const made = await navigator.credentials.create({ publicKey: {
      challenge: base64url.bytes(app.challenge),
      rp: { name: 'Linger', id: location.hostname },
      user: { id: encoder.encode(me.phone), name: 'Linger', displayName: 'Linger on your Mac' },
      pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
      authenticatorSelection: { authenticatorAttachment: 'platform', userVerification: 'required', residentKey: 'preferred' },
      timeout: 60000, attestation: 'none',
    } });
    const r = made.response;
    send({ t: 'passkey', credential: made.id, publicKey: base64url.text(r.getPublicKey()), authenticator: base64url.text(r.getAuthenticatorData()), client: base64url.text(r.clientDataJSON) });
  } catch (error) {
    $('#faceid-note').textContent = error && error.name === 'NotAllowedError'
      ? 'Face ID was cancelled. Try again, or tap Not Now.'
      : 'This iPhone couldn’t make a passkey. Passkeys need iCloud Keychain (Settings › your name › iCloud › Passwords). Or tap Not Now.';
  }
});

$('#faceid-no').addEventListener('click', () => send({ t: 'noPasskey' }));

$('#unlock').addEventListener('click', async () => {
  if (!app.challenge) return;
  try {
    const used = await navigator.credentials.get({ publicKey: {
      challenge: base64url.bytes(app.challenge), rpId: location.hostname, userVerification: 'required', timeout: 60000,
      allowCredentials: [{ type: 'public-key', id: base64url.bytes(app.credential) }],
    } });
    const r = used.response;
    send({ t: 'unlock', credential: used.id, authenticator: base64url.text(r.authenticatorData), client: base64url.text(r.clientDataJSON), signature: base64url.text(r.signature) });
  } catch (error) {
    $('#locked-note').textContent = error && error.name === 'NotAllowedError' ? 'Face ID was cancelled. Tap to try again.' : 'Face ID didn’t work. Tap to try again.';
  }
});

// MARK: Notifications

async function notifications() {
  if (!('serviceWorker' in navigator) || !('PushManager' in window) || !('Notification' in window) || !app.pushKey) return;
  if (Notification.permission === 'granted') { subscribe(); return; }
  $('#offer').hidden = !(Notification.permission === 'default' && !kept.read('noOffer'));
}

async function subscribe() {
  try {
    const registration = await navigator.serviceWorker.ready, key = base64url.bytes(app.pushKey);
    let subscription = await registration.pushManager.getSubscription();
    const old = subscription && subscription.options.applicationServerKey;
    if (subscription && (!old || base64url.text(old) !== app.pushKey)) { await subscription.unsubscribe(); subscription = null; }
    if (!subscription) subscription = await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
    const j = subscription.toJSON();
    send({ t: 'push', endpoint: j.endpoint, p256dh: j.keys.p256dh, auth: j.keys.auth });
  } catch (error) { console.error(error); }
}

$('#offer-yes').addEventListener('click', async () => {
  $('#offer').hidden = true;
  const answer = await Notification.requestPermission();
  if (answer === 'granted') subscribe(); else toast('Notifications are off. You can turn them on in Settings › Notifications › Linger.');
});
$('#offer-no').addEventListener('click', () => { $('#offer').hidden = true; kept.write('noOffer', true); });

// MARK: The list

function el(tag, props, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (k === 'class') e.className = v; else if (k.startsWith('on')) e.addEventListener(k.slice(2), v); else if (v !== false && v != null) e.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat()) if (c != null && c !== false) e.append(c);
  return e;
}

/** The same small signs as on the Mac: shape and colour both say it. */
function mark(kind) {
  const ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('width', 14); svg.setAttribute('height', 14); svg.setAttribute('viewBox', '-7 -7 14 14'); svg.setAttribute('aria-hidden', 'true');
  const add = (name, attrs) => { const s = document.createElementNS(ns, name); for (const [k, v] of Object.entries(attrs)) s.setAttribute(k, v); svg.append(s); };
  const round = { 'stroke-linecap': 'round', 'stroke-linejoin': 'round', fill: 'none' };
  switch (kind) {
    case 'resting': add('circle', { r: 1.75, fill: 'var(--muted)', opacity: .7 }); break;
    case 'ready': add('circle', { r: 3.75, fill: 'none', stroke: 'var(--muted)', 'stroke-width': 1.5 }); break;
    case 'running': add('path', { d: 'M-2.75 -4 L4 0 L-2.75 4 Z', fill: 'var(--working)' }); break;
    case 'working': add('circle', { r: 3.75, fill: 'none', stroke: 'var(--working)', 'stroke-width': 1.5 }); add('path', { d: 'M0 3.75 A3.75 3.75 0 0 1 0 -3.75 Z', fill: 'var(--working)' }); break;
    case 'waiting': add('circle', { r: 5, fill: 'var(--attention)' }); break;
    case 'done': add('path', Object.assign({ d: 'M-4 0.25 L-1.25 3 L4 -3', stroke: 'var(--done)', 'stroke-width': 1.9 }, round)); break;
    case 'failed': add('path', Object.assign({ d: 'M-3 -3 L3 3 M-3 3 L3 -3', stroke: 'var(--error)', 'stroke-width': 1.6 }, round)); break;
    case 'away': add('circle', { r: 3.75, fill: 'none', stroke: 'var(--muted)', 'stroke-width': 1.5, 'stroke-dasharray': '2.2 2.2' }); break;
    default: add('path', Object.assign({ d: 'M-3 0 L3 0', stroke: 'var(--muted)', 'stroke-width': 1.5, opacity: .7 }, round));
  }
  return svg;
}

function questionCard(item, inTerminal) {
  const q = item.question;
  const answers = q.answers.map((label, i) => el('button', { class: 'act' + (i === 0 ? ' first' : ''), onclick: () => send({ t: 'answer', id: item.id, question: q.text, choice: i }) }, label));
  if (!q.answers.length) answers.push(el('span', { class: 'note' }, inTerminal ? 'Answer in the terminal, with the keys below.' : 'Open it to answer.'));
  if (!inTerminal) answers.push(el('button', { class: 'open act', onclick: () => openTerminal(item.id) }, 'Open'));
  return el('div', { class: 'card' },
    inTerminal ? null : el('div', { class: 'who' }, mark('waiting'), el('b', {}, item.name), item.group !== item.name ? item.group : null),
    el('p', { class: 'ask' }, q.text),
    q.detail ? el('p', { class: 'detail' }, q.detail) : null,
    el('div', { class: 'answers' }, answers));
}

function render() {
  const s = app.state;
  if (!s) return;
  theme(s.theme);
  $('#waiting').replaceChildren(...s.items.filter(i => i.question).map(i => questionCard(i, false)));
  const list = [];
  let group = null;
  for (const item of s.items) {
    if (item.group !== group) {
      group = item.group;
      const place = item.group === 'This Mac' ? null : item.group;
      list.push(el('h2', { class: item.isCareful && item.group !== 'This Mac' && item.group !== 'Databases' ? 'careful' : '' }, el('span', {}, item.group),
        item.group === 'Databases' ? null : el('button', { class: 'act add', 'aria-label': 'New terminal on ' + item.group, onclick: () => send({ t: 'open', machine: place || undefined }) }, '+')));
    }
    list.push(el('button', { class: ['row', item.isUnseen ? 'unseen' : '', item.question ? 'waiting' : '', item.isCareful ? 'careful' : ''].join(' '), onclick: () => openTerminal(item.id) },
      mark(item.mark), el('span', { class: 'name' }, item.name), el('span', { class: 'sentence' }, item.sentence)));
  }
  const idle = s.machines.filter(m => !s.items.some(i => i.group === m));
  if (idle.length) {
    list.push(el('h2', {}, el('span', {}, 'Connect to')));
    for (const m of idle) list.push(el('button', { class: 'row idle act', onclick: () => send({ t: 'open', machine: m }) }, mark('ended'), el('span', { class: 'name' }, m), el('span', { class: 'sentence' }, 'New terminal there')));
  }
  $('#items').replaceChildren(...list);
  $('#empty').hidden = s.items.length > 0;
  if (app.open) {
    const item = s.items.find(i => i.id === app.open);
    // A list from before the terminal was asked for may not know it yet.
    if (!item && app.lastSync < app.openAsked) return;
    if (!item) { closeTerminal(); toast('That terminal was closed.'); return; }
    $('#t-name').textContent = item.name;
    $('#t-name').style.color = item.isCareful ? 'var(--error)' : '';
    const card = $('#question');
    card.hidden = !item.question;
    card.replaceChildren(...(item.question ? [questionCard(item, true)] : []));
  }
}

function theme(t) {
  if (!t || theme.last === JSON.stringify(t)) return;
  theme.last = JSON.stringify(t);
  const root = document.documentElement.style;
  for (const k of ['terminal', 'sidebar', 'raised', 'hairline', 'text', 'muted', 'attention', 'working', 'done', 'error']) root.setProperty('--' + k, t[k]);
  root.setProperty('--on-attention', t.onAttention);
  document.documentElement.style.colorScheme = t.isDark ? 'dark' : 'light';
  $('meta[name="theme-color"]').setAttribute('content', t.sidebar);
  if (term) term.options.theme = xtermTheme(t);
}

function xtermTheme(t) {
  const names = ['black', 'red', 'green', 'yellow', 'blue', 'magenta', 'cyan', 'white'];
  const colors = { background: t.terminal, foreground: t.text, cursor: t.cursor, cursorAccent: t.terminal, selectionBackground: t.selection };
  names.forEach((n, i) => { colors[n] = t.ansi[i]; colors['bright' + n[0].toUpperCase() + n.slice(1)] = t.ansi[i + 8]; });
  return colors;
}

$('#new').addEventListener('click', () => {
  const s = app.state;
  if (!s) return;
  const places = [['This Mac', null], ...s.machines.map(m => [m, m])];
  sheet('New terminal', 'Where should it run?', places.map(([label, machine]) => [label, '', () => send({ t: 'open', machine: machine || undefined })]));
});

// MARK: A terminal

let term = null, fit = null;

function makeTerminal() {
  if (term) return;
  term = new Terminal({
    fontFamily: 'ui-monospace, "SF Mono", Menlo, monospace', fontSize: app.fontSize, lineHeight: 1.12, scrollback: 3000,
    disableStdin: true, cursorBlink: false, allowProposedApi: false, convertEol: false,
    theme: app.state && app.state.theme ? xtermTheme(app.state.theme) : undefined,
  });
  fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  term.open($('#screen'));
  // Showing only: the keyboard is for the field below, never for the terminal itself.
  const helper = $('#screen .xterm-helper-textarea');
  if (helper) { helper.setAttribute('inputmode', 'none'); helper.setAttribute('tabindex', '-1'); helper.addEventListener('focus', () => helper.blur()); }
}

function openTerminal(id) {
  app.open = id; app.number = 0; app.openAsked = Date.now();
  $('#t-name').textContent = '';
  // Shown first: the terminal measures its letters on screen.
  show('terminal');
  makeTerminal();
  term.reset();
  render();
  watch();
}

function closeTerminal() {
  stopGlide();
  if (app.open) send({ t: 'unwatch' });
  app.open = null; app.number = 0;
  $('#words').blur();
  show('list');
}

/** The size the phone has room for, at the phone's own text size. */
function phoneSize() {
  const was = term.options.fontSize;
  if (was !== app.fontSize) term.options.fontSize = app.fontSize;
  const d = fit.proposeDimensions() || { cols: 40, rows: 20 };
  if (was !== app.fontSize) term.options.fontSize = was;
  return { cols: Math.max(20, Math.min(400, d.cols)), rows: Math.max(5, Math.min(200, d.rows)) };
}

function watch() {
  if (!app.open || !app.isIn || !term) return;
  const { cols, rows } = phoneSize();
  app.cols = cols; app.rows = rows;
  send({ t: 'watch', id: app.open, cols, rows });
  send({ t: 'seen', id: app.open });
}

/** A fresh copy of the terminal follows, at this size. */
function begin(m) {
  app.number = m.number; app.isPhoneSize = m.isPhoneSize;
  stopGlide(); finger.rest = 0;
  term.reset();
  term.options.fontSize = m.isPhoneSize ? app.fontSize : macFont(m.cols);
  term.resize(m.cols, m.rows);
  $('#macsize').hidden = m.isPhoneSize;
}

/** Small enough that much of the Mac's width fits on the phone, but never too small to read. The rest is a sideways scroll away. */
function macFont(cols) {
  if (!macFont.ratio) {
    const probe = el('span', { style: 'position:absolute;visibility:hidden;font:100px ui-monospace, "SF Mono", Menlo, monospace;white-space:pre' }, 'M'.repeat(10));
    document.body.append(probe); macFont.ratio = probe.getBoundingClientRect().width / 1000; probe.remove();
  }
  const width = $('#screen').clientWidth - 12;
  return Math.max(7, Math.min(app.fontSize, Math.floor(width / (cols * macFont.ratio) * 10) / 10));
}

function screen(buffer) {
  if (buffer.byteLength < 4 || !term) return;
  const number = new DataView(buffer).getUint32(0);
  if (number !== app.number) return;
  term.write(new Uint8Array(buffer, 4));
}

// MARK: Scrolling with a finger

// xterm.js scrolls only with a wheel, so a finger moving up or down is followed here. It goes back through the phone's own copy of the history,
// or, for a program that takes the mouse or fills the screen (Claude Code, less, vim), to the Mac, where its own wheel would send it.
// At the Mac's size the box the terminal sits in scrolls too: up and down are handled here, sideways is left to the browser.
const finger = { axis: null, x0: 0, y0: 0, y: 0, column: 0, row: 0, moves: [], rest: 0, top: 0, glide: 0, tokens: 6, filled: 0 };

function cellHeight() {
  const s = term && $('#screen .xterm-screen');
  return s && term.rows ? s.getBoundingClientRect().height / term.rows : 0;
}

/** A program that takes the mouse or fills the screen scrolls itself: the Mac sends it wheel turns or arrow keys. */
function programScrolls() { return term.buffer.active.type !== 'normal' || term.modes.mouseTrackingMode !== 'none'; }

/** As on the Mac: about a hundred turns a second, and at most six at once. */
function turns(wanted) {
  const now = performance.now();
  finger.tokens = Math.min(6, finger.tokens + (now - finger.filled) / 10); finger.filled = now;
  const n = Math.min(wanted, Math.floor(finger.tokens));
  finger.tokens -= n;
  return n;
}

/** The history, or the program. `px` more than zero goes towards what came before. Answers the points that couldn't be used. */
function scrollLines(px) {
  const cell = cellHeight();
  if (!cell) return px;
  finger.rest += px;
  const lines = Math.trunc(finger.rest / cell);
  if (!lines) return 0;
  finger.rest -= lines * cell;
  if (programScrolls()) {
    const n = turns(Math.min(Math.abs(lines), 6));
    if (n && app.open) send({ t: 'scroll', lines: Math.sign(lines) * n, column: finger.column, row: finger.row });
    return 0;
  }
  const b = term.buffer.active;
  const can = lines > 0 ? Math.min(lines, b.viewportY) : Math.max(lines, b.viewportY - b.baseY);
  if (can) term.scrollLines(-can);
  if (can === lines) return 0;
  finger.rest = 0;
  return (lines - can) * cell;
}

/** The box, when the terminal at the Mac's size is taller than the phone. */
function scrollBox(px) {
  const box = $('#screen'), max = box.scrollHeight - box.clientHeight;
  if (max <= 0) return px;
  if (Math.abs(box.scrollTop - finger.top) > 1) finger.top = box.scrollTop;
  const want = finger.top - px, top = Math.max(0, Math.min(max, want));
  finger.top = top; box.scrollTop = top;
  return want < 0 ? -want : want > max ? max - want : 0;
}

/** Back through the history: the top of the box first. Forward: the history comes to its end first, so new lines show as they come, then the box. */
function scrollBy(px) {
  if (!term || !px) return px;
  if (px > 0) { const rest = scrollBox(px); return rest > 0 ? scrollLines(rest) : rest; }
  if (programScrolls()) { const rest = scrollBox(px); return rest < 0 ? scrollLines(rest) : rest; }
  const rest = scrollLines(px);
  return rest < 0 ? scrollBox(rest) : rest;
}

function under(t) {
  const s = term && $('#screen .xterm-screen');
  if (!s) return;
  const r = s.getBoundingClientRect();
  finger.column = Math.max(0, Math.min(term.cols - 1, Math.floor((t.clientX - r.left) / (r.width / term.cols))));
  finger.row = Math.max(0, Math.min(term.rows - 1, Math.floor((t.clientY - r.top) / (r.height / term.rows))));
}

function stopGlide() { if (finger.glide) cancelAnimationFrame(finger.glide); finger.glide = 0; }

/** After a flick it goes on by itself and slows down, as lists on the iPhone do, until it reaches an end. */
function glide(v) {
  let last = performance.now();
  const step = now => {
    const dt = Math.min(50, now - last); last = now;
    const moved = v * dt;
    v *= Math.pow(0.998, dt);
    if (scrollBy(moved) !== 0 || Math.abs(v) < 0.05) { finger.glide = 0; return; }
    finger.glide = requestAnimationFrame(step);
  };
  finger.glide = requestAnimationFrame(step);
}

const screenBox = $('#screen');
screenBox.addEventListener('touchstart', e => {
  stopGlide();
  if (e.touches.length !== 1 || !term || e.target.closest('.scrollbar')) { finger.axis = 'none'; return; }
  const t = e.touches[0];
  finger.axis = null; finger.x0 = t.clientX; finger.y0 = finger.y = t.clientY; finger.rest = 0;
  finger.moves = [[e.timeStamp, t.clientY]];
  under(t);
}, { passive: true });
screenBox.addEventListener('touchmove', e => {
  if (finger.axis === 'none' || e.touches.length !== 1) return;
  const t = e.touches[0];
  if (!finger.axis) {
    const dx = t.clientX - finger.x0, dy = t.clientY - finger.y0;
    if (Math.hypot(dx, dy) < 6) return;
    finger.axis = Math.abs(dy) >= Math.abs(dx) ? 'y' : 'x';
  }
  if (finger.axis !== 'y') return;
  if (e.cancelable) e.preventDefault();
  under(t);
  const dy = t.clientY - finger.y; finger.y = t.clientY;
  finger.moves.push([e.timeStamp, t.clientY]);
  while (finger.moves.length > 2 && e.timeStamp - finger.moves[0][0] > 100) finger.moves.shift();
  scrollBy(dy);
}, { passive: false });
screenBox.addEventListener('touchend', e => {
  const was = finger.axis; finger.axis = null;
  if (was !== 'y') return;
  const m = finger.moves, first = m[0], latest = m[m.length - 1];
  // A finger that stopped before it was lifted leaves the screen where it is.
  if (m.length < 2 || e.timeStamp - latest[0] > 60 || latest[0] <= first[0]) return;
  const v = (latest[1] - first[1]) / (latest[0] - first[0]);
  if (Math.abs(v) > 0.1) glide(v);
}, { passive: true });
screenBox.addEventListener('touchcancel', () => { finger.axis = null; }, { passive: true });

let sizeTimer = null;
function sizeChanged() {
  clearTimeout(sizeTimer);
  sizeTimer = setTimeout(() => {
    if (app.screen !== 'terminal' || !term || !app.isIn) return;
    const { cols, rows } = phoneSize();
    if (cols === app.cols && rows === app.rows) return;
    app.cols = cols; app.rows = rows;
    send({ t: 'size', cols, rows });
  }, 150);
}

$('#back').addEventListener('click', closeTerminal);
$('#fit').addEventListener('click', () => send({ t: 'fit' }));
$('#close').addEventListener('click', () => { if (app.open) send({ t: 'close', id: app.open }); });

function askToClose(id, why) {
  const item = app.state && app.state.items.find(i => i.id === id);
  sheet(`Close “${item ? item.name : 'this terminal'}”?`, why, [['Close', 'danger', () => send({ t: 'close', id, force: true })]]);
}

/** A few choices from below, and a way out. */
function sheet(title, words, choices) {
  const s = $('#sheet'), card = $('.card', s);
  const done = () => { s.hidden = true; };
  card.replaceChildren(el('h3', {}, title), words ? el('p', {}, words) : null,
    el('div', { class: 'choices' }, ...choices.map(([label, kind, act]) => el('button', { class: kind || '', onclick: () => { done(); act(); } }, label)),
      el('button', { class: 'cancel', onclick: done }, 'Cancel')));
  s.hidden = false;
  s.onclick = e => { if (e.target === s) done(); };
}

// MARK: Typing

const words = $('#words');
const keys = { esc: '\x1b', tab: '\t', stab: '\x1b[Z', up: 'A', down: 'B', right: 'C', left: 'D', cc: '\x03', cd: '\x04', cr: '\x12', cl: '\x0c', cz: '\x1a', enter: '\r' };

/** What is in the field goes first, as it is. */
function flush(withReturn) {
  const text = words.value;
  // Kept in the field until it can go.
  if (!app.isIn || !app.socket || app.socket.readyState !== 1) { if (text || withReturn) toast('Not sent: your Mac isn’t connected right now.'); return false; }
  words.value = ''; grow();
  if (!text) { if (withReturn) send({ t: 'keys', text: '\r' }); return true; }
  if (text.includes('\n')) { send({ t: 'paste', text }); if (withReturn) send({ t: 'keys', text: '\r' }); }
  else send({ t: 'keys', text: withReturn ? text + '\r' : text });
  return true;
}

function grow() { words.style.height = 'auto'; words.style.height = Math.min(words.scrollHeight + 2, 140) + 'px'; }

words.addEventListener('input', grow);
words.addEventListener('keydown', e => {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); flush(true); }
});
$('#composer').addEventListener('submit', e => { e.preventDefault(); flush(true); });

for (const b of document.querySelectorAll('#keys button')) {
  // Pressing a key keeps the keyboard where it is.
  b.addEventListener('pointerdown', e => e.preventDefault());
  b.addEventListener('click', () => {
    const name = b.dataset.key;
    if (name === 'enter') { flush(true); return; }
    if (!flush(false)) return;
    let sequence = keys[name];
    if (sequence.length === 1 && 'ABCD'.includes(sequence)) sequence = (term && term.modes.applicationCursorKeysMode ? '\x1bO' : '\x1b[') + sequence;
    send({ t: 'keys', text: sequence });
  });
}

// MARK: The phone around it

function layout() {
  const v = window.visualViewport;
  const height = v ? v.height : window.innerHeight;
  document.documentElement.style.setProperty('--vh', height + 'px');
  document.documentElement.style.setProperty('--vy', (v ? v.offsetTop : 0) + 'px');
  document.body.classList.toggle('typing', height < window.innerHeight - 120);
  sizeChanged();
}
if (window.visualViewport) { visualViewport.addEventListener('resize', layout); visualViewport.addEventListener('scroll', layout); }
window.addEventListener('resize', layout);

document.addEventListener('visibilitychange', () => {
  const shown = document.visibilityState === 'visible';
  if (!shown) { stopGlide(); send({ t: 'shown', is: false }); if (app.open) send({ t: 'unwatch' }); return; }
  if (app.socket && app.socket.readyState === 1 && app.isIn) { send({ t: 'shown', is: true }); watch(); }
  else { app.tries = 0; connect(); }
});
window.addEventListener('online', () => { app.tries = 0; status(); connect(); });
window.addEventListener('offline', () => { status(); });

// The Mac says something at least every fifteen seconds. Silence for longer means the connection is gone.
setInterval(() => {
  if (app.socket && app.socket.readyState === 1 && Date.now() - app.lastHeard > 40000) app.socket.close();
  if (!app.isIn) status();
}, 5000);

if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('/sw.js').catch(() => {});
  navigator.serviceWorker.addEventListener('message', e => { if (e.data && e.data.open) { if (app.isIn) openTerminal(e.data.open); else { app.open = e.data.open; app.openAsked = Date.now(); } } });
}

// For tests on the Mac: what the Mac would say, said directly.
window.linger = { said, screen, app };

// MARK: Start

layout();
const wanted = new URLSearchParams(location.search).get('open');
if (wanted) { app.open = wanted; app.openAsked = Date.now(); }
if (!isApp && !location.search.includes('safari')) show('install');
else {
  if (!kept.read('phone')) show('pair');
  else if (app.state) { render(); show('list'); } else show('list');
  status();
  connect();
}
