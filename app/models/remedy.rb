class Remedy < ApplicationRecord
  class RunningCourse < StandardError
    def initialize(remedy)
      super("#{remedy.display_name} has a running course: cancel it first, then finish the remedy")
    end
  end

  # How far ahead an expiry date is worth pointing out.
  EXPIRY_WARNING = 60.days

  belongs_to :family
  has_many :prescriptions, dependent: :restrict_with_error
  has_many :inventory_adjustments, dependent: :restrict_with_error
  # Preload it with its :dose_events for lists that show booked_granules.
  has_many :active_prescriptions, -> { active }, class_name: "Prescription"

  validates :name, presence: true
  validates :potency, presence: true
  validates :scale, presence: true
  validates :total_granules, numericality: { greater_than_or_equal_to: 0 }
  validates :remaining_granules, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: :total_granules }, if: :total_granules
  validates :name, uniqueness: { scope: [ :family_id, :potency, :scale ] }
  validates :location, length: { maximum: 80 }

  normalizes :location, with: ->(value) { value.squish.presence }

  # Labels write one dilution in several ways; stored as written, the same remedy
  # would be in the inventory twice ("1M K" and "MK K").
  before_validation if: -> { potency_changed? || scale_changed? } do
    self.potency, self.scale = Vision::Tube.canonical_dilution(potency, scale)
  end

  scope :for_family, ->(family) { where(family: family) }
  # Case-insensitive substring match on name, with LIKE wildcards in the user's
  # query escaped so a literal % or _ can't widen the match. Single source of
  # truth for the web search box and the Telegram router's remedy lookups.
  scope :name_matches, ->(query) {
    where("name LIKE ? ESCAPE '\\'", "%#{sanitize_sql_like(query.to_s)}%")
  }
  # The remedies someone means by a name. A complete name means only itself, so
  # that "Sulphur" does not bring up "Sulphur Iodatum"; anything else is a
  # fragment. As typed too: the inventory may hold a name the dictionary would
  # rewrite.
  scope :named, ->(text) {
    typed = text.to_s.squish
    known = RemedyDictionary.exact(typed)
    exact = where("name COLLATE NOCASE IN (?)", [ typed, known ].compact)
    known || exact.exists? ? exact : name_matches(typed)
  }
  # Either may be blank, or written as on the label.
  scope :with_dilution, ->(potency, scale) {
    potency, scale = Vision::Tube.canonical_dilution(potency, scale)
    where({ potency: potency.presence, scale: scale.presence }.compact)
  }
  # Inventory search box: every word must appear in "Name 30CH", in any order. A
  # Korsakov potency also matches as spoken: "10mk" or "10m" for the stored XMK.
  scope :search, ->(query) {
    query.to_s.split.reduce(all) do |scope, word|
      scope.where("name || ' ' || potency || scale LIKE ? ESCAPE '\\' OR (potency = ? AND scale = ?)",
        "%#{sanitize_sql_like(word)}%", *Vision::Tube.canonical_dilution(word, "K"))
    end
  }
  scope :low_stock, ->(threshold_percent) {
    where("total_granules > 0 AND (remaining_granules * 100.0 / total_granules) < ?", threshold_percent)
  }
  # Needs buying: below the family's threshold, or explicitly put on the list.
  scope :to_restock, ->(threshold_percent) {
    low_stock(threshold_percent).or(where.not(restock_requested_at: nil))
  }
  # Already expired counts too: it is the most urgent case.
  scope :expiring_within, ->(period) { where(expires_on: ..period.from_now.to_date) }
  scope :by_name, -> { order(:name) }
  # Order by fill ratio in SQL (ascending) instead of materializing the whole
  # collection and sorting in Ruby.
  scope :by_fill, -> {
    reorder(Arel.sql("CASE WHEN total_granules = 0 THEN 0 ELSE remaining_granules * 100.0 / total_granules END ASC"))
  }

  def fill_percentage
    return 0 if total_granules.zero?
    (remaining_granules * 100.0 / total_granules).round(1)
  end

  # Mirror the `low_stock` SQL scope exactly: compare the UNROUNDED ratio and
  # treat a zero-capacity remedy as not-low. Using fill_percentage (rounded to
  # 1dp) here let the badge/predicate disagree with the index banner near the
  # threshold (e.g. 19.96% rounds to 20.0% → predicate says fine, scope says low).
  def low_stock?(threshold_percent = nil)
    return false if total_granules.zero?
    threshold_percent ||= family.low_stock_threshold_percent
    (remaining_granules * 100.0 / total_granules) < threshold_percent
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

  def expired?
    expires_on.present? && expires_on < Date.current
  end

  # Granules deducted for active courses but not used yet: still in the tube,
  # though no longer in the stock.
  def booked_granules
    active_prescriptions.sum(&:unused_granules_estimate)
  end

  # The stock when +fraction+ of the capacity is physically left in the tube.
  # Negative when the running courses need more than that.
  def stock_at_fraction(fraction)
    (total_granules * fraction).round - booked_granules
  end

  # Newly bought tubes, +granules+ in all and +tube_size+ in each: the stock
  # grows, the remedy leaves the shopping list, and the audit log shows where the
  # granules came from. The capacity keeps only the old tubes that can still hold
  # something; the empty ones are thrown away.
  def add_tube!(granules:, user:, tube_size: granules)
    Remedy.transaction do
      lock!
      previous = remaining_granules
      old_tubes = (previous + booked_granules).fdiv(tube_size).ceil * tube_size
      update!(
        total_granules: [ total_granules, old_tubes ].min + granules,
        remaining_granules: previous + granules,
        restock_requested_at: nil
      )
      inventory_adjustments.create!(
        family: family, user: user, adjustment_type: :restock,
        previous_granules: previous, new_granules: remaining_granules
      )
    end
  end

  # The last tube is empty and will not be bought again. Without capacity the
  # remedy is not low, so it stays off the shopping list, and the expiry date
  # goes with the tube; its history remains.
  # Finishing it again leaves no second audit row. Raises RunningCourse while a
  # course is active: cancelling it later would credit granules that are gone.
  def finish!(user:)
    Remedy.transaction do
      lock!
      raise RunningCourse, self if active_prescriptions.any?
      previous = remaining_granules
      finished = total_granules.zero?
      update!(total_granules: 0, remaining_granules: 0, restock_requested_at: nil, expires_on: nil)
      next if finished

      inventory_adjustments.create!(
        family: family, user: user, adjustment_type: :finished,
        previous_granules: previous, new_granules: 0
      )
    end
  end

  # Atomically record a stock adjustment (audit row) and set remaining_granules,
  # under a row lock. Single source of truth for both the web form and the
  # Telegram AI router. delta is computed by InventoryAdjustment#calculate_delta.
  # Raises ActiveRecord::RecordInvalid (rolling back) if the adjustment is
  # invalid (e.g. new_granules exceeds capacity).
  def adjust_stock!(new_granules:, adjustment_type:, user:, reason: nil)
    adjustment = nil
    Remedy.transaction do
      lock!
      adjustment = inventory_adjustments.create!(
        family: family,
        user: user,
        adjustment_type: adjustment_type,
        previous_granules: remaining_granules,
        new_granules: new_granules,
        reason: reason
      )
      update!(remaining_granules: new_granules)
    end
    adjustment
  end
end
