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
end
