class AddGranulesToDoseEvents < ActiveRecord::Migration[8.1]
  def up
    # Editing the course changes the dose; the ones already taken stay as they were.
    add_column :dose_events, :granules, :integer
    execute <<~SQL
      UPDATE dose_events SET granules = (
        SELECT granules_per_dose FROM prescriptions WHERE prescriptions.id = dose_events.prescription_id
      )
    SQL
    change_column_null :dose_events, :granules, false
  end

  def down
    remove_column :dose_events, :granules
  end
end
