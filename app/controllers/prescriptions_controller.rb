class PrescriptionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_prescription, only: [ :show, :edit, :update, :duplicate, :cancel ]

  def index
    @prescriptions = current_family.prescriptions.includes(:remedy, :family_member, :user).order(created_at: :desc)
  end

  def new
    @prescription = Prescription.new(granules_per_dose: 3, doses_per_day: 3, days: 3)
    load_form_data
  end

  def create
    @prescription = current_family.prescriptions.build(prescription_params)
    @prescription.user = current_user

    @prescription.save_and_deduct!
    @prescription.schedule_reminders!
    LowStockChecker.new(@prescription.remedy.reload).check!
    redirect_to @prescription, notice: "Prescription created. #{@prescription.total_deducted} granules deducted."
  rescue Prescription::InsufficientStock
    load_form_data
    flash.now[:alert] = "Insufficient stock. #{@prescription.remedy.display_name} has #{@prescription.remedy.remaining_granules} granules, but #{@prescription.total_deducted} needed."
    render :new, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid
    load_form_data
    render :new, status: :unprocessable_entity
  end

  def show
  end

  def edit
    load_form_data
  end

  def update
    old_remedy = @prescription.remedy
    old_total = @prescription.total_deducted

    @prescription.assign_attributes(prescription_params)

    Prescription.transaction do
      @prescription.recalculate_and_reconcile_inventory!(old_remedy, old_total)
      @prescription.reminders.destroy_all
      @prescription.schedule_reminders!
    end
    LowStockChecker.new(@prescription.remedy.reload).check!
    redirect_to @prescription, notice: "Prescription updated."
  rescue Prescription::InsufficientStock
    load_form_data
    flash.now[:alert] = "Insufficient stock on #{@prescription.remedy.display_name}."
    render :edit, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid
    load_form_data
    render :edit, status: :unprocessable_entity
  end

  def duplicate
    @prescription = Prescription.new(
      remedy_id: @prescription.remedy_id,
      family_member_id: @prescription.family_member_id,
      granules_per_dose: @prescription.granules_per_dose,
      doses_per_day: @prescription.doses_per_day,
      days: @prescription.days,
      reminders_enabled: @prescription.reminders_enabled,
      reminder_times: @prescription.reminder_times
    )
    load_form_data
    render :new
  end

  def cancel
    if @prescription.cancel_and_restore!(acting_user: current_user)
      redirect_to prescriptions_path, notice: "Prescription cancelled. Unused granules returned to inventory."
    else
      redirect_to prescriptions_path, alert: "Prescription could not be cancelled."
    end
  end

  private

  def set_prescription
    @prescription = current_family.prescriptions.includes(:remedy, :family_member, :reminders).find(params[:id])
  end

  def load_form_data
    @remedies = current_family.remedies.order(:name)
    @family_members = current_family.family_members.order(:name)
  end

  def prescription_params
    params.require(:prescription).permit(
      :remedy_id, :family_member_id, :granules_per_dose,
      :doses_per_day, :days, :reminders_enabled, reminder_times: []
    )
  end
end
