import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String, interval: { type: Number, default: 10000 } }
  static targets = ["elapsed"]

  connect() {
    this.startTime = Date.now()
    this.timer = setInterval(() => this.poll(), this.intervalValue)
    this.elapsedTimer = setInterval(() => this.updateElapsed(), 1000)
  }

  disconnect() {
    clearInterval(this.timer)
    clearInterval(this.elapsedTimer)
  }

  poll() {
    fetch(this.urlValue, { headers: { "Accept": "text/html" } })
      .then(response => response.ok ? response.text() : Promise.reject(response.status))
      .then(html => {
        if (!html.includes("animate-spin")) {
          clearInterval(this.timer)
          clearInterval(this.elapsedTimer)
          document.location.reload()
        }
      })
      .catch(() => {
        // Transient network/server error: swallow and let the next interval
        // retry rather than leaving an unhandled promise rejection.
      })
  }

  updateElapsed() {
    if (!this.hasElapsedTarget) return
    const seconds = Math.floor((Date.now() - this.startTime) / 1000)
    const mins = Math.floor(seconds / 60)
    const secs = seconds % 60
    this.elapsedTarget.textContent = `${mins}:${secs.toString().padStart(2, "0")}`
  }
}
