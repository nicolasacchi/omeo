import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "list", "noResults"]

  filter() {
    // Debounce so we don't re-walk the whole list on every keystroke.
    clearTimeout(this._debounce)
    this._debounce = setTimeout(() => this.apply(), 120)
  }

  apply() {
    const tokens = this.normalize(this.inputTarget.value).split(/\s+/).filter(Boolean)
    const items = this.listTarget.querySelectorAll("[data-search-name]")
    let visible = 0

    items.forEach(item => {
      // Memoize the normalized name once — the list is server-rendered so it
      // never goes stale, and this avoids re-running NFD + the regex per key.
      const name = item._searchNorm || (item._searchNorm = this.normalize(item.dataset.searchName))
      // All tokens must appear (order-independent), so "arnica 30" matches
      // "arnica montana 30ch".
      const match = tokens.every(token => name.includes(token))
      item.style.display = match ? "" : "none"
      if (match) visible++
    })

    if (this.hasNoResultsTarget) {
      this.noResultsTarget.classList.toggle("hidden", visible > 0 || items.length === 0)
    }
  }

  disconnect() {
    clearTimeout(this._debounce)
  }

  // Lowercase and strip diacritics so "belladonna" matches an accented "Belladónna".
  normalize(str) {
    return (str || "")
      .toLowerCase()
      .normalize("NFD")
      .replace(/\p{Diacritic}/gu, "")
  }
}
