module Api
  module DoseJson
    module_function

    def call(dose)
      {
        id: dose.id,
        status: dose.status,
        recorded_at: dose.recorded_at.iso8601,
        source: dose.source,
        reminder_id: dose.reminder_id,
        user: dose.user&.email,
        via: dose.via
      }
    end
  end
end
