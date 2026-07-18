import { Controller } from "@hotwired/stimulus"

// Web Push (VAPID) subscribe/unsubscribe for dose reminders, from the
// Notifications section of the settings page. Feature-detects both browser
// support (serviceWorker + PushManager) and server-side configuration (VAPID
// keys present) before offering any button -- on an unsupported browser or
// an unconfigured server this just shows a status line, never a button that
// can only fail.
export default class extends Controller {
  static targets = [ "status", "enableButton", "disableButton" ]
  static values = {
    vapidPublicKeyUrl: String,
    subscribeUrl: String,
    destroyUrl: String,
    unsupported: String,
    unavailable: String,
    denied: String,
    error: String,
    enabledStatus: String,
    disabledStatus: String
  }

  async connect() {
    if (!("serviceWorker" in navigator) || !("PushManager" in window) || typeof Notification === "undefined") {
      this.setStatus(this.unsupportedValue)
      return
    }

    const key = await this.fetchVapidKey()
    if (!key) {
      this.setStatus(this.unavailableValue)
      return
    }
    this.vapidKey = key

    try {
      const registration = await navigator.serviceWorker.ready
      const subscription = await registration.pushManager.getSubscription()
      this.render(subscription)
    } catch (error) {
      this.setStatus(this.unavailableValue)
    }
  }

  async fetchVapidKey() {
    try {
      const response = await fetch(this.vapidPublicKeyUrlValue, { headers: { "Accept": "application/json" } })
      if (!response.ok) return null
      const data = await response.json()
      return data.public_key || null
    } catch (error) {
      return null
    }
  }

  render(subscription) {
    this.subscription = subscription || null

    if (this.subscription) {
      this.setStatus(this.enabledStatusValue)
      this.show(this.disableButtonTarget)
      this.hide(this.enableButtonTarget)
    } else {
      this.setStatus(this.disabledStatusValue)
      this.show(this.enableButtonTarget)
      this.hide(this.disableButtonTarget)
    }
  }

  async subscribe() {
    if (Notification.permission === "denied") {
      this.setStatus(this.deniedValue)
      return
    }

    try {
      const permission = await Notification.requestPermission()
      if (permission !== "granted") {
        this.setStatus(this.deniedValue)
        return
      }

      const registration = await navigator.serviceWorker.ready
      const subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: this.urlBase64ToUint8Array(this.vapidKey)
      })

      const response = await this.postSubscription(subscription)
      if (!response.ok) throw new Error(`subscribe failed: ${response.status}`)

      this.render(subscription)
    } catch (error) {
      this.setStatus(this.errorValue)
    }
  }

  async unsubscribe() {
    if (!this.subscription) return

    try {
      const endpoint = this.subscription.endpoint
      await this.subscription.unsubscribe()
      await fetch(`${this.destroyUrlValue}?endpoint=${encodeURIComponent(endpoint)}`, {
        method: "DELETE",
        headers: { "X-CSRF-Token": this.csrfToken(), "Accept": "application/json" }
      })
      this.render(null)
    } catch (error) {
      this.setStatus(this.errorValue)
    }
  }

  postSubscription(subscription) {
    const json = subscription.toJSON()
    return fetch(this.subscribeUrlValue, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-CSRF-Token": this.csrfToken(),
        "Accept": "application/json"
      },
      body: JSON.stringify({ endpoint: json.endpoint, keys: json.keys, user_agent: navigator.userAgent })
    })
  }

  csrfToken() {
    return document.querySelector("meta[name='csrf-token']")?.content
  }

  setStatus(text) {
    if (this.hasStatusTarget) this.statusTarget.textContent = text || ""
  }

  show(el) {
    el.classList.remove("hidden")
  }

  hide(el) {
    el.classList.add("hidden")
  }

  // pushManager.subscribe requires the VAPID public key as a Uint8Array; the
  // server hands it over base64url-encoded (the same wire format used for
  // the subscription's own p256dh/auth keys).
  urlBase64ToUint8Array(base64String) {
    const padding = "=".repeat((4 - (base64String.length % 4)) % 4)
    const base64 = (base64String + padding).replace(/-/g, "+").replace(/_/g, "/")
    const rawData = window.atob(base64)
    return Uint8Array.from([ ...rawData ].map((char) => char.charCodeAt(0)))
  }
}
