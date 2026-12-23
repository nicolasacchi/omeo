import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["field"]
  static values = { url: String }

  save(event) {
    const data = {}
    this.fieldTargets.forEach(f => {
      data[f.name] = f.value
    })
    this.patch(data, event?.target)
  }

  // The reading was right after all: nothing to correct, only the mark goes.
  markClear(event) {
    this.patch({ unclear: false }, event.currentTarget)
  }

  patch(data, field) {
    this.clearState(field)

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
        if (response.status === 205) {
          // The row became clear or unclear, so its badge and the page's counts are outdated.
          window.location.reload()
        } else if (response.ok) {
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
