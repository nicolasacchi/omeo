module Api
  module ReminderJson
    module_function

    def call(reminder)
      prescription = reminder.prescription
      {
        id: reminder.id,
        prescription_id: prescription.id,
        remedy: RemedyJson.brief(prescription.remedy),
        member: MemberJson.brief(prescription.family_member),
        granules: prescription.granules_per_dose,
        scheduled_at: reminder.scheduled_at&.iso8601,
        delivered: reminder.delivered?,
        outcome: reminder.dose_event&.status
      }
    end
  end
end
