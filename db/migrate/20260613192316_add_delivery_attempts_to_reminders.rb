class AddDeliveryAttemptsToReminders < ActiveRecord::Migration[8.1]
  def change
    add_column :reminders, :delivery_attempts, :integer, default: 0, null: false
  end
end
