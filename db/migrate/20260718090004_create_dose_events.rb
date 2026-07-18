class CreateDoseEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :dose_events do |t|
      t.references :prescription, null: false, foreign_key: true
      t.references :family, null: false, foreign_key: true
      t.references :reminder, null: true, foreign_key: true
      t.references :user, null: true, foreign_key: true
      t.integer :status, default: 0, null: false # taken / skipped
      t.integer :source, default: 0, null: false # web / telegram
      t.datetime :recorded_at, null: false
      t.timestamps
    end
    add_index :dose_events, [ :prescription_id, :recorded_at ]
  end
end
