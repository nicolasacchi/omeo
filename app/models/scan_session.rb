class ScanSession < ApplicationRecord
  # Its items can only change, and be merged, while it is pending review; unclear
  # ones, which a confirm leaves out, also after it is confirmed.
  class NotReviewable < StandardError
    def initialize(message = "The scan is not waiting for review.") = super
  end

  IDENTIFIABLE_STATUSES = %i[pending_review confirmed].freeze
  MAX_ITEMS = 100
  MAX_IMAGE_BYTES = 15.megabytes
  ACCEPTED_CONTENT_TYPES = %w[image/jpeg image/png image/webp image/heic image/heif].freeze

  belongs_to :family
  # Nil once the person who made the scan deleted their account.
  belongs_to :user, optional: true
  has_many :scan_items, dependent: :destroy
  has_one_attached :image

  enum :source, { web: 0, telegram: 1, api: 2 }
  enum :status, { processing: 0, pending_review: 1, confirmed: 2, cancelled: 3, failed: 4 }

  # Validate the uploaded image only at creation (the web upload path). Status
  # transitions (processing -> pending_review/failed) must never be blocked by
  # re-validating the blob — otherwise a failed scan could get stuck in
  # `processing` when the rescue's `update(status: :failed)` silently no-ops.
  validate :acceptable_image, on: :create

  scope :for_family, ->(family) { where(family: family) }

  # Idempotent confirm: merge the clear items into the family inventory and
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
  #
  # Merging ADDS granules, so confirming a second photo of the same tray would
  # double the stock: `only_new: true` skips items the inventory already has.
  # Returns the merged remedies (possibly empty), or false when not claimed.
  def confirm_and_merge!(only_new: false)
    merged = nil
    transaction do
      claimed = self.class.where(id: id, status: self.class.statuses[:pending_review])
        .update_all(status: self.class.statuses[:confirmed], updated_at: Time.current) == 1
      unless claimed
        reload
        return false
      end

      # Items loaded before the claim may have been identified since.
      scan_items.reset
      items = only_new ? clear_items - known_items : clear_items
      merged = InventoryMerger.new(family, user: user).merge_scan_items(items)
      reload
    end
    merged
  end

  # The [name, potency, scale] identities a family already owns. A finished
  # remedy has no capacity left: a tube of it is as new as one never owned.
  def self.inventory_keys(family)
    family.remedies.where("total_granules > 0").pluck(:name, :potency, :scale).to_set
  end

  def clear_items = scan_items.reject(&:unclear?)
  def unclear_items = scan_items.select(&:unclear?)

  # [ item, number ] pairs. People correct a tube over Telegram by its number,
  # so it is the position by id wherever the tube is shown.
  def numbered_items = scan_items.sort_by(&:id).each.with_index(1).to_a

  # Clear items whose remedy (name + potency + scale) is already in inventory.
  def known_items(inventory = self.class.inventory_keys(family))
    clear_items.select { |item| inventory.include?(InventoryMerger.key_for(item)) }
  end

  # Unsaved items for tubes somebody else read (raw Vision::Tube readings). All
  # or nothing: raises RecordInvalid naming every bad field, "items[2].scale".
  def read_items(readings)
    if !readings.is_a?(Array) || readings.empty?
      errors.add(:items, "must be a non-empty list of tubes")
    elsif readings.size > MAX_ITEMS
      add_too_many_items_error
    else
      tubes = readings.map { |reading| Vision::Tube.new(reading) if reading.is_a?(Hash) }
      tubes.each_with_index do |tube, index|
        next errors.add(:"items[#{index}]", "must be an object") unless tube

        tube.errors.each { |field, message| errors.add(:"items[#{index}].#{field}", message) }
      end
    end
    raise ActiveRecord::RecordInvalid, self if errors.any?

    tubes.map { |tube| ScanItem.from_reading(tube.to_h, estimated_granules: tube.estimated_granules) }
  end

  # Adding items to a failed scan with a photo reopens it for review: somebody
  # else read the photo our model could not.
  def add_items!(readings)
    reopening = failed? && image.attached?
    raise NotReviewable unless pending_review? || confirmed? || reopening

    items = read_items(readings)
    transaction do
      # Matches nothing if a retry was faster, and then the scan isn't reviewable.
      self.class.failed.where(id: id).update_all(status: self.class.statuses[:pending_review]) if reopening

      while_reviewable!(or_confirmed: items.all?(&:unclear?)) do
        if scan_items.count + items.size > MAX_ITEMS
          add_too_many_items_error
          raise ActiveRecord::RecordInvalid, self
        end
        items.each { |item| item.update!(scan_session: self) }
      end
    end
  end

  # Runs a change to the items only if the scan is still pending review, or also
  # when confirmed for a change to unclear items. The update comes first because
  # it takes SQLite's write lock: a concurrent confirm either finished before
  # (and the reloaded status says so) or merges the changed items.
  def while_reviewable!(or_confirmed: false)
    statuses = or_confirmed ? IDENTIFIABLE_STATUSES : :pending_review
    transaction do
      raise NotReviewable unless self.class.where(id: id, status: statuses).update_all(updated_at: Time.current) == 1

      reload
      yield
    end
    reload
  end

  # Compare-and-swap, so a cancel can never undo a completed merge.
  def cancel_unmerged!
    self.class.where(id: id, status: [ :processing, :pending_review, :failed ])
      .update_all(status: self.class.statuses[:cancelled], updated_at: Time.current) == 1 && reload
  end

  # Claims a failed or empty scan for another run on the stored photo. The CAS
  # keeps a double click from enqueueing two vision calls.
  def restart_processing!
    return false unless retryable?

    self.class.where(id: id, status: status)
      .update_all(status: self.class.statuses[:processing], updated_at: Time.current) == 1 && reload
  end

  def retryable?
    (failed? || (pending_review? && scan_items.none?)) && photo_viewable?
  end

  # Asked before anything makes a variant of the photo, because that decodes it.
  def photo_viewable? = image.attached? && !photo_too_large?
  def photo_too_large? = image.attached? && ScanPhoto.too_large?(image.blob)

  private

  def add_too_many_items_error
    errors.add(:items, "can't be more than #{MAX_ITEMS} per scan")
  end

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
