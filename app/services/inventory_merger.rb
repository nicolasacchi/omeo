class InventoryMerger
  def initialize(family, user:)
    @family = family
    @user = user
  end

  # The inventory identity [name, potency, scale] a clear scan item merges into.
  def self.key_for(item)
    [ RemedyNormalizer.normalize(item.remedy_name), item.potency, item.scale ]
  end

  # What the tube of a scan item adds to the stock.
  def self.granules_for(item)
    item.estimated_granules || BrandDefault.estimate_granules(item.brand, item.tube_type.presence || "granules")
  end

  # Takes clear items only. Returns the remedy of every merged item, so one that
  # got two tubes is there twice.
  def merge_scan_items(scan_items)
    results = scan_items.map do |item|
      name, potency, scale = self.class.key_for(item)
      remedy = upsert_remedy(name: name, potency: potency, scale: scale, granules: self.class.granules_for(item))
      remedy.add_brand(item.brand) if item.brand.present?
      remedy
    end

    # The last instance of a remedy has the stock after all its tubes.
    latest = results.index_by(&:id)
    results.map { |remedy| latest[remedy.id] }
  end

  private

  # find-or-create under transaction with unique-index retry. Concurrent merges
  # on the same (family, name, potency, scale) either both find an existing row,
  # or one creates and the other retries after hitting RecordNotUnique.
  def upsert_remedy(name:, potency:, scale:, granules:)
    attempts = 0
    begin
      Remedy.transaction do
        remedy = @family.remedies.find_by(name: name, potency: potency, scale: scale)
        if remedy
          remedy.add_tube!(granules: granules, user: @user)
        else
          remedy = @family.remedies.create!(
            name: name,
            potency: potency,
            scale: scale,
            total_granules: granules,
            remaining_granules: granules
          )
        end
        remedy
      end
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      raise if attempts > 3
      retry
    end
  end
end
