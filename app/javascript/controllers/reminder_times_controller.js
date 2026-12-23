import { Controller } from "@hotwired/stimulus"

// Proposes reminder times for the number of daily doses, for as long as the
// person has not changed the proposed ones.
export default class extends Controller {
  static targets = [ "doses", "list", "row" ]
  // { "1": ["08:00"], "2": ["08:00", "20:00"], ... }
  static values = { defaults: Object }

  connect() {
    this.proposed = this.defaultsValue[this.dosesTarget.value]
  }

  propose() {
    const times = this.defaultsValue[this.dosesTarget.value]
    if (!times || !this.untouched()) return

    this.listTarget.replaceChildren(...times.map((time) => this.buildRow(time)))
    this.proposed = times
  }

  untouched() {
    const current = Array.from(this.listTarget.querySelectorAll("input"), (input) => input.value)
    return current.join() === this.proposed?.join()
  }

  buildRow(time) {
    const row = this.rowTarget.content.firstElementChild.cloneNode(true)
    row.querySelector("input").value = time
    return row
  }
}
