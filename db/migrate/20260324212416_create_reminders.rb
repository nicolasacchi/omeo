class CreateReminders < ActiveRecord::Migration[8.1]
  def change
    create_table :reminders do |t|
      t.references :prescription, null: false, foreign_key: true
      t.datetime :scheduled_at
      t.datetime :delivered_at
      t.integer :channel

      t.timestamps
    end
  end
end
