class AddInventoryCareFields < ActiveRecord::Migration[8.1]
  def change
    change_table :remedies, bulk: true do |t|
      t.string :location, limit: 80
      t.date :expires_on
      t.datetime :restock_requested_at
    end

    # One recorded outcome per reminder: a double-tapped Taken/Skip button must
    # not log the same dose twice.
    remove_index :dose_events, :reminder_id
    add_index :dose_events, :reminder_id, unique: true, where: "reminder_id IS NOT NULL"
  end
end
