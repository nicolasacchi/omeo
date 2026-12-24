# The chat with the app's own LLM is gone; its rows lived 30 minutes.
class DropTelegramConversations < ActiveRecord::Migration[8.1]
  def change
    drop_table :telegram_conversations do |t|
      t.references :user, null: false, foreign_key: true
      t.references :scan_session, foreign_key: true
      t.string :chat_id
      t.string :flow
      t.json :state
      t.datetime :expires_at
      t.timestamps
      t.index [ :user_id, :flow ]
      t.index :expires_at
    end
  end
end
