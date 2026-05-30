import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["field"]
  static values = { url: String }

  save(event) {
    const field = event?.target
    this.clearState(field)

    const data = {}
    this.fieldTargets.forEach(f => {
      data[f.name] = f.value
    })

    const token = document.querySelector("meta[name='csrf-token']")?.content

    fetch(this.urlValue, {
      method: "PATCH",
      headers: {
        "Content-Type": "application/json",
        "X-CSRF-Token": token,
        "Accept": "application/json"
      },
      body: JSON.stringify({ scan_item: data })
    })
      .then(response => {
        if (response.ok) {
          this.markSaved(field)
        } else {
          this.markError(field)
        }
      })
      .catch(() => this.markError(field))
  }

  clearState(field) {
    if (!field) return
    field.classList.remove("ring-1", "ring-red-500", "ring-emerald-500")
  }

  // Transient green ring confirms the auto-save landed.
  markSaved(field) {
    if (!field) return
    field.classList.add("ring-1", "ring-emerald-500")
    setTimeout(() => field.classList.remove("ring-1", "ring-emerald-500"), 1000)
  }

  // Persistent red ring flags an unsaved edit so it is not silently merged.
  markError(field) {
    if (!field) return
    field.classList.add("ring-1", "ring-red-500")
  }
}
