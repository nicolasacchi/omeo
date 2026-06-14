import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["granules", "doses", "days", "total", "remindersToggle", "reminderTimes", "timeInputs"]

  calculate() {
    const granules = parseInt(this.granulesTarget.value) || 0
    const doses = parseInt(this.dosesTarget.value) || 0
    const days = parseInt(this.daysTarget.value) || 0
    this.totalTarget.textContent = granules * doses * days
  }

  toggleReminders() {
    if (this.remindersToggleTarget.checked) {
      this.reminderTimesTarget.classList.remove("hidden")
    } else {
      this.reminderTimesTarget.classList.add("hidden")
    }
  }

  addTime() {
    const row = document.createElement("div")
    row.className = "flex items-center gap-2"
    row.setAttribute("data-reminder-row", "")

    const input = document.createElement("input")
    input.type = "time"
    input.name = "prescription[reminder_times][]"
    input.value = "08:00"
    input.className = "rounded-lg border-stone-300 shadow-sm focus:border-emerald-500 focus:ring-emerald-500 text-sm"

    const button = document.createElement("button")
    button.type = "button"
    button.setAttribute("data-action", "prescription-calculator#removeTime")
    // Reuse the i18n'd label rendered on the server-side rows (data attribute on
    // the container) so dynamically-added rows stay translated too.
    button.setAttribute("aria-label", this.timeInputsTarget.dataset.removeLabel || "Remove reminder time")
    button.className = "text-stone-400 hover:text-red-600 text-lg leading-none px-1"
    button.textContent = "×"

    row.appendChild(input)
    row.appendChild(button)
    this.timeInputsTarget.appendChild(row)
  }

  removeTime(event) {
    const row = event.target.closest("[data-reminder-row]")
    if (row) row.remove()
  }
}
