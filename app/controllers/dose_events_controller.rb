class DoseEventsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def create
    @prescription = current_family.prescriptions.find(params[:prescription_id])

    status = params[:status].to_s
    unless DoseEvent.statuses.key?(status)
      return redirect_to @prescription, alert: t("flash.dose_events.invalid_status")
    end

    # Tenant + course integrity: a reminder_id, if given, must belong to THIS
    # prescription -- .find (not find_by) so a foreign/garbage id 404s rather
    # than silently attaching the wrong reminder.
    reminder = params[:reminder_id].present? ? @prescription.reminders.find(params[:reminder_id]) : nil

    @prescription.dose_events.create!(
      family: current_family,
      user: current_user,
      reminder: reminder,
      status: status,
      source: :web,
      recorded_at: Time.current
    )

    notice = status == "taken" ? t("flash.dose_events.recorded_taken") : t("flash.dose_events.recorded_skipped")
    redirect_to @prescription, notice: notice
  end
end
