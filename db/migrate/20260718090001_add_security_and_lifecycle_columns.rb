class AddSecurityAndLifecycleColumns < ActiveRecord::Migration[8.1]
  def change
    # Low-stock alert cooldown (suppress re-alerts while chronically low)
    add_column :remedies, :last_low_stock_alert_at, :datetime

    # Per-user UI/bot locale
    add_column :users, :locale, :string, default: "en", null: false

    # Devise :lockable (login brute-force protection)
    add_column :users, :failed_attempts, :integer, default: 0, null: false
    add_column :users, :unlock_token, :string
    add_column :users, :locked_at, :datetime
    add_index :users, :unlock_token, unique: true
  end
end
