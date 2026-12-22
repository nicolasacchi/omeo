class CreateApiTokens < ActiveRecord::Migration[8.1]
  def change
    create_table :api_tokens do |t|
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false, limit: 60
      t.string :token_digest, null: false
      t.integer :access, null: false, default: 0
      t.datetime :last_used_at
      t.timestamps
      t.index :token_digest, unique: true
    end
  end
end
