class InventoryMerger
  def initialize(family)
    @family = family
  end

  def merge_scan_items(scan_items)
    results = []
    scan_items.each do |item|
      name = RemedyNormalizer.normalize(item.remedy_name)
      next if name.blank?

      remedy = @family.remedies.find_or_initialize_by(
        name: name,
        potency: item.potency || "30",
        scale: item.scale || "CH"
      )

      granules = item.estimated_granules || BrandDefault.estimate_granules(item.brand)

      remedy.total_granules += granules
      remedy.remaining_granules += granules
      remedy.save!

      remedy.add_brand(item.brand) if item.brand.present?

      results << remedy
    end
    results
  end
end
