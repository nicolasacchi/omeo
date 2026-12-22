class FamilyMembersController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  PAST_COURSES_LIMIT = 20
  TOP_REMEDIES_LIMIT = 5

  # A prescription with its dose tallies counted up front, so listing many
  # courses doesn't run Prescription's per-record count queries.
  Course = Data.define(:prescription, :taken, :skipped) do
    def total = prescription.total_scheduled_doses

    def recorded_percent = percent(taken + skipped).clamp(0, 100)

    def adherence_percent = percent(taken)

    private

    def percent(doses) = total.zero? ? 0 : (doses * 100.0 / total).round
  end

  def show
    @member = current_family.family_members.find(params[:id])
    prescriptions = current_family.prescriptions.where(family_member: @member)
    newest_first = prescriptions.includes(:remedy).order(started_at: :desc, id: :desc)

    active = newest_first.active.to_a
    past = newest_first.where.not(status: :active).limit(PAST_COURSES_LIMIT).to_a
    dose_counts = current_family.dose_events.where(prescription_id: (active + past).map(&:id))
      .group(:prescription_id, :status).count

    @active_courses = active.map { |rx| build_course(rx, dose_counts) }
    @past_courses = past.map { |rx| build_course(rx, dose_counts) }
    @top_remedies = top_remedies(prescriptions)
  end

  def create
    @member = current_family.family_members.build(family_member_params)
    if @member.save
      redirect_to settings_path, notice: t("flash.family_members.added", name: @member.name)
    else
      redirect_to settings_path, alert: @member.errors.full_messages.join(", ")
    end
  end

  def destroy
    @member = current_family.family_members.find(params[:id])
    @member.destroy
    redirect_to settings_path, notice: t("flash.family_members.removed")
  end

  private

  def family_member_params
    params.require(:family_member).permit(:name)
  end

  def build_course(prescription, dose_counts)
    Course.new(
      prescription: prescription,
      taken: dose_counts.fetch([ prescription.id, "taken" ], 0),
      skipped: dose_counts.fetch([ prescription.id, "skipped" ], 0)
    )
  end

  # [ [ remedy, prescriptions count ], ... ], most prescribed first.
  def top_remedies(prescriptions)
    counts = prescriptions.group(:remedy_id).order(Arel.sql("COUNT(*) DESC"), :remedy_id)
      .limit(TOP_REMEDIES_LIMIT).count
    remedies = current_family.remedies.where(id: counts.keys).index_by(&:id)
    counts.map { |remedy_id, count| [ remedies.fetch(remedy_id), count ] }
  end
end
