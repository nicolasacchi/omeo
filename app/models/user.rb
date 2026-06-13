class User < ApplicationRecord
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable

  belongs_to :family, optional: true
  has_many :scan_sessions, dependent: :destroy
  has_many :prescriptions, dependent: :destroy
  has_many :telegram_conversations, dependent: :destroy

  # One Telegram chat maps to exactly one user; otherwise the webhook's
  # find_by(telegram_chat_id:) could resolve to the wrong family. Backed by a
  # partial unique index for race-safe enforcement. Normalize a blank chat_id to
  # NULL so allow_nil and the `WHERE telegram_chat_id IS NOT NULL` index agree
  # (an empty string would otherwise slip past allow_nil but collide in the index).
  before_validation { self.telegram_chat_id = nil if telegram_chat_id.blank? }
  validates :telegram_chat_id, uniqueness: true, allow_nil: true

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
