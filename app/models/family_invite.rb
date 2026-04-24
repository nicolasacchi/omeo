class FamilyInvite < ApplicationRecord
  TOKEN_BYTES = 32
  DEFAULT_TTL = 7.days

  belongs_to :family
  belongs_to :invited_by, class_name: "User"

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token, presence: true, uniqueness: true

  before_validation :generate_token, on: :create
  before_validation :set_expiry, on: :create
  before_validation :normalize_email

  scope :pending, -> { where("expires_at > ?", Time.current) }

  def expired?
    expires_at < Time.current
  end

  def matches_email?(other_email)
    return false if other_email.blank? || email.blank?
    ActiveSupport::SecurityUtils.secure_compare(email.downcase.strip, other_email.downcase.strip)
  end

  private

  def generate_token
    self.token ||= SecureRandom.urlsafe_base64(TOKEN_BYTES)
  end

  def set_expiry
    self.expires_at ||= DEFAULT_TTL.from_now
  end

  def normalize_email
    self.email = email.to_s.downcase.strip if email.present?
  end
end
