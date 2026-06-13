class AddUniqueIndexToUsersTelegramChatId < ActiveRecord::Migration[8.1]
  def up
    # Release any duplicate bindings before enforcing uniqueness: keep the most
    # recently-created user row for each chat_id, unlink the rest. (No-op on a
    # clean DB; guards against a pre-existing duplicate from the old re-link bug.)
    execute <<~SQL
      UPDATE users SET telegram_chat_id = NULL
      WHERE telegram_chat_id IS NOT NULL
        AND id NOT IN (
          SELECT MAX(id) FROM users
          WHERE telegram_chat_id IS NOT NULL
          GROUP BY telegram_chat_id
        )
    SQL

    add_index :users, :telegram_chat_id, unique: true, where: "telegram_chat_id IS NOT NULL"
  end

  def down
    remove_index :users, :telegram_chat_id
  end
end
