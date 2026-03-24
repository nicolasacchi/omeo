import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String, interval: { type: Number, default: 3000 } }

  connect() {
    this.timer = setInterval(() => this.poll(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  poll() {
    fetch(this.urlValue, { headers: { "Accept": "text/html" } })
      .then(response => response.text())
      .then(html => {
        if (!html.includes("animate-spin")) {
          clearInterval(this.timer)
          document.location.reload()
        }
      })
  }
}
