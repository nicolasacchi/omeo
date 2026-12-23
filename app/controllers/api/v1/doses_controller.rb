module Api
  module V1
    class DosesController < BaseController
      before_action :set_prescription

      def index
        render_page(@prescription.dose_events.includes(:user).order(recorded_at: :desc, id: :desc)) do |dose|
          DoseJson.call(dose)
        end
      end

      def create
        status = params.require(:status)
        return render_invalid(:status, "must be taken or skipped") unless DoseEvent.statuses.key?(status)
        raise Prescription::NotActive unless @prescription.active?

        # Resolved through the prescription: a reminder of another one is a 404.
        target = params[:reminder_id].nil? ? nil : @prescription.reminders.find(params[:reminder_id].to_s)
        outcome = { status: status, user: current_user, source: :api }
        dose = target ? target.record_outcome!(**outcome) : @prescription.log_dose!(**outcome)
        render_data({ dose: DoseJson.call(dose), progress: PrescriptionJson.progress(@prescription) }, status: :created)
      end

      # For a dose recorded by mistake. A reminder it answered is open again.
      # What a cancelled course used is settled, so its doses stay.
      def destroy
        raise Prescription::NotActive if @prescription.cancelled?

        @prescription.dose_events.find(params[:id]).destroy!
        render_data({ deleted: true, progress: PrescriptionJson.progress(@prescription) })
      end

      private

      def set_prescription
        @prescription = current_family.prescriptions.find(params[:prescription_id])
      end
    end
  end
end
