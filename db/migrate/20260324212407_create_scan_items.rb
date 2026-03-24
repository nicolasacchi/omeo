class CreateScanItems < ActiveRecord::Migration[8.1]
  def change
    create_table :scan_items do |t|
      t.references :scan_session, null: false, foreign_key: true
      t.string :remedy_name
      t.string :potency
      t.string :scale
      t.string :brand
      t.float :confidence
      t.integer :estimated_granules
      t.boolean :corrected, default: false, null: false

      t.timestamps
    end
  end
end
