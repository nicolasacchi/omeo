class TelegramConversation < ApplicationRecord
  DEFAULT_TTL = 30.minutes

  belongs_to :user
  belongs_to :scan_session, optional: true

  scope :active, -> { where("expires_at > ?", Time.current) }

  def expired?
    expires_at.present? && expires_at < Time.current
  end

  def touch_expiry!(ttl = DEFAULT_TTL)
    update!(expires_at: ttl.from_now)
  end

  def update_state!(new_state, ttl = DEFAULT_TTL)
    update!(state: (state || {}).merge(new_state), expires_at: ttl.from_now)
  end

  def state_data
    state || {}
  end
end
