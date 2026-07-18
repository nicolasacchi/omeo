class PrescriptionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_prescription, only: [ :show, :edit, :update, :duplicate, :cancel ]
  before_action :require_active_prescription!, only: [ :edit, :update ]

  def index
    scope = current_family.prescriptions.includes(:remedy, :family_member, :user).order(created_at: :desc)
    @pagy, @prescriptions = pagy(scope)
  end

  def new
    @prescription = Prescription.new(granules_per_dose: 3, doses_per_day: 3, days: 3)
    load_form_data
  end

  def create
    @prescription = current_family.prescriptions.build(prescription_params.except(:remedy_id, :family_member_id))
    @prescription.user = current_user
    @prescription.remedy = current_family.remedies.find(prescription_params[:remedy_id])
    @prescription.family_member = resolve_family_member(prescription_params[:family_member_id])

    @prescription.save_and_deduct!
    @prescription.schedule_reminders!
    LowStockChecker.check_after_change(@prescription.remedy)
    redirect_to @prescription, notice: t("flash.prescriptions.created", granules: @prescription.total_deducted)
  rescue Prescription::InsufficientStock
    load_form_data
    flash.now[:alert] = t("flash.prescriptions.insufficient_stock_create",
      remedy: @prescription.remedy.display_name,
      available: @prescription.remedy.remaining_granules,
      needed: @prescription.total_deducted)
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

    @prescription.assign_attributes(prescription_params.except(:remedy_id, :family_member_id))
    @prescription.remedy = current_family.remedies.find(prescription_params[:remedy_id])
    @prescription.family_member = resolve_family_member(prescription_params[:family_member_id])

    Prescription.transaction do
      @prescription.recalculate_and_reconcile_inventory!(old_remedy, old_total)
      @prescription.reminders.destroy_all
      @prescription.schedule_reminders!
    end
    LowStockChecker.check_after_change(@prescription.remedy)
    redirect_to @prescription, notice: t("flash.prescriptions.updated")
  rescue Prescription::NotActive
    # Cancelled/completed concurrently between the before_action and the lock.
    redirect_to @prescription, alert: t("flash.prescriptions.not_active")
  rescue Prescription::InsufficientStock
    load_form_data
    flash.now[:alert] = t("flash.prescriptions.insufficient_stock_update", remedy: @prescription.remedy.display_name)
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
      redirect_to prescriptions_path, notice: t("flash.prescriptions.cancelled")
    else
      redirect_to prescriptions_path, alert: t("flash.prescriptions.cancel_failed")
    end
  end

  private

  def set_prescription
    @prescription = current_family.prescriptions.includes(:remedy, :family_member, :reminders).find(params[:id])
  end

  # Editing a non-active (cancelled/completed) prescription would re-run the
  # inventory reconciliation and double-count stock. The UI already hides Edit;
  # this enforces it server-side for stale tabs, double-submits, and API clients.
  def require_active_prescription!
    return if @prescription.active?
    redirect_to @prescription, alert: t("flash.prescriptions.not_active")
  end

  # Resolve a family_member id through the current family so a foreign id raises
  # RecordNotFound (404) rather than silently attaching another family's member.
  def resolve_family_member(id)
    id.present? ? current_family.family_members.find(id) : nil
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
