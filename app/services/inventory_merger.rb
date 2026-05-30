class InventoryMerger
  def initialize(family)
    @family = family
  end

  def merge_scan_items(scan_items)
    results = []
    scan_items.each do |item|
      name = RemedyNormalizer.normalize(item.remedy_name)
      next if name.blank?

      granules = item.estimated_granules || BrandDefault.estimate_granules(item.brand, item.tube_type.presence || "granules")
      next if granules.nil? || granules <= 0

      remedy = upsert_remedy(name: name, potency: item.potency || "30", scale: item.scale || "CH", granules: granules)
      remedy.add_brand(item.brand) if item.brand.present?
      results << remedy
    end
    results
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
          # Atomic SQL UPDATE to avoid read-modify-write lost updates.
          Remedy.where(id: remedy.id).update_all([
            "total_granules = total_granules + ?, remaining_granules = remaining_granules + ?, updated_at = ?",
            granules, granules, Time.current
          ])
          remedy.reload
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
