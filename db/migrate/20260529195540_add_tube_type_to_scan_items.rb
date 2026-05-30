class AddTubeTypeToScanItems < ActiveRecord::Migration[8.1]
  def change
    add_column :scan_items, :tube_type, :string
  end
end
