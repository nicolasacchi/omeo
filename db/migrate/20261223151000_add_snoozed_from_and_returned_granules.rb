class AddSnoozedFromAndReturnedGranules < ActiveRecord::Migration[8.1]
  def change
    # The time a snoozed reminder was planned for.
    add_column :reminders, :snoozed_from, :datetime
    # What cancelling the course gave back to the stock.
    add_column :prescriptions, :returned_granules, :integer, default: 0, null: false

    # Until now only the audit row of a cancellation knew it.
    reversible do |direction|
      direction.up do
        execute <<~SQL
          UPDATE prescriptions SET returned_granules = COALESCE((
            SELECT delta FROM inventory_adjustments
            WHERE adjustment_type = 5 AND reason = 'Cancelled prescription #' || prescriptions.id
          ), 0)
          WHERE status = 2
        SQL
      end
    end
  end
end
