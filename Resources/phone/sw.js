'use strict';
// Keeps the app itself on the phone, so that it opens and says what is going on even when the Mac can't be reached.
// Shows notifications from the Mac, and opens the terminal they are about.

const shelf = 'linger-1';
const files = ['/', '/app.js', '/app.css', '/xterm.js', '/xterm.css', '/addon-fit.js', '/manifest.webmanifest', '/icon-180.png', '/icon-192.png'];

self.addEventListener('install', e => { e.waitUntil(caches.open(shelf).then(c => c.addAll(files)).then(() => self.skipWaiting())); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k !== shelf).map(k => caches.delete(k)))).then(() => self.clients.claim())); });

// The Mac's own copy when it answers, the kept one when it doesn't.
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || url.pathname === '/live') return;
  const path = url.pathname;
  e.respondWith((async () => {
    const shelved = await caches.open(shelf);
    try {
      const fresh = await fetch(e.request, { cache: 'no-store', signal: AbortSignal.timeout(4000) });
      if (fresh.ok && files.includes(path)) shelved.put(path, fresh.clone());
      return fresh;
    } catch {
      return (await shelved.match(path)) || (await shelved.match('/')) || Response.error();
    }
  })());
});

self.addEventListener('push', e => {
  let m = {};
  try { m = e.data ? e.data.json() : {}; } catch {}
  e.waitUntil(self.registration.showNotification(m.title || 'Linger', { body: m.body || '', tag: m.id || undefined, data: { id: m.id }, icon: '/icon-192.png' }));
});

self.addEventListener('notificationclick', e => {
  e.notification.close();
  const id = e.notification.data && e.notification.data.id;
  e.waitUntil((async () => {
    const open = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of open) { await c.focus(); if (id) c.postMessage({ open: id }); return; }
    await self.clients.openWindow(id ? '/?open=' + encodeURIComponent(id) : '/');
  })());
});
