class CreateRemedies < ActiveRecord::Migration[8.1]
  def change
    create_table :remedies do |t|
      t.references :family, null: false, foreign_key: true
      t.string :name, null: false
      t.string :potency, null: false
      t.string :scale, null: false
      t.integer :total_granules, default: 0, null: false
      t.integer :remaining_granules, default: 0, null: false
      t.text :brands

      t.timestamps
    end
    add_index :remedies, [ :family_id, :name, :potency, :scale ], unique: true
  end
end
