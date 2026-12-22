module Api
  module PrescriptionJson
    module_function

    # +doses+ is { "taken" => n, "skipped" => n }; lists pass it to avoid a
    # count per row.
    def call(prescription, doses: nil)
      {
        id: prescription.id,
        status: prescription.status,
        remedy: RemedyJson.brief(prescription.remedy),
        member: MemberJson.brief(prescription.family_member),
        granules_per_dose: prescription.granules_per_dose,
        doses_per_day: prescription.doses_per_day,
        days: prescription.days,
        total_granules: prescription.total_deducted,
        started_at: prescription.started_at&.iso8601,
        ends_at: prescription.started_at&.advance(days: prescription.days)&.iso8601,
        reminders_enabled: prescription.reminders_enabled,
        reminder_times: prescription.reminder_times || [],
        progress: progress(prescription, doses: doses),
        created_by: prescription.user&.email,
        created_at: prescription.created_at.iso8601
      }
    end

    def progress(prescription, doses: nil)
      doses ||= prescription.dose_events.group(:status).count
      taken = doses.fetch("taken", 0)
      {
        taken: taken,
        skipped: doses.fetch("skipped", 0),
        scheduled: prescription.total_scheduled_doses,
        adherence_percent: prescription.adherence_percent(taken)
      }
    end
  end
end
