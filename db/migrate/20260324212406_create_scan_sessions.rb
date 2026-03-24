class CreateScanSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :scan_sessions do |t|
      t.references :family, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.integer :source
      t.integer :status

      t.timestamps
    end
  end
end
