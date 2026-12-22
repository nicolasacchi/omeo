class Prescription < ApplicationRecord
  class InsufficientStock < StandardError; end
  # Raised when a reconcile/edit hits a prescription that was cancelled/completed
  # concurrently (distinct from a genuine stock shortfall so the UI can say so).
  class NotActive < StandardError; end

  # A dose taken a little ahead of time still answers its reminder.
  EARLY_DOSE_WINDOW = 1.hour

  belongs_to :family
  belongs_to :remedy
  belongs_to :family_member, optional: true
  # Nil once the creator deleted their account; the course can still be
  # edited, cancelled and completed.
  belongs_to :user, optional: true

  has_many :reminders, dependent: :destroy
  has_many :dose_events, dependent: :destroy

  enum :status, { active: 0, completed: 1, cancelled: 2 }

  validates :granules_per_dose, numericality: { greater_than: 0 }
  validates :doses_per_day, numericality: { greater_than: 0 }
  validates :days, numericality: { greater_than: 0 }

  # Tenant integrity: a prescription must reference a remedy (and member, when
  # set) from its own family. Defense-in-depth behind the controller scoping —
  # also covers the Telegram AI router and any future caller.
  validate :remedy_belongs_to_family
  validate :family_member_belongs_to_family

  before_create :calculate_total_deducted
  before_create :set_started_at

  scope :for_family, ->(family) { where(family: family) }

  # Active courses whose prescribed length has elapsed (started_at + days is
  # in the past) and so are due to flip to :completed. The cutoff is
  # per-record (days varies per prescription), so it's computed in Ruby
  # against a small, already-narrowed SQL result rather than as a SQL
  # date/interval expression -- SQLite has no Postgres-style INTERVAL
  # arithmetic, and hand-rolled date-function SQL for a per-row offset is a
  # portability/maintenance trap for little gain at this scale.
  scope :due_for_completion, -> {
    active.where.not(started_at: nil).select { |p| p.started_at + p.days.days < Time.current }
  }

  # Sensible waking-hours times ("HH:MM") for someone who wants reminders but
  # named no time: one per daily dose.
  def self.default_reminder_times(doses_per_day)
    case doses_per_day
    when 1 then %w[08:00]
    when 2 then %w[08:00 20:00]
    when 3 then %w[08:00 14:00 20:00]
    else
      first, last = 8 * 60, 22 * 60
      Array.new(doses_per_day) do |i|
        format("%02d:%02d", *(first + (last - first) * i / (doses_per_day - 1)).divmod(60))
      end
    end
  end

  # Prescribes the same course to every given member (or to nobody in
  # particular), all or nothing: stock and reminders are booked for everyone or
  # for no one. Raises InsufficientStock or ActiveRecord::RecordInvalid.
  def self.prescribe!(family:, user:, remedy:, members: [], **attributes)
    prescriptions = transaction do
      (members.presence || [ nil ]).map do |member|
        new(family: family, user: user, remedy: remedy, family_member: member, **attributes).tap do |rx|
          rx.validate!
          rx.save_and_deduct!
          rx.schedule_reminders!
        end
      end
    end
    LowStockChecker.check_after_change(remedy)
    prescriptions
  end

  # Applies edited attributes, moving stock between the old and the new plan
  # and rebuilding the reminders; answered ones stay with their dose. Raises
  # NotActive, InsufficientStock or ActiveRecord::RecordInvalid.
  def revise!(attributes)
    Prescription.transaction do
      # Re-read inside the transaction: a concurrent edit may have moved the
      # stock this one is about to reconcile against.
      lock!
      old_remedy = remedy
      old_total = total_deducted
      assign_attributes(attributes)

      validate!
      recalculate_and_reconcile_inventory!(old_remedy, old_total)
      reminders.where.missing(:dose_event).destroy_all
      schedule_reminders!
    end
    LowStockChecker.check_after_change(remedy)
  end

  def calculate_total_deducted
    self.total_deducted = granules_per_dose * doses_per_day * days
  end

  def sufficient_stock?
    calculate_total_deducted
    remedy.remaining_granules >= total_deducted
  end

  # Atomic create-and-deduct: wrap the stock check + save + deduction in one
  # transaction, re-reading the remedy after lock!. On Postgres/MySQL lock!
  # takes a SELECT ... FOR UPDATE row lock; on SQLite (current deployment) it is
  # the surrounding transaction's BEGIN IMMEDIATE write lock that serializes
  # writers. Either way concurrent requests cannot pass the stock check
  # independently and over-deduct.
  def save_and_deduct!
    raise ArgumentError, "already persisted" unless new_record?
    calculate_total_deducted

    Prescription.transaction do
      remedy.lock!
      if remedy.remaining_granules < total_deducted
        raise InsufficientStock, "have #{remedy.remaining_granules}, need #{total_deducted}"
      end
      save!
      remedy.update!(remaining_granules: remedy.remaining_granules - total_deducted)
    end
    self
  end

  def deduct_from_inventory!
    remedy.with_lock do
      remedy.update!(remaining_granules: remedy.remaining_granules - total_deducted)
    end
  end

  def schedule_reminders!
    return unless reminders_enabled? && reminder_times.present?

    start = started_at || Time.current
    # A dose taken early leaves an answered reminder that is still to come.
    existing = reminders.pluck(:scheduled_at)
    days.times do |day_offset|
      reminder_times.each do |time_str|
        hour, minute = time_str.split(":").map(&:to_i)
        scheduled = (start + day_offset.days).change(hour: hour, min: minute)
        next if scheduled <= Time.current || existing.include?(scheduled)
        reminders.create!(scheduled_at: scheduled, channel: :telegram)
      end
    end
  end

  def recalculate_and_reconcile_inventory!(old_remedy, old_total)
    Prescription.transaction do
      # Defense-in-depth behind the controller's active? guard: never reconcile a
      # cancelled/completed prescription (would double-count stock with no
      # restore path). Re-read the COMMITTED status under a row lock — a plain
      # active?/in-memory read is stale (a concurrent cancel could have committed
      # after the controller's before_action), and lock!/reload would discard the
      # caller's unsaved attribute changes. Load a separate locked copy and check
      # its status, leaving `self`'s pending changes intact.
      locked = self.class.lock.find_by(id: id)
      raise NotActive, "prescription is not active" unless locked&.active?

      self.total_deducted = granules_per_dose * doses_per_day * days

      if remedy_id == old_remedy.id
        remedy.lock!
        delta = total_deducted - old_total
        if delta > 0 && remedy.remaining_granules < delta
          raise InsufficientStock, "have #{remedy.remaining_granules}, need #{delta} more"
        end
        save!
        # delta < 0 returns granules; cap at tube capacity so remaining can
        # never exceed total_granules (mirrors cancel_and_restore!).
        remedy.update!(remaining_granules: [ remedy.remaining_granules - delta, remedy.total_granules ].min)
      else
        # Lock in consistent id order to avoid deadlocks.
        ordered = [ old_remedy, remedy ].sort_by(&:id)
        ordered.each(&:lock!)
        if remedy.remaining_granules < total_deducted
          raise InsufficientStock, "have #{remedy.remaining_granules}, need #{total_deducted}"
        end
        save!
        # Credit the full prior deduction back to the old remedy, capped at its capacity.
        old_remedy.update!(remaining_granules: [ old_remedy.remaining_granules + old_total, old_remedy.total_granules ].min)
        remedy.update!(remaining_granules: remedy.remaining_granules - total_deducted)
      end
    end
    self
  end

  def protocol_summary
    "#{granules_per_dose}g x #{doses_per_day}/day x #{days}d = #{total_deducted}g"
  end

  # i18n-routed status label for views (the raw enum value bypassed translation).
  def status_label
    I18n.t("prescriptions.statuses.#{status}")
  end

  # Cancels an active prescription and credits any not-yet-consumed granules
  # back to the remedy, recording an audit entry.
  def cancel_and_restore!(acting_user: user)
    return false unless active?

    Prescription.transaction do
      # Lock and re-read status inside the transaction so two concurrent cancels
      # (or a cancel racing an edit) can't both pass the guard and credit the
      # unused granules twice. The loser sees :cancelled and bails.
      lock!
      next false unless active?

      unused = unused_granules_estimate
      update!(status: :cancelled)
      next true if unused <= 0

      remedy.lock!
      remaining_before = remedy.remaining_granules
      new_remaining = [ remaining_before + unused, remedy.total_granules ].min

      remedy.inventory_adjustments.create!(
        family: family,
        user: acting_user,
        adjustment_type: :prescription_cancelled,
        previous_granules: remaining_before,
        new_granules: new_remaining,
        delta: new_remaining - remaining_before,
        reason: "Cancelled prescription ##{id}"
      )
      remedy.update!(remaining_granules: new_remaining)
      true
    end
  end

  # Flips a course to :completed once its prescribed length has run out.
  # Unlike cancel_and_restore!, the course ran its full course as prescribed
  # -- every deducted granule was consumed as intended -- so this is purely a
  # status transition: it must NOT restore/adjust remedy stock and must NOT
  # touch reminders (already delivered, or simply never scheduled past the
  # course end). Used by CompletePrescriptionsJob.
  def complete_course!
    update!(status: :completed)
  end

  def unused_granules_estimate
    return 0 unless started_at && days.to_i > 0
    elapsed_days = ((Time.current - started_at) / 1.day).floor.clamp(0, days)
    remaining_days = days - elapsed_days
    [ granules_per_dose.to_i * doses_per_day.to_i * remaining_days, total_deducted.to_i ].min
  end

  # Logs a dose reported without pointing at a reminder ("I took the arnica").
  # It answers today's latest open reminder when there is one, so pressing that
  # reminder's button afterwards does not count the same dose twice.
  def log_dose!(status:, user:, source:)
    reminder = reminders.where.missing(:dose_event)
      .where(scheduled_at: Time.current.beginning_of_day..EARLY_DOSE_WINDOW.from_now)
      .order(scheduled_at: :desc).first
    return reminder.record_outcome!(status: status, user: user, source: source) if reminder

    dose_events.create!(family: family, user: user, status: status, source: source, recorded_at: Time.current)
  end

  # --- Dose adherence tracking ---

  # How many doses the full course calls for -- the denominator for every
  # adherence/progress figure below.
  def total_scheduled_doses
    doses_per_day.to_i * days.to_i
  end

  def doses_recorded
    dose_events.count
  end

  def doses_taken
    dose_events.taken.count
  end

  def doses_skipped
    dose_events.skipped.count
  end

  # Taken doses as a percentage of the scheduled course length, rounded to
  # the nearest whole percent. Guards the zero-scheduled edge case (an
  # unsaved/degenerate Prescription) so callers never hit a ZeroDivisionError.
  # Lists pass the +taken+ count they already have.
  def adherence_percent(taken = nil)
    scheduled = total_scheduled_doses
    return 0 if scheduled.zero?
    (((taken || doses_taken).to_f / scheduled) * 100).round
  end

  # Where the course SHOULD be right now on its prescribed schedule (1-based
  # ordinal among total_scheduled_doses), derived purely from elapsed time
  # since started_at and doses_per_day -- independent of how many DoseEvents
  # have actually been logged. Used to show "expected" progress alongside the
  # actual taken/skipped tally. Clamped so a course that has fully elapsed (or
  # a not-yet-started/degenerate record) never reports past the last dose.
  def current_dose_position
    scheduled = total_scheduled_doses
    return 0 if scheduled.zero? || started_at.nil?

    elapsed_doses = ((Time.current - started_at) / 1.day * doses_per_day.to_i).floor
    (elapsed_doses + 1).clamp(1, scheduled)
  end

  private

  def remedy_belongs_to_family
    return if remedy.nil? || family_id.nil?
    errors.add(:remedy, "must belong to your family") if remedy.family_id != family_id
  end

  def family_member_belongs_to_family
    return if family_member.nil? || family_id.nil?
    errors.add(:family_member, "must belong to your family") if family_member.family_id != family_id
  end

  def set_started_at
    self.started_at ||= Time.current
  end
end
