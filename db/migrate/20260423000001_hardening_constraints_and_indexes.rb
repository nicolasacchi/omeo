class HardeningConstraintsAndIndexes < ActiveRecord::Migration[8.1]
  def up
    ScanSession.where(source: nil).update_all(source: 0)
    ScanSession.where(status: nil).update_all(status: 1)
    Reminder.where(channel: nil).update_all(channel: 0)

    change_column_null :scan_sessions, :source, false, 0
    change_column_null :scan_sessions, :status, false, 1
    change_column_default :scan_sessions, :source, 0
    change_column_default :scan_sessions, :status, 0
    change_column_null :reminders, :channel, false, 0
    change_column_default :reminders, :channel, 0

    add_index :scan_sessions, :status unless index_exists?(:scan_sessions, :status)
    add_index :telegram_conversations, [ :user_id, :flow ] unless index_exists?(:telegram_conversations, [ :user_id, :flow ])

    unless column_exists?(:telegram_conversations, :scan_session_id)
      add_reference :telegram_conversations, :scan_session, foreign_key: true, null: true
    end

    add_check_constraint :remedies, "remaining_granules >= 0", name: "remaining_granules_non_negative"
    add_check_constraint :remedies, "total_granules >= 0", name: "total_granules_non_negative"
    add_check_constraint :inventory_adjustments, "new_granules >= 0", name: "adjustment_new_granules_non_negative"
  end

  def down
    remove_check_constraint :inventory_adjustments, name: "adjustment_new_granules_non_negative"
    remove_check_constraint :remedies, name: "total_granules_non_negative"
    remove_check_constraint :remedies, name: "remaining_granules_non_negative"

    remove_reference :telegram_conversations, :scan_session, foreign_key: true if column_exists?(:telegram_conversations, :scan_session_id)
    remove_index :telegram_conversations, [ :user_id, :flow ] if index_exists?(:telegram_conversations, [ :user_id, :flow ])
    remove_index :scan_sessions, :status if index_exists?(:scan_sessions, :status)

    change_column_default :reminders, :channel, nil
    change_column_null :reminders, :channel, true
    change_column_default :scan_sessions, :status, nil
    change_column_default :scan_sessions, :source, nil
    change_column_null :scan_sessions, :status, true
    change_column_null :scan_sessions, :source, true
  end
end
