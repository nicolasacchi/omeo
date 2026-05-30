import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "list"]

  filter() {
    const tokens = this.normalize(this.inputTarget.value).split(/\s+/).filter(Boolean)
    const items = this.listTarget.querySelectorAll("[data-search-name]")

    items.forEach(item => {
      const name = this.normalize(item.dataset.searchName)
      // All tokens must appear (order-independent), so "arnica 30" matches
      // "arnica montana 30ch".
      const match = tokens.every(token => name.includes(token))
      item.style.display = match ? "" : "none"
    })
  }

  // Lowercase and strip diacritics so "belladonna" matches an accented "Belladónna".
  normalize(str) {
    return (str || "")
      .toLowerCase()
      .normalize("NFD")
      .replace(/\p{Diacritic}/gu, "")
  }
}
