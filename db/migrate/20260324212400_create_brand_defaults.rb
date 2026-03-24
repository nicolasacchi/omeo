class CreateBrandDefaults < ActiveRecord::Migration[8.1]
  def change
    create_table :brand_defaults do |t|
      t.string :brand
      t.string :tube_type
      t.integer :estimated_granules

      t.timestamps
    end
  end
end
