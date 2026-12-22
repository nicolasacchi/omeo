module Api
  module V1
    class RemindersController < BaseController
      DEFAULT_SNOOZE_MINUTES = 30
      SNOOZE_MINUTES = 1..720

      before_action :set_reminder, only: [ :outcome, :snooze ]

      def index
        date = requested_date
        return render_invalid(:date, "must be a date like 2026-12-22") unless date

        scope = Reminder.where(prescription: current_family.prescriptions.not_cancelled, scheduled_at: date.all_day)
        scope = scope.where.missing(:dose_event) if params[:open] == "true"
        # preload, not includes: the "open" filter already joins dose_events.
        scope = scope.preload(:dose_event, prescription: [ :remedy, :family_member ]).order(:scheduled_at, :id)
        render_page(scope) { |reminder| ReminderJson.call(reminder) }
      end

      def outcome
        status = params.require(:status)
        return render_invalid(:status, "must be taken or skipped") unless DoseEvent.statuses.key?(status)
        return render_closed if @reminder.prescription.cancelled?

        @reminder.record_outcome!(status: status, user: current_user, source: :api)
        render_data ReminderJson.call(@reminder)
      end

      def snooze
        minutes = (params[:minutes].nil? ? DEFAULT_SNOOZE_MINUTES : params[:minutes]).to_s
        unless minutes.match?(/\A\d+\z/) && SNOOZE_MINUTES.cover?(minutes.to_i)
          return render_invalid(:minutes, "must be an integer between #{SNOOZE_MINUTES.min} and #{SNOOZE_MINUTES.max}")
        end
        return render_closed if @reminder.dose_event || !@reminder.prescription.active?

        @reminder.snooze!(minutes.to_i.minutes)
        render_data ReminderJson.call(@reminder)
      end

      private

      def set_reminder
        @reminder = Reminder.where(prescription: current_family.prescriptions).find(params[:id])
      end

      # Today in the app's time zone by default; nil when it is not a date.
      def requested_date
        return Date.current if params[:date].blank?

        value = params[:date].to_s
        Date.iso8601(value) if value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      rescue Date::Error
        nil
      end

      def render_closed
        render_error :conflict, "reminder_closed", "The reminder already has an outcome or its prescription is no longer active."
      end
    end
  end
end
