class ScanItem < ApplicationRecord
  belongs_to :scan_session

  validates :remedy_name, presence: true

  def low_confidence?
    confidence.present? && confidence < 0.8
  end

  def auto_fill_granules!
    self.estimated_granules ||= BrandDefault.estimate_granules(brand, tube_type.presence || "granules")
  end
end
