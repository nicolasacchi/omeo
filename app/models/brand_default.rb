class BrandDefault < ApplicationRecord
  validates :brand, presence: true
  validates :tube_type, presence: true
  validates :estimated_granules, numericality: { greater_than: 0 }

  def self.lookup(brand, tube_type = "granules")
    find_by(brand: brand, tube_type: tube_type) ||
      find_by(brand: "Default", tube_type: tube_type) ||
      find_by(brand: "Default", tube_type: "granules")
  end

  def self.estimate_granules(brand, tube_type = "granules")
    lookup(brand, tube_type)&.estimated_granules || 80
  end
end
