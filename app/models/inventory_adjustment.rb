class InventoryAdjustment < ApplicationRecord
  include RecordedVia

  belongs_to :family
  belongs_to :remedy
  # Nil once the author deleted their account, also for what their scan adds later.
  belongs_to :user, optional: true

  enum :adjustment_type, {
    spillage: 0, lost_tube: 1, recount: 2, damage: 3, other: 4, prescription_cancelled: 5, restock: 6, finished: 7
  }

  # The types a person can pick; the rest are written by the app itself.
  MANUAL_TYPES = %w[spillage lost_tube recount damage other].freeze

  validates :previous_granules, :new_granules, presence: true
  validates :new_granules, numericality: { greater_than_or_equal_to: 0 }
  validates :adjustment_type, presence: true
  validate :new_granules_within_capacity

  before_validation :calculate_delta

  scope :for_family, ->(family) { where(family: family) }
  scope :recent, -> { order(created_at: :desc).limit(10) }

  def type_label
    I18n.t("inventory_adjustments.types.#{adjustment_type}")
  end

  # Delta formatted with an explicit leading "+" for non-negative values, so the
  # sign reads naturally at every display site (was re-derived in 3+ places).
  def signed_delta
    delta >= 0 ? "+#{delta}" : delta.to_s
  end

  private

  def calculate_delta
    self.delta = new_granules - previous_granules if new_granules && previous_granules
  end

  def new_granules_within_capacity
    return unless remedy && new_granules
    if new_granules > remedy.total_granules
      errors.add(:new_granules, "cannot exceed tube capacity (#{remedy.total_granules})")
    end
  end
end
