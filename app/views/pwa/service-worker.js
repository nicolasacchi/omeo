const CACHE_NAME = "remedium-v2"

// Static, unauthenticated assets only. "/" itself is NOT precached: it
// renders per-session dynamic content (the signed-in inventory dashboard vs.
// the signed-out marketing page), and precaching it would let one family's
// authenticated snapshot get served back later -- to that same browser
// offline, or worse to a different account signed in afterwards on a shared
// device. Keeping the shell to icons/manifest avoids ever caching stale
// inventory.
const SHELL_URLS = [ "/manifest.json", "/icon.png", "/icon.svg" ]

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => cache.addAll(SHELL_URLS))
  )
})

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k)))
    )
  )
})

self.addEventListener("fetch", (event) => {
  const { request } = event

  // Only handle same-origin GETs. Non-GET requests (form posts, Turbo
  // patch/delete) must always hit the network untouched, and cross-origin
  // requests (e.g. the vision/AI providers, CDNs) are never ours to cache or
  // intercept.
  if (request.method !== "GET") return
  if (new URL(request.url).origin !== self.location.origin) return

  // Network-first: always try a live response so authenticated, dynamic
  // pages (inventory, prescriptions, scans) never serve stale data while
  // online. The cache is only consulted as an offline fallback, and nothing
  // here ever writes a dynamic response into it at runtime -- it can only
  // ever return what was precached above.
  event.respondWith(
    fetch(request).catch(() => caches.match(request))
  )
})

// Web Push (VAPID) dose reminders. The payload is plain JSON built by
// CheckRemindersJob (title/body, no HTML) -- showNotification renders it as
// plain text, so there's no markup-injection concern the way there is for
// Telegram's parse_mode=HTML messages.
self.addEventListener("push", (event) => {
  let data = {}
  try {
    data = event.data ? event.data.json() : {}
  } catch (error) {
    data = { body: event.data ? event.data.text() : "" }
  }

  const title = data.title || "Remedium"
  const options = {
    body: data.body || "",
    icon: "/icon.png",
    badge: "/icon.png",
    data: data.data || {}
  }

  event.waitUntil(self.registration.showNotification(title, options))
})

// Focus an already-open tab if there is one, otherwise open a new one --
// either way land on the dashboard rather than wherever the tab happened to
// be, since a dose reminder isn't tied to any particular page.
self.addEventListener("notificationclick", (event) => {
  event.notification.close()

  const targetUrl = event.notification.data?.url || "/"

  event.waitUntil(
    clients.matchAll({ type: "window", includeUncontrolled: true }).then((windowClients) => {
      for (const client of windowClients) {
        if (client.url.startsWith(self.location.origin) && "focus" in client) {
          return client.focus()
        }
      }
      if (clients.openWindow) return clients.openWindow(targetUrl)
    })
  )
})
