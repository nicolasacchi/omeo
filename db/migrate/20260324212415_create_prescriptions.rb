class CreatePrescriptions < ActiveRecord::Migration[8.1]
  def change
    create_table :prescriptions do |t|
      t.references :family, null: false, foreign_key: true
      t.references :remedy, null: false, foreign_key: true
      t.references :family_member, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.integer :granules_per_dose, default: 3, null: false
      t.integer :doses_per_day, default: 3, null: false
      t.integer :days, default: 3, null: false
      t.integer :total_deducted, default: 0, null: false
      t.boolean :reminders_enabled, default: false, null: false
      t.json :reminder_times
      t.datetime :started_at
      t.integer :status, default: 0, null: false

      t.timestamps
    end
  end
end
