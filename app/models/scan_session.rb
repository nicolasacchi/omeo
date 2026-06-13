class ScanSession < ApplicationRecord
  MAX_IMAGE_BYTES = 15.megabytes
  ACCEPTED_CONTENT_TYPES = %w[image/jpeg image/png image/webp image/heic image/heif].freeze

  belongs_to :family
  belongs_to :user
  has_many :scan_items, dependent: :destroy
  has_one_attached :image

  enum :source, { web: 0, telegram: 1 }
  enum :status, { processing: 0, pending_review: 1, confirmed: 2, cancelled: 3, failed: 4 }

  # Validate the uploaded image only at creation (the web upload path). Status
  # transitions (processing -> pending_review/failed) must never be blocked by
  # re-validating the blob — otherwise a failed scan could get stuck in
  # `processing` when the rescue's `update(status: :failed)` silently no-ops.
  validate :acceptable_image, on: :create

  scope :for_family, ->(family) { where(family: family) }

  # Idempotent confirm: merge the reviewed items into the family inventory and
  # flip status, atomically. Re-entry (double-click, retried request, stale
  # callback) finds a non-pending_review status and no-ops, so inventory is
  # never double-counted. Single source of truth for all three callers (web
  # controller, AI router, conversation handler).
  def confirm_and_merge!
    return false unless pending_review?

    transaction do
      InventoryMerger.new(family).merge_scan_items(scan_items)
      confirmed!
    end
    true
  end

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
