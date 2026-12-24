import { Controller } from "@hotwired/stimulus"

// Copies the text target, with what the person may have added to it. Without
// clipboard access (plain http, a refused permission) it selects the text, so
// that it can be copied by hand.
export default class extends Controller {
  static targets = [ "text", "status" ]
  static values = { copied: String, failed: String }

  async copy() {
    try {
      await navigator.clipboard.writeText(this.textTarget.value)
      this.statusTarget.textContent = this.copiedValue
    } catch {
      this.textTarget.focus()
      this.textTarget.select()
      this.statusTarget.textContent = this.failedValue
    }
  }
}
