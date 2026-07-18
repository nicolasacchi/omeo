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

  # Atomically pop a single pending-action payload (e.g. "pending_prescription",
  # "pending_adjustment") out of state so two rapid "yes" messages can't both
  # read-act-clear and double-execute the same confirmation. Uses an optimistic
  # CAS guarded on `updated_at` (SQLite gives no row locking on `lock!`), so a
  # concurrent write racing between our read and our claim loses the race and
  # gets nil back instead of re-running the pending action. The `state` column
  # is a native `json` column — pass the Hash straight through (matching
  # `update_state!`), never `.to_json` it, or the JSON type caster double-encodes
  # it into a string.
  def claim_pending!(key)
    payload = state_data[key]
    return nil if payload.blank?

    new_state = state_data.except(key)
    claimed = self.class.where(id: id, updated_at: updated_at)
      .update_all(state: new_state, updated_at: Time.current) == 1

    return nil unless claimed

    reload
    payload
  end
end
