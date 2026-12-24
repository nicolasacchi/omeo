class Prescription < ApplicationRecord
  include RecordedVia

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

  # Applies edited attributes to the rest of the course and rebuilds the
  # reminders. What is already used stays used: only the granules still to be
  # taken are booked anew, and they go back to the remedy they came from. So
  # stock plus booked granules is what the tubes hold, before and after. Raises
  # NotActive, InsufficientStock or ActiveRecord::RecordInvalid.
  def revise!(attributes)
    Prescription.transaction do
      # Re-read inside the transaction: a concurrent edit may have moved the
      # stock this one is about to reconcile against.
      lock!
      raise NotActive, "prescription is not active" unless active?

      old_remedy, booked = remedy, unused_granules_estimate
      # More doses than the course had can be on record.
      used = [ used_granules, granules_recorded ].max
      days_gone = elapsed_days
      assign_attributes(attributes)

      validate!
      if days < days_gone
        errors.add(:days, :already_used, minimum: days_gone, count: used)
        raise ActiveRecord::RecordInvalid, self
      end
      rebook!(old_remedy, booked: booked, used: used)
      rebuild_reminders!
    end
    LowStockChecker.check_after_change(remedy)
  end

  def calculate_total_deducted
    self.total_deducted = granules_per_dose * doses_per_day * days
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

  # The course runs for whole days from its start, not for calendar days: the
  # times already past on the first day come due on the extra last one, so there
  # are as many reminders as doses deducted.
  def schedule_reminders!
    return unless reminders_enabled? && reminder_times.present?

    ends_at = started_at + days.days
    planned = reminders.map(&:planned_at)
    (0..days).each do |day_offset|
      day = started_at + day_offset.days
      slots = reminder_times.sort.map do |time|
        hour, minute = time.split(":").map(&:to_i)
        day.change(hour: hour, min: minute)
      end
      slots.select! { |slot| slot > started_at && slot <= ends_at }

      existing = planned.select { |time| time.to_date == day.to_date }
      added = slots - existing
      # A dose answered at a time the plan no longer has stands for the nearest
      # new one of that day: moving 08:00 to 09:00 must not ask for it again.
      (existing - slots).each { |time| added.delete(added.min_by { |slot| (slot - time).abs }) }
      added.each do |slot|
        reminders.create!(scheduled_at: slot, channel: :telegram) if slot.future?
      end
    end
  end

  # "3 granules, 2 times a day for 5 days (30 in all)". The bot passes its user's
  # locale, which is not the ambient one.
  def protocol_summary(locale: I18n.locale)
    I18n.t("prescriptions.protocol.summary", locale: locale, total: total_deducted,
      granules: I18n.t("prescriptions.protocol.granules", locale: locale, count: granules_per_dose),
      times: I18n.t("prescriptions.protocol.times", locale: locale, count: doses_per_day),
      days: I18n.t("prescriptions.protocol.days", locale: locale, count: days))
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
      remedy.lock!
      remaining_before = remedy.remaining_granules
      new_remaining = [ remaining_before + unused, remedy.total_granules ].min
      update!(status: :cancelled, returned_granules: new_remaining - remaining_before)
      next true if returned_granules.zero?

      remedy.inventory_adjustments.create!(
        family: family,
        user: acting_user,
        adjustment_type: :prescription_cancelled,
        previous_granules: remaining_before,
        new_granules: new_remaining,
        delta: returned_granules,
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

  # Granules of an active course still in the tube. Every whole day gone by
  # counts as taken in full, since doses are not always recorded; of the current
  # day only the doses recorded as taken do. Lists preload :dose_events.
  def unused_granules_estimate
    return 0 unless active? && started_at

    [ granules_to_come, total_deducted - granules_recorded ].min.clamp(0..)
  end

  # What the course took out of the stock for good, so far.
  def used_granules
    total_deducted - (cancelled? ? returned_granules : unused_granules_estimate)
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

  private

  # Whole days of the course gone by.
  def elapsed_days
    ((Time.current - started_at) / 1.day).floor.clamp(0, days)
  end

  # What the plan still asks for, without today's doses recorded as taken. A late
  # answer belongs to the time it was planned for, not to when it was given.
  def granules_to_come
    current_day = started_at + (elapsed_days * 24).hours
    taken_today = dose_events.count { |dose| dose.taken? && (dose.reminder&.planned_at || dose.recorded_at) >= current_day }
    doses = (days - elapsed_days) * doses_per_day - taken_today
    doses.clamp(0..) * granules_per_dose
  end

  def granules_recorded
    dose_events.select(&:taken?).sum(&:granules)
  end

  # Books the edited plan, given what the old one had +used+ and still +booked+
  # on +old_remedy+. The total is no longer dose x frequency x days when the plan
  # changed on the way. Stock is capped at the capacity, as in cancel_and_restore!.
  def rebook!(old_remedy, booked:, used:)
    needed = granules_to_come
    self.total_deducted = used + needed

    if remedy_id == old_remedy.id
      needed -= booked
    else
      old_remedy.lock!
      old_remedy.update!(remaining_granules: [ old_remedy.remaining_granules + booked, old_remedy.total_granules ].min)
    end

    remedy.lock!
    if remedy.remaining_granules < needed
      raise InsufficientStock, "have #{remedy.remaining_granules}, need #{needed}"
    end
    save!
    remedy.update!(remaining_granules: [ remedy.remaining_granules - needed, remedy.total_granules ].min)
  end

  # Answered reminders stay with their dose. So do those someone is about to
  # answer, unless their time left the plan: its new time asks for the dose.
  def rebuild_reminders!
    reminders.where.missing(:dose_event).each { |reminder| reminder.destroy! unless in_use?(reminder) }
    schedule_reminders!
  end

  # Delivered today, with its buttons waiting in a chat, or snoozed.
  def in_use?(reminder)
    delivered_today = reminder.delivered_at&.today?
    return delivered_today unless reminders_enabled?

    (delivered_today || reminder.snoozed?) && reminder_times&.include?(reminder.planned_at.strftime("%H:%M"))
  end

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
