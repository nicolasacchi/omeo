class AddMissingIndexes < ActiveRecord::Migration[8.1]
  def change
    add_index :reminders, [ :scheduled_at, :delivered_at ]
    add_index :telegram_conversations, :expires_at
  end
end
