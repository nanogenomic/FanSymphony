/* FanSymphony service worker — offline-first for static PWA assets (no CDNs). */
"use strict";

const CACHE = "fansymphony-hub-v3";
const ASSETS = ["/", "/index.html", "/styles.css", "/app.js", "/manifest.webmanifest", "/icon.svg", "/apple-touch-icon.png"];

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(CACHE).then((cache) => cache.addAll(ASSETS)).then(() => self.skipWaiting()));
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin) return;
  // API + audio endpoints: network only (never cache live telemetry).
  if (url.pathname.startsWith("/api/") || url.pathname === "/pcm" ||
      url.pathname === "/live" || url.pathname === "/api/fans" || url.pathname === "/health") return;
  // Network-first for HTML/JS/CSS so deploys land immediately; fall back to
  // cache when offline.
  event.respondWith(
    fetch(event.request).then((res) => {
      if (res && res.ok) {
        const copy = res.clone();
        event.waitUntil(
          caches.open(CACHE).then((cache) => cache.put(event.request, copy))
        );
      }
      return res;
    }).catch(() => caches.match(event.request).then((hit) => hit || caches.match("/index.html")))
  );
});