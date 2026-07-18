class PrescriptionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_prescription, only: [ :show, :edit, :update, :duplicate, :cancel ]
  before_action :require_active_prescription!, only: [ :edit, :update ]

  def index
    scope = current_family.prescriptions.includes(:remedy, :family_member, :user).order(created_at: :desc)

    respond_to do |format|
      format.html { @pagy, @prescriptions = pagy(scope) }
      # Full prescription history, not paginated -- an export is expected to
      # contain everything, not just the current page.
      format.csv do
        send_data prescriptions_csv(scope),
          filename: "remedium-prescriptions-#{Time.current.strftime('%Y-%m-%d')}.csv",
          type: "text/csv; charset=utf-8"
      end
    end
  end

  def new
    @prescription = Prescription.new(granules_per_dose: 3, doses_per_day: 3, days: 3)
    load_form_data
  end

  # Mirrors Telegram::AiRouter#dispatch_create_prescription /
  # #dispatch_confirm_prescription: 0 members -> one family-less prescription
  # (unchanged legacy path); >1 members -> one Prescription per member, all
  # created atomically. The upfront `remaining_granules < total_needed` check
  # is a fast-fail UX nicety (matches the bot's pre-confirm check); the real
  # correctness guarantee is each member's save_and_deduct! re-locking and
  # re-reading the remedy inside the shared transaction, so a concurrent
  # drain between the pre-check and the loop still can't over-deduct -- the
  # whole batch rolls back together.
  def create
    remedy = current_family.remedies.find(prescription_params[:remedy_id])
    members = resolve_family_members(prescription_params[:family_member_ids])
    attrs = prescription_params.except(:remedy_id, :family_member_ids)

    @prescription = build_prescription(attrs, remedy, members.first)
    @prescription.calculate_total_deducted
    per_person = @prescription.total_deducted
    total_needed = per_person * [ members.size, 1 ].max

    if members.size > 1
      if remedy.remaining_granules < total_needed
        raise Prescription::InsufficientStock, "have #{remedy.remaining_granules}, need #{total_needed}"
      end

      created = []
      Prescription.transaction do
        members.each do |member|
          rx = build_prescription(attrs, remedy, member)
          rx.save_and_deduct!
          created << rx
        end
      end
      created.each(&:schedule_reminders!)
      LowStockChecker.check_after_change(remedy)
      redirect_to prescriptions_path, notice: t("flash.prescriptions.created", granules: total_needed)
    else
      @prescription.save_and_deduct!
      @prescription.schedule_reminders!
      LowStockChecker.check_after_change(@prescription.remedy)
      redirect_to @prescription, notice: t("flash.prescriptions.created", granules: @prescription.total_deducted)
    end
  rescue Prescription::InsufficientStock
    load_form_data
    flash.now[:alert] = t("flash.prescriptions.insufficient_stock_create",
      remedy: remedy.display_name,
      available: remedy.remaining_granules,
      needed: total_needed)
    render :new, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    load_form_data
    @prescription = e.record if e.record
    render :new, status: :unprocessable_entity
  end

  # ?print=1 flags a print-friendly render of the same page (see
  # app/views/prescriptions/show.html.erb): a couple of on-screen-only action
  # rows are hidden via Tailwind's `print:hidden`, and a hint nudges the user
  # toward the browser's native Print/Save-as-PDF. No separate template or JS
  # is needed, and no CSP-restricted inline script is invoked.
  def show
    @print_mode = params[:print].present?
  end

  def edit
    load_form_data
  end

  def update
    old_remedy = @prescription.remedy
    old_total = @prescription.total_deducted

    @prescription.assign_attributes(prescription_params.except(:remedy_id, :family_member_ids))
    @prescription.remedy = current_family.remedies.find(prescription_params[:remedy_id])
    # A Prescription has exactly one family_member; if the (shared) multi-select
    # form yields more than one id during an edit, only the first is honored.
    @prescription.family_member = resolve_family_members(prescription_params[:family_member_ids]).first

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

  # Resolve family_member ids through the current family so a foreign id raises
  # RecordNotFound (404) rather than silently attaching another family's member.
  # Blank ids (e.g. the empty-string entry a multiple <select> submits when
  # nothing is picked) are dropped; an empty/absent list resolves to [].
  def resolve_family_members(raw_ids)
    ids = Array(raw_ids).reject(&:blank?).map(&:to_i).uniq
    return [] if ids.empty?
    current_family.family_members.find(ids)
  end

  def build_prescription(attrs, remedy, member)
    rx = current_family.prescriptions.build(attrs)
    rx.user = current_user
    rx.remedy = remedy
    rx.family_member = member
    rx
  end

  def load_form_data
    @remedies = current_family.remedies.order(:name)
    @family_members = current_family.family_members.order(:name)
  end

  def prescription_params
    params.require(:prescription).permit(
      :remedy_id, :granules_per_dose,
      :doses_per_day, :days, :reminders_enabled, reminder_times: [], family_member_ids: []
    )
  end

  # --- CSV export (full history; no pagination) ---
  #
  # Built by hand rather than via Ruby's "csv" stdlib: as of Ruby 3.4, "csv"
  # is a bundled (not default) gem and isn't declared in this app's Gemfile,
  # so `require "csv"` raises LoadError under Bundler. This is a minimal
  # RFC4180-style writer (quote fields containing a comma/quote/newline,
  # double embedded quotes) -- sufficient for the plain scalar columns here.
  def prescriptions_csv(scope)
    rows = +csv_row(prescriptions_csv_headers)
    scope.each { |rx| rows << csv_row(prescriptions_csv_fields(rx)) }
    rows
  end

  def prescriptions_csv_headers
    %w[created_at remedy member protocol total_deducted status started_at created_by].map do |key|
      t("export.prescriptions.headers.#{key}")
    end
  end

  def prescriptions_csv_fields(rx)
    [
      rx.created_at&.strftime("%Y-%m-%d %H:%M"),
      rx.remedy.display_name,
      rx.family_member&.name,
      rx.protocol_summary,
      rx.total_deducted,
      rx.status_label,
      rx.started_at&.strftime("%Y-%m-%d"),
      rx.user&.email || t("account.deleted_user_label")
    ]
  end

  def csv_row(fields)
    fields.map { |field| csv_escape(field) }.join(",") + "\n"
  end

  def csv_escape(field)
    value = field.to_s
    value.match?(/[",\n\r]/) ? %("#{value.gsub('"', '""')}") : value
  end
end
