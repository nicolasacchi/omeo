class CreateFamilies < ActiveRecord::Migration[8.1]
  def change
    create_table :families do |t|
      t.string :name, null: false
      t.integer :low_stock_threshold_percent, default: 20, null: false

      t.timestamps
    end
  end
end
