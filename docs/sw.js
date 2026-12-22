// The web app moved to app/ with its own worker. This one replaces the old worker here and removes itself.
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (e) => e.waitUntil(caches.delete("nagisen-v3").then(() => self.registration.unregister())));
