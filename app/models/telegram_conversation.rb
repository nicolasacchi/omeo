class TelegramConversation < ApplicationRecord
  belongs_to :user

  scope :active, -> { where("expires_at > ?", Time.current) }

  def expired?
    expires_at.present? && expires_at < Time.current
  end

  def touch_expiry!
    update!(expires_at: 10.minutes.from_now)
  end

  def update_state!(new_state)
    update!(state: (state || {}).merge(new_state), expires_at: 10.minutes.from_now)
  end

  def state_data
    state || {}
  end
end
