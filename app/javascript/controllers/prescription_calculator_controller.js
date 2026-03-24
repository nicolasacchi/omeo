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
}
