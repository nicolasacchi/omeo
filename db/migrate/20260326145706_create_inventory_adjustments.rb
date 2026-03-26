class CreateInventoryAdjustments < ActiveRecord::Migration[8.1]
  def change
    create_table :inventory_adjustments do |t|
      t.references :family, null: false, foreign_key: true
      t.references :remedy, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.integer :adjustment_type, null: false, default: 0
      t.integer :previous_granules, null: false
      t.integer :new_granules, null: false
      t.integer :delta, null: false
      t.string :reason, limit: 500

      t.timestamps
    end
  end
end
