// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

// Register the PWA service worker (routes + manifest already exist via
// rails/pwa). Guarded feature-detect + a .catch (never throw) so this is a
// no-op on browsers without support and never breaks page load if
// registration fails (e.g. served over plain HTTP in some dev setups).
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/service-worker.js").catch((error) => {
      console.warn("Service worker registration failed:", error)
    })
  })
}
