class CreateFamilyInvites < ActiveRecord::Migration[8.1]
  def change
    create_table :family_invites do |t|
      t.references :family, null: false, foreign_key: true
      t.references :invited_by, null: false, foreign_key: { to_table: :users }
      t.string :email, null: false
      t.string :token, null: false
      t.datetime :expires_at, null: false
      t.timestamps
    end
    add_index :family_invites, :email
    add_index :family_invites, :token, unique: true
  end
end
