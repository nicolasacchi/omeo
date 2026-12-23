class Reminder < ApplicationRecord
  # Past this a dose reminder is noise: after downtime (or a Telegram link made
  # days later) the backlog must not be delivered as a burst.
  STALE_AFTER = 3.hours

  belongs_to :prescription
  # The recorded outcome outlives the reminder row: removing a reminder must
  # not erase (or be blocked by) the dose taken.
  has_one :dose_event, dependent: :nullify

  enum :channel, { telegram: 0, web_push: 1 }

  scope :due, -> {
    joins(:prescription).where.not(prescriptions: { status: :cancelled })
      .where(delivered_at: nil, scheduled_at: STALE_AFTER.ago..Time.current)
  }
  # Lately nobody was told about these doses, and nobody has recorded them. The
  # first minutes don't count: the job runs once a minute.
  scope :undelivered, -> {
    joins(:prescription).where.missing(:dose_event)
      .where.not(prescriptions: { status: :cancelled })
      .where(delivered_at: nil, scheduled_at: 24.hours.ago..5.minutes.ago)
  }

  # The ways a reminder can reach +user+ right now. Nil is the creator who
  # deleted their account. The `channel` column plays no part in this.
  def self.channels_for(user)
    channels = []
    return channels unless user

    channels << "telegram" if user.telegram_linked?
    # `any?` (not `exists?`) uses the push_subscriptions CheckRemindersJob preloads.
    channels << "web_push" if WebPushConfig.configured? && user.push_subscriptions.any?
    channels
  end

  def delivered?
    delivered_at.present?
  end

  # The time in the plan this reminder stands for, wherever snoozing moved it.
  def planned_at
    snoozed_from || scheduled_at
  end

  def snoozed?
    snoozed_from.present? && !delivered?
  end

  # After failed sends the next one waits 1, 3, 7, 15... minutes from the
  # scheduled time, until STALE_AFTER ends it.
  def retry_later?
    (scheduled_at + (2**delivery_attempts - 1).minutes).future?
  end

  # Logs this dose as taken/skipped. One outcome per reminder: answering again
  # corrects it, at its original time, instead of logging a second dose.
  def record_outcome!(status:, user:, source:)
    event = dose_event || build_dose_event(prescription: prescription, family: prescription.family)
    event.update!(status: status, user: user, source: source)
    event
  rescue ActiveRecord::RecordNotUnique
    reload_dose_event
    retry
  end

  # Delivers the reminder +period+ later: than now, or than its own time when
  # that is still to come.
  def snooze!(period)
    update!(
      scheduled_at: [ scheduled_at, Time.current ].max + period,
      snoozed_from: planned_at,
      delivered_at: nil, delivery_attempts: 0
    )
  end
end
