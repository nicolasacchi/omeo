class ScanSession < ApplicationRecord
  MAX_IMAGE_BYTES = 15.megabytes
  ACCEPTED_CONTENT_TYPES = %w[image/jpeg image/png image/webp image/heic image/heif].freeze

  belongs_to :family
  belongs_to :user
  has_many :scan_items, dependent: :destroy
  has_one_attached :image

  enum :source, { web: 0, telegram: 1 }
  enum :status, { processing: 0, pending_review: 1, confirmed: 2, cancelled: 3, failed: 4 }

  validate :acceptable_image

  scope :for_family, ->(family) { where(family: family) }

  private

  def acceptable_image
    return unless image.attached?

    unless ACCEPTED_CONTENT_TYPES.include?(image.blob.content_type)
      errors.add(:image, "must be a JPEG, PNG, WEBP, or HEIC image")
    end

    if image.blob.byte_size.to_i > MAX_IMAGE_BYTES
      errors.add(:image, "must be smaller than #{MAX_IMAGE_BYTES / 1.megabyte} MB")
    end
  end
end
