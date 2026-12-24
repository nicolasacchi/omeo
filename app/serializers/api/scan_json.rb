module Api
  module ScanJson
    module_function

    # Lists pass inventory keys once instead of loading them per scan.
    def call(scan, items: false, inventory: ScanSession.inventory_keys(scan.family))
      scan_items = scan.scan_items.sort_by(&:id)
      known = scan.known_items(inventory).to_set

      json = {
        id: scan.id,
        status: scan.status,
        source: scan.source,
        has_image: scan.image.attached?,
        item_count: scan_items.size,
        known_count: known.size,
        unclear_count: scan.unclear_items.size,
        to_read: scan.to_read?,
        via: scan.via,
        created_at: scan.created_at&.iso8601,
        updated_at: scan.updated_at&.iso8601
      }
      return json unless items

      json[:items] = scan_items.map { |item| item_json(item, known: known.include?(item)) }
      json[:would_add] = scan.would_add.map { |addition| addition_json(addition) } if scan.pending_review? && scan_items.any?
      json
    end

    def addition_json(addition)
      { remedy_id: addition[:remedy]&.id }.merge(addition.slice(:display_name, :tubes, :granules, :stock_now, :stock_after))
    end

    # Preload the scan and its photo for lists.
    def unclear_tube(item)
      scan = item.scan_session
      item_json(item, known: false).merge(
        scan: { id: scan.id, status: scan.status, has_image: scan.image.attached?, created_at: scan.created_at.iso8601 }
      )
    end

    def item_json(item, known:)
      {
        id: item.id,
        remedy_name: item.remedy_name,
        potency: item.potency,
        scale: item.scale,
        brand: item.brand,
        tube_type: item.tube_type,
        estimated_granules: item.estimated_granules,
        confidence: item.confidence,
        known: known,
        unclear: item.unclear,
        note: item.note
      }
    end
  end
end
