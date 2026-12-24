module Api
  module PrescriptionJson
    module_function

    # Lists preload :dose_events and pass the count of reminders, to avoid
    # queries per row.
    def call(prescription, reminders_scheduled: prescription.reminders.count)
      {
        id: prescription.id,
        status: prescription.status,
        remedy: RemedyJson.brief(prescription.remedy),
        member: MemberJson.brief(prescription.family_member),
        granules_per_dose: prescription.granules_per_dose,
        doses_per_day: prescription.doses_per_day,
        days: prescription.days,
        total_granules: prescription.total_deducted,
        used_granules: prescription.used_granules,
        started_at: prescription.started_at&.iso8601,
        ends_at: prescription.started_at&.advance(days: prescription.days)&.iso8601,
        reminders_enabled: prescription.reminders_enabled,
        reminder_times: prescription.reminder_times || [],
        reminders_scheduled: reminders_scheduled,
        progress: progress(prescription),
        created_by: prescription.user&.email,
        via: prescription.via,
        created_at: prescription.created_at.iso8601
      }
    end

    def progress(prescription)
      taken, skipped = prescription.dose_events.partition(&:taken?).map(&:size)
      {
        taken: taken,
        skipped: skipped,
        scheduled: prescription.total_scheduled_doses,
        adherence_percent: prescription.adherence_percent(taken)
      }
    end
  end
end
