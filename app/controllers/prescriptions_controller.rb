class PrescriptionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def index
    @prescriptions = current_family.prescriptions.includes(:remedy, :family_member, :user).order(created_at: :desc)
  end

  def new
    @prescription = Prescription.new(granules_per_dose: 3, doses_per_day: 3, days: 3)
    @remedies = current_family.remedies.order(:name)
    @family_members = current_family.family_members.order(:name)
  end

  def create
    @prescription = current_family.prescriptions.build(prescription_params)
    @prescription.user = current_user
    @prescription.calculate_total_deducted

    unless @prescription.sufficient_stock?
      @remedies = current_family.remedies.order(:name)
      @family_members = current_family.family_members.order(:name)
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
      @remedies = current_family.remedies.order(:name)
      @family_members = current_family.family_members.order(:name)
      render :new, status: :unprocessable_entity
    end
  end

  def show
    @prescription = current_family.prescriptions.includes(:remedy, :family_member, :reminders).find(params[:id])
  end

  def cancel
    @prescription = current_family.prescriptions.find(params[:id])
    @prescription.cancelled!
    redirect_to prescriptions_path, notice: "Prescription cancelled."
  end

  private

  def prescription_params
    params.require(:prescription).permit(
      :remedy_id, :family_member_id, :granules_per_dose,
      :doses_per_day, :days, :reminders_enabled, reminder_times: []
    )
  end
end
