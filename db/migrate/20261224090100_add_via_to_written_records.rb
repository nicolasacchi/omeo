class AddViaToWrittenRecords < ActiveRecord::Migration[8.1]
  def change
    %i[inventory_adjustments prescriptions dose_events scan_sessions].each do |table|
      add_column table, :via, :string, limit: 60
    end
  end
end
