class CompletePrescriptionsJob < ApplicationJob
  queue_as :default

  # A prescribed course has a fixed length (days) but nothing ever flips its
  # status once that window elapses -- left alone, every course stays
  # :active forever. Sweep periodically and complete any course whose
  # prescribed length has run out. Purely a status transition: does NOT
  # restore/adjust remedy stock (doses were consumed as prescribed, unlike a
  # cancellation) and does NOT touch reminders. See Prescription#complete_course!.
  def perform
    Prescription.due_for_completion.each do |prescription|
      complete(prescription)
    end
  end

  private

  # Rescue per-record so one bad row doesn't abort the sweep (mirrors
  # ReapStuckScanSessionsJob).
  def complete(prescription)
    prescription.complete_course!
    Rails.logger.info("CompletePrescriptionsJob: completed prescription ##{prescription.id} (started #{prescription.started_at}, #{prescription.days}d course)")
  rescue => e
    Rails.logger.error("CompletePrescriptionsJob: failed to complete prescription ##{prescription.id}: #{e.class} #{e.message}")
  end
end
