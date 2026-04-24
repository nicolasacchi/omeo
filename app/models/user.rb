class User < ApplicationRecord
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable

  belongs_to :family, optional: true
  has_many :scan_sessions, dependent: :destroy
  has_many :prescriptions, dependent: :destroy
  has_many :telegram_conversations, dependent: :destroy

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
