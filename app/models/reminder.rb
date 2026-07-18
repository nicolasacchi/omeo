class Reminder < ApplicationRecord
  belongs_to :prescription

  enum :channel, { telegram: 0, web_push: 1 }

  scope :due, -> { where("scheduled_at <= ? AND delivered_at IS NULL", Time.current) }
  scope :pending, -> { where(delivered_at: nil) }

  def delivered?
    delivered_at.present?
  end

  def deliver!
    update!(delivered_at: Time.current)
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

  def deliverable?
    telegram_deliverable? || push_deliverable?
  end
end
