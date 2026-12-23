class User < ApplicationRecord
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable, :lockable

  belongs_to :family, optional: true
  # Nullify, not destroy: deleting an account removes the login, never what the
  # family shares. These records survive with everything below them (reminders,
  # photos, tubes still to identify) and a nil creator.
  has_many :scan_sessions, dependent: :nullify
  has_many :prescriptions, dependent: :nullify
  has_many :dose_events, dependent: :nullify
  has_many :inventory_adjustments, dependent: :nullify
  has_many :telegram_conversations, dependent: :destroy
  # Browser push subscriptions are device-specific credentials with no shared
  # family data at stake -- destroy them outright on account deletion rather
  # than nullifying (there's nothing useful to keep a subscription around for
  # once its owning user is gone).
  has_many :push_subscriptions, dependent: :destroy
  has_many :api_tokens, dependent: :destroy
  # Invites this user SENT (invited_by_id FK) -- destroying them on account
  # deletion is fine, unlike prescriptions/adjustments there's no shared
  # family data at stake here, just a pending invite.
  has_many :family_invites, foreign_key: :invited_by_id, dependent: :destroy

  # One Telegram chat maps to exactly one user; otherwise the webhook's
  # find_by(telegram_chat_id:) could resolve to the wrong family. Backed by a
  # partial unique index for race-safe enforcement. Normalize a blank chat_id to
  # NULL so allow_nil and the `WHERE telegram_chat_id IS NOT NULL` index agree
  # (an empty string would otherwise slip past allow_nil but collide in the index).
  before_validation { self.telegram_chat_id = nil if telegram_chat_id.blank? }
  validates :telegram_chat_id, uniqueness: true, allow_nil: true

  # Per-user UI language (see ApplicationController#switch_locale). Kept in
  # sync with config.i18n.available_locales (config/application.rb) --
  # anything else falls back to the "en" column default rather than being
  # persisted.
  validates :locale, inclusion: { in: %w[en it] }

  # Devise's lock also ends open sessions: whoever knows the e-mail could keep
  # its owner signed out with wrong passwords. Here it stops only password
  # checks, the ones that pass a block; a session or a "remember me" cookie
  # proves an earlier sign-in and goes on.
  def active_for_authentication? = true

  def valid_for_authentication?
    block_given? ? super : true
  end

  # For account:reset_link; Devise itself only sends the token by e-mail.
  def issue_password_reset_token! = set_reset_password_token

  def telegram_linked?
    telegram_chat_id.present?
  end

  def generate_telegram_link_token!
    update!(telegram_link_token: SecureRandom.hex(16))
    telegram_link_token
  end

  def unlink_telegram!
    transaction do
      update!(telegram_chat_id: nil, telegram_link_token: nil)
      # The conversations of POST /api/v1/ask have no chat and stay.
      telegram_conversations.where.not(chat_id: nil).destroy_all
    end
  end
end
