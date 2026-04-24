class Remedy < ApplicationRecord
  belongs_to :family
  has_many :prescriptions, dependent: :restrict_with_error
  has_many :inventory_adjustments, dependent: :restrict_with_error

  validates :name, presence: true
  validates :potency, presence: true
  validates :scale, presence: true
  validates :total_granules, numericality: { greater_than_or_equal_to: 0 }
  validates :remaining_granules, numericality: { greater_than_or_equal_to: 0 }
  validates :name, uniqueness: { scope: [ :family_id, :potency, :scale ] }

  scope :for_family, ->(family) { where(family: family) }
  scope :low_stock, ->(threshold_percent) {
    where("total_granules > 0 AND (remaining_granules * 100.0 / total_granules) < ?", threshold_percent)
  }
  scope :by_name, -> { order(:name) }

  def fill_percentage
    return 0 if total_granules.zero?
    (remaining_granules * 100.0 / total_granules).round(1)
  end

  def low_stock?(threshold_percent = nil)
    threshold_percent ||= family.low_stock_threshold_percent
    fill_percentage < threshold_percent
  end

  def fill_status
    pct = fill_percentage
    if pct > 50
      :green
    elsif pct > 20
      :amber
    else
      :red
    end
  end

  def brands_list
    brands&.split(",")&.map(&:strip)&.reject(&:blank?) || []
  end

  # Atomic addition — avoids read-modify-write lost updates under concurrency.
  def add_brand(brand)
    return if brand.blank?
    clean = brand.strip.gsub(/[<>&]/, "").first(80)
    return if clean.blank?

    Remedy.transaction do
      fresh = self.class.lock.find(id)
      current = fresh.brands_list
      unless current.map(&:downcase).include?(clean.downcase)
        fresh.update!(brands: (current + [ clean ]).join(", "))
      end
    end
    reload
  end

  def display_name
    "#{name} #{potency}#{scale}"
  end
end
