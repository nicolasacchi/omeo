import { Controller } from "@hotwired/stimulus"

// Submits the search form once the user pauses typing.
export default class extends Controller {
  submitSoon() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.element.requestSubmit(), 250)
  }

  started({ detail: { formSubmission } }) {
    clearTimeout(this.timer)
    this.submission = formSubmission
  }

  // A link was followed: results arriving now would take the user back to them.
  cancel() {
    clearTimeout(this.timer)
    this.submission?.stop()
  }

  disconnect() {
    this.cancel()
  }
}
