class Reminder < ApplicationRecord
  # Past this a dose reminder is noise: after downtime (or a Telegram link made
  # days later) the backlog must not be delivered as a burst.
  STALE_AFTER = 3.hours

  belongs_to :prescription
  # The recorded outcome outlives the reminder row: editing a prescription
  # rebuilds its reminders, and must not erase (or be blocked by) doses taken.
  has_one :dose_event, dependent: :nullify

  enum :channel, { telegram: 0, web_push: 1 }

  scope :due, -> {
    joins(:prescription).where.not(prescriptions: { status: :cancelled })
      .where(delivered_at: nil, scheduled_at: STALE_AFTER.ago..Time.current)
  }
  scope :pending, -> { where(delivered_at: nil) }

  def delivered?
    delivered_at.present?
  end

  def deliver!
    update!(delivered_at: Time.current)
  end

  # Logs this dose as taken/skipped. One outcome per reminder: answering again
  # corrects it instead of logging a second dose.
  def record_outcome!(status:, user:, source:)
    event = dose_event || build_dose_event(prescription: prescription, family: prescription.family)
    event.update!(status: status, user: user, source: source, recorded_at: Time.current)
    event
  rescue ActiveRecord::RecordNotUnique
    reload_dose_event
    retry
  end

  # Delivers the same reminder again after +period+.
  def snooze!(period)
    update!(scheduled_at: period.from_now, delivered_at: nil, delivery_attempts: 0)
  end

  # Deliverability is per-user-channel, not per-reminder: CheckRemindersJob
  # fans a due reminder out across every channel its owning user currently
  # has available (Telegram link, web push subscriptions) rather than the
  # `channel` enum picking one exclusively. `channel` is kept on the model
  # (and still set on create) but no longer gates delivery.
  def telegram_deliverable?
    prescription.user.telegram_chat_id.present?
  end

  def push_deliverable?
    # `any?` (not `exists?`) so this uses CheckRemindersJob's eager-loaded
    # push_subscriptions association when present instead of issuing a fresh
    # query per reminder -- `exists?` always hits the DB even when the
    # association is already loaded.
    WebPushConfig.configured? && prescription.user.push_subscriptions.any?
  end

  # A creator who deleted their account leaves the prescription without a user.
  def deliverable?
    prescription.user.present? && (telegram_deliverable? || push_deliverable?)
  end
end
