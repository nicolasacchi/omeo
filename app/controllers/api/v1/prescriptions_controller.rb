module Api
  module V1
    class PrescriptionsController < BaseController
      PLAN_LIMITS = { granules_per_dose: 1..50, doses_per_day: 1..24, days: 1..365 }.freeze
      TIME_FORMAT = /\A([01]?\d|2[0-3]):([0-5]\d)\z/
      MAX_REMINDER_TIMES = 10

      before_action :set_prescription, only: [ :show, :update, :cancel ]

      def index
        scope = current_family.prescriptions
        if (status = params[:status].presence)
          return render_invalid(:status, "must be active, completed or cancelled") unless Prescription.statuses.key?(status)
          scope = scope.where(status: status)
        end
        if params[:member_id].present?
          scope = scope.where(family_member: current_family.family_members.find(params[:member_id].to_s))
        end
        if params[:remedy_id].present?
          scope = scope.where(remedy: current_family.remedies.find(params[:remedy_id].to_s))
        end

        doses = dose_counts(scope)
        render_page(scope.includes(:remedy, :family_member, :user).order(created_at: :desc, id: :desc)) do |prescription|
          PrescriptionJson.call(prescription, doses: doses.fetch(prescription.id, {}))
        end
      end

      def show
        reminders = @prescription.reminders.includes(:dose_event).order(:scheduled_at, :id)
        render_data PrescriptionJson.call(@prescription)
          .merge(reminders: reminders.map { |reminder| ReminderJson.call(reminder) })
      end

      def create
        remedy = current_family.remedies.find(params.require(:remedy_id).to_s)
        members = current_family.family_members.find(Array(params[:member_ids]).map(&:to_s).uniq)
        params.require(PLAN_LIMITS.keys)
        plan = plan_params
        settings = reminder_settings(doses_per_day: plan[:doses_per_day], current_times: [])

        created = Prescription.prescribe!(family: current_family, user: current_user, remedy: remedy, members: members, **plan, **settings)
        render_data created.map { |prescription| PrescriptionJson.call(prescription, doses: {}) }, status: :created
      rescue Prescription::InsufficientStock
        render_insufficient_stock(remedy, plan.values.reduce(:*) * [ members.size, 1 ].max)
      end

      def update
        raise Prescription::NotActive unless @prescription.active?

        changes = revision
        @prescription.revise!(changes) if changes.any?
        render_data PrescriptionJson.call(@prescription)
      rescue Prescription::InsufficientStock
        # The failed revision is still assigned: "was" is the plan in force.
        booked = @prescription.remedy_id_changed? ? 0 : @prescription.total_deducted_was
        render_insufficient_stock(@prescription.remedy, @prescription.total_deducted - booked)
      end

      def cancel
        raise Prescription::NotActive unless @prescription.cancel_and_restore!(acting_user: current_user)

        render_data PrescriptionJson.call(@prescription)
      end

      private

      def set_prescription
        @prescription = current_family.prescriptions.find(params[:id])
      end

      # { prescription_id => { "taken" => n, "skipped" => n } }
      def dose_counts(scope)
        DoseEvent.where(prescription_id: scope.select(:id)).group(:prescription_id, :status).count
          .each_with_object({}) { |((id, status), count), counts| (counts[id] ||= {})[status] = count }
      end

      def revision
        changes = plan_params
        changes[:remedy] = current_family.remedies.find(params[:remedy_id].to_s) if params.key?(:remedy_id)
        if params.key?(:member_id)
          changes[:family_member] = params[:member_id].nil? ? nil : current_family.family_members.find(params[:member_id].to_s)
        end
        changes.merge(reminder_settings(
          doses_per_day: changes.fetch(:doses_per_day, @prescription.doses_per_day),
          current_times: @prescription.reminder_times || []
        ))
      end

      # The plan fields present in the request, as integers.
      def plan_params
        PLAN_LIMITS.select { |field, _| params.key?(field) }.to_h do |field, limits|
          value = params[field].to_s
          unless value.match?(/\A\d+\z/) && limits.cover?(value.to_i)
            invalid!(field, "must be an integer between #{limits.min} and #{limits.max}")
          end
          [ field, value.to_i ]
        end
      end

      # What the request says about reminders, or {} when it says nothing.
      def reminder_settings(doses_per_day:, current_times:)
        enabled = reminders_param
        times = reminder_times_param
        return {} if enabled.nil? && times.nil?
        return { reminders_enabled: false, reminder_times: times || current_times } if enabled == false

        times ||= current_times
        times = Prescription.default_reminder_times(doses_per_day) if times.empty? && enabled
        { reminders_enabled: times.any?, reminder_times: times }
      end

      def reminders_param
        return unless params.key?(:reminders)

        case params[:reminders]
        when true, "true" then true
        when false, "false" then false
        # Null clears the setting of an existing plan; a new one has none yet.
        when nil then action_name == "update" ? false : nil
        else invalid!(:reminders, "must be true or false")
        end
      end

      def reminder_times_param
        return unless params.key?(:reminder_times)

        times = params[:reminder_times] || []
        invalid!(:reminder_times, "must be a list of HH:MM times") unless times.is_a?(Array)
        times = times.map do |time|
          hour, minute = time.to_s.match(TIME_FORMAT)&.captures
          invalid!(:reminder_times, "must be HH:MM times (24 h), got #{time.to_s.truncate(20).inspect}") unless hour
          "#{hour.rjust(2, "0")}:#{minute}"
        end.uniq.sort
        invalid!(:reminder_times, "can have at most #{MAX_REMINDER_TIMES} times") if times.size > MAX_REMINDER_TIMES
        times
      end

      # Rendered as 422 by the base controller, like a failed model validation.
      def invalid!(field, message)
        prescription = Prescription.new
        prescription.errors.add(field, message)
        raise ActiveRecord::RecordInvalid, prescription
      end

      def render_insufficient_stock(remedy, needed)
        available = remedy.reload.remaining_granules
        render_error :conflict, "insufficient_stock",
          "#{remedy.display_name} has #{available} granules left, #{needed} needed.",
          details: { available: [ available ], needed: [ needed ] }
      end
    end
  end
end
