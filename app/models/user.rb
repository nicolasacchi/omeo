class User < ApplicationRecord
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable, :lockable

  belongs_to :family, optional: true
  has_many :scan_sessions, dependent: :destroy
  # Nullify, not destroy: a self-delete must never cascade into OTHER family
  # members' prescriptions/reminders or the inventory-adjustment audit trail.
  # user_id is nullable on both tables specifically so the record (and its
  # dependents, e.g. Prescription's reminders) survive with a nil creator.
  has_many :prescriptions, dependent: :nullify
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

  def telegram_linked?
    telegram_chat_id.present?
  end

  def generate_telegram_link_token!
    update!(telegram_link_token: SecureRandom.hex(16))
    telegram_link_token
  end

  def clear_telegram_link_token!
    update!(telegram_link_token: nil) if telegram_link_token.present?
  end
end
