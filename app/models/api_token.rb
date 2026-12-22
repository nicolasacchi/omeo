# Bearer credential for an external agent or the `remedium` CLI. It acts as its
# user, inside that user's family. Only a digest is stored: the token itself is
# readable once, on the instance returned by .issue!.
class ApiToken < ApplicationRecord
  PREFIX = "rmd_"
  # last_used_at is informational: don't pay a disk write on every request.
  USAGE_PRECISION = 5.minutes

  belongs_to :user

  enum :access, { read: 0, write: 1 }, suffix: true

  validates :name, presence: true, length: { maximum: 60 }

  attr_reader :plaintext

  def self.issue!(user:, name:, access: :read)
    new(user: user, name: name, access: access).tap(&:generate!)
  end

  def self.authenticate(plaintext)
    return unless plaintext.to_s.start_with?(PREFIX)

    find_by(token_digest: digest(plaintext))
  end

  # The token carries 256 random bits, so a plain fast hash is enough.
  def self.digest(plaintext)
    Digest::SHA256.hexdigest(plaintext)
  end

  def generate!
    @plaintext = "#{PREFIX}#{SecureRandom.urlsafe_base64(32)}"
    self.token_digest = self.class.digest(@plaintext)
    save!
  end

  def touch_usage!
    return if last_used_at&.after?(USAGE_PRECISION.ago)

    update_columns(last_used_at: Time.current)
  end
end
