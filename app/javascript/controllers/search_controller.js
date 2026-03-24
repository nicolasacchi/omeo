import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "list"]

  filter() {
    const query = this.inputTarget.value.toLowerCase()
    const items = this.listTarget.querySelectorAll("[data-search-name]")

    items.forEach(item => {
      const name = item.dataset.searchName
      item.style.display = name.includes(query) ? "" : "none"
    })
  }
}
