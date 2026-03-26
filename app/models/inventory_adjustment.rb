class InventoryAdjustment < ApplicationRecord
  belongs_to :family
  belongs_to :remedy
  belongs_to :user

  enum :adjustment_type, { spillage: 0, lost_tube: 1, recount: 2, damage: 3, other: 4 }

  validates :previous_granules, :new_granules, presence: true
  validates :new_granules, numericality: { greater_than_or_equal_to: 0 }
  validates :adjustment_type, presence: true

  before_validation :calculate_delta

  scope :for_family, ->(family) { where(family: family) }
  scope :recent, -> { order(created_at: :desc).limit(10) }

  def type_label
    adjustment_type.humanize
  end

  private

  def calculate_delta
    self.delta = new_granules - previous_granules if new_granules && previous_granules
  end
end
