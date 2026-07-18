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
  # flip status, atomically. Two concurrent confirms (e.g. web + Telegram
  # racing on separate Ruby objects) must not both merge and double-count
  # granules, so the pending_review -> confirmed transition is claimed via a
  # compare-and-swap `update_all` *inside* the transaction (SQLite gives no row
  # locking on `lock!`/SELECT FOR UPDATE, so an in-memory `pending_review?`
  # check before the transaction is a TOCTOU race). Only the caller whose CAS
  # affects exactly one row proceeds to merge; the loser reloads and returns
  # false without touching inventory. If the merge itself raises, the
  # transaction rolls back and the CAS claim is undone with it, leaving the
  # session back in pending_review for a retry.
  def confirm_and_merge!
    transaction do
      claimed = self.class.where(id: id, status: self.class.statuses[:pending_review])
        .update_all(status: self.class.statuses[:confirmed], updated_at: Time.current) == 1
      unless claimed
        reload
        return false
      end

      InventoryMerger.new(family).merge_scan_items(scan_items)
      reload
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
