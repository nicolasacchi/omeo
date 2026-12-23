class MakeScanSessionUserNullable < ActiveRecord::Migration[8.1]
  # SQLite rebuilds scan_sessions for this, which drops the old table while
  # scan_items and telegram_conversations point at it. Rails switches foreign
  # keys off meanwhile, but SQLite ignores that inside a transaction. The rebuild
  # has a transaction of its own.
  disable_ddl_transaction!

  # Scans survive the account that made them, like prescriptions do.
  def change
    change_column_null :scan_sessions, :user_id, true
  end
end
