module Api
  # Reads the family's low-stock threshold: preload :family for lists.
  module RemedyJson
    module_function

    def call(remedy)
      {
        id: remedy.id,
        name: remedy.name,
        potency: remedy.potency,
        scale: remedy.scale,
        display_name: remedy.display_name,
        remaining_granules: remedy.remaining_granules,
        total_granules: remedy.total_granules,
        fill_percent: remedy.fill_percentage,
        low_stock: remedy.low_stock?,
        brands: remedy.brands_list,
        location: remedy.location,
        expires_on: remedy.expires_on&.iso8601,
        expired: remedy.expired?,
        restock_requested: remedy.restock_requested_at.present?,
        created_at: remedy.created_at&.iso8601,
        updated_at: remedy.updated_at&.iso8601
      }
    end

    def brief(remedy)
      { id: remedy.id, display_name: remedy.display_name }
    end
  end
end
