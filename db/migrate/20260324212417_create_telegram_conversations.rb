class CreateTelegramConversations < ActiveRecord::Migration[8.1]
  def change
    create_table :telegram_conversations do |t|
      t.references :user, null: false, foreign_key: true
      t.string :chat_id
      t.string :flow
      t.json :state
      t.datetime :expires_at

      t.timestamps
    end
  end
end
