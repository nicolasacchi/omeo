class AddUnclearToScanItems < ActiveRecord::Migration[8.1]
  def change
    change_table :scan_items, bulk: true do |t|
      t.boolean :unclear, default: false, null: false
      t.string :note, limit: 200
    end

    # Only scans still under review: the incomplete items of confirmed scans were
    # merged long ago and must not come back as tubes to identify.
    reversible do |direction|
      direction.up do
        execute <<~SQL
          UPDATE scan_items SET unclear = 1
          WHERE (TRIM(COALESCE(potency, '')) = '' OR TRIM(COALESCE(scale, '')) = '')
            AND scan_session_id IN (SELECT id FROM scan_sessions WHERE status = 1)
        SQL
      end
    end
  end
end
