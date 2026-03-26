class PrescriptionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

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
    @prescription.calculate_total_deducted

    unless @prescription.sufficient_stock?
      load_form_data
      flash.now[:alert] = "Insufficient stock. #{@prescription.remedy.display_name} has #{@prescription.remedy.remaining_granules} granules, but #{@prescription.total_deducted} needed."
      render :new, status: :unprocessable_entity
      return
    end

    if @prescription.save
      @prescription.deduct_from_inventory!
      @prescription.schedule_reminders!
      LowStockChecker.new(@prescription.remedy).check!
      redirect_to @prescription, notice: "Prescription created. #{@prescription.total_deducted} granules deducted."
    else
      load_form_data
      render :new, status: :unprocessable_entity
    end
  end

  def show
    @prescription = current_family.prescriptions.includes(:remedy, :family_member, :reminders).find(params[:id])
  end

  def edit
    @prescription = current_family.prescriptions.find(params[:id])
    load_form_data
  end

  def update
    @prescription = current_family.prescriptions.find(params[:id])
    old_remedy = @prescription.remedy
    old_total = @prescription.total_deducted

    @prescription.assign_attributes(prescription_params)
    new_total = @prescription.granules_per_dose * @prescription.doses_per_day * @prescription.days

    needed = if @prescription.remedy_id_changed?
               new_total
             else
               [ new_total - old_total, 0 ].max
             end

    if needed > 0 && @prescription.remedy.remaining_granules < needed
      load_form_data
      flash.now[:alert] = "Insufficient stock. #{@prescription.remedy.display_name} has #{@prescription.remedy.remaining_granules} granules, but #{needed} more needed."
      render :edit, status: :unprocessable_entity
      return
    end

    @prescription.recalculate_and_reconcile_inventory!(old_remedy, old_total)
    @prescription.reminders.destroy_all
    @prescription.schedule_reminders!
    LowStockChecker.new(@prescription.remedy).check!
    redirect_to @prescription, notice: "Prescription updated."
  rescue ActiveRecord::RecordInvalid
    load_form_data
    render :edit, status: :unprocessable_entity
  end

  def duplicate
    source = current_family.prescriptions.find(params[:id])
    @prescription = Prescription.new(
      remedy_id: source.remedy_id,
      family_member_id: source.family_member_id,
      granules_per_dose: source.granules_per_dose,
      doses_per_day: source.doses_per_day,
      days: source.days,
      reminders_enabled: source.reminders_enabled,
      reminder_times: source.reminder_times
    )
    load_form_data
    render :new
  end

  def cancel
    @prescription = current_family.prescriptions.find(params[:id])
    @prescription.cancelled!
    redirect_to prescriptions_path, notice: "Prescription cancelled."
  end

  private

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
