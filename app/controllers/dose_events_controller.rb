class DoseEventsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def create
    @prescription = current_family.prescriptions.find(params[:prescription_id])

    status = params[:status].to_s
    unless DoseEvent.statuses.key?(status)
      return redirect_back_or_to @prescription, alert: t("flash.dose_events.invalid_status")
    end

    if params[:reminder_id].present?
      # Scoped to THIS prescription, and .find rather than find_by, so a
      # foreign/garbage id 404s instead of logging against the wrong reminder.
      reminder = @prescription.reminders.find(params[:reminder_id])
      reminder.record_outcome!(status: status, user: current_user, source: :web)
    elsif params[:dose_event_id].present?
      # Corrects a dose that answered no reminder.
      @prescription.dose_events.find(params[:dose_event_id]).update!(status: status, user: current_user, source: :web)
    else
      @prescription.log_dose!(status: status, user: current_user, source: :web)
    end

    notice = status == "taken" ? t("flash.dose_events.recorded_taken") : t("flash.dose_events.recorded_skipped")
    redirect_back_or_to @prescription, notice: notice
  end
end
