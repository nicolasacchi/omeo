# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_23_153000) do
  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "api_tokens", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "name", limit: 60, null: false
    t.string "token_digest", null: false
    t.integer "access", default: 0, null: false
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_api_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_api_tokens_on_user_id"
  end

  create_table "brand_defaults", force: :cascade do |t|
    t.string "brand"
    t.datetime "created_at", null: false
    t.integer "estimated_granules"
    t.string "tube_type"
    t.datetime "updated_at", null: false
  end

  create_table "dose_events", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "family_id", null: false
    t.integer "prescription_id", null: false
    t.datetime "recorded_at", null: false
    t.integer "reminder_id"
    t.integer "source", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.integer "granules", null: false
    t.index ["family_id"], name: "index_dose_events_on_family_id"
    t.index ["prescription_id", "recorded_at"], name: "index_dose_events_on_prescription_id_and_recorded_at"
    t.index ["prescription_id"], name: "index_dose_events_on_prescription_id"
    t.index ["reminder_id"], name: "index_dose_events_on_reminder_id", unique: true, where: "reminder_id IS NOT NULL"
    t.index ["user_id"], name: "index_dose_events_on_user_id"
  end

  create_table "families", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "low_stock_threshold_percent", default: 20, null: false
    t.string "name", null: false
    t.datetime "updated_at", null: false
  end

  create_table "family_invites", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.datetime "expires_at", null: false
    t.integer "family_id", null: false
    t.integer "invited_by_id", null: false
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_family_invites_on_email"
    t.index ["family_id"], name: "index_family_invites_on_family_id"
    t.index ["invited_by_id"], name: "index_family_invites_on_invited_by_id"
    t.index ["token"], name: "index_family_invites_on_token", unique: true
  end

  create_table "family_members", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "family_id", null: false
    t.string "name"
    t.datetime "updated_at", null: false
    t.index ["family_id"], name: "index_family_members_on_family_id"
  end

  create_table "inventory_adjustments", force: :cascade do |t|
    t.integer "adjustment_type", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "delta", null: false
    t.integer "family_id", null: false
    t.integer "new_granules", null: false
    t.integer "previous_granules", null: false
    t.string "reason", limit: 500
    t.integer "remedy_id", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["family_id"], name: "index_inventory_adjustments_on_family_id"
    t.index ["remedy_id"], name: "index_inventory_adjustments_on_remedy_id"
    t.index ["user_id"], name: "index_inventory_adjustments_on_user_id"
    t.check_constraint "new_granules >= 0", name: "adjustment_new_granules_non_negative"
  end

  create_table "prescriptions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "days", default: 3, null: false
    t.integer "doses_per_day", default: 3, null: false
    t.integer "family_id", null: false
    t.integer "family_member_id"
    t.integer "granules_per_dose", default: 3, null: false
    t.integer "remedy_id", null: false
    t.json "reminder_times"
    t.boolean "reminders_enabled", default: false, null: false
    t.datetime "started_at"
    t.integer "status", default: 0, null: false
    t.integer "total_deducted", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.integer "returned_granules", default: 0, null: false
    t.index ["family_id"], name: "index_prescriptions_on_family_id"
    t.index ["family_member_id"], name: "index_prescriptions_on_family_member_id"
    t.index ["remedy_id"], name: "index_prescriptions_on_remedy_id"
    t.index ["user_id"], name: "index_prescriptions_on_user_id"
  end

  create_table "push_subscriptions", force: :cascade do |t|
    t.string "auth_key", null: false
    t.datetime "created_at", null: false
    t.text "endpoint", null: false
    t.string "p256dh_key", null: false
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.integer "user_id", null: false
    t.index ["endpoint"], name: "index_push_subscriptions_on_endpoint", unique: true
    t.index ["user_id"], name: "index_push_subscriptions_on_user_id"
  end

  create_table "remedies", force: :cascade do |t|
    t.text "brands"
    t.datetime "created_at", null: false
    t.integer "family_id", null: false
    t.datetime "last_low_stock_alert_at"
    t.string "name", null: false
    t.string "potency", null: false
    t.integer "remaining_granules", default: 0, null: false
    t.string "scale", null: false
    t.integer "total_granules", default: 0, null: false
    t.datetime "updated_at", null: false
    t.string "location", limit: 80
    t.date "expires_on"
    t.datetime "restock_requested_at"
    t.index ["family_id", "name", "potency", "scale"], name: "index_remedies_on_family_id_and_name_and_potency_and_scale", unique: true
    t.index ["family_id"], name: "index_remedies_on_family_id"
    t.check_constraint "remaining_granules >= 0", name: "remaining_granules_non_negative"
    t.check_constraint "total_granules >= 0", name: "total_granules_non_negative"
  end

  create_table "reminders", force: :cascade do |t|
    t.integer "channel", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "delivered_at"
    t.integer "delivery_attempts", default: 0, null: false
    t.integer "prescription_id", null: false
    t.datetime "scheduled_at"
    t.datetime "updated_at", null: false
    t.datetime "snoozed_from"
    t.index ["prescription_id"], name: "index_reminders_on_prescription_id"
    t.index ["scheduled_at", "delivered_at"], name: "index_reminders_on_scheduled_at_and_delivered_at"
  end

  create_table "scan_items", force: :cascade do |t|
    t.string "brand"
    t.float "confidence"
    t.boolean "corrected", default: false, null: false
    t.datetime "created_at", null: false
    t.integer "estimated_granules"
    t.string "potency"
    t.string "remedy_name"
    t.string "scale"
    t.integer "scan_session_id", null: false
    t.string "tube_type"
    t.datetime "updated_at", null: false
    t.boolean "unclear", default: false, null: false
    t.string "note", limit: 200
    t.index ["scan_session_id"], name: "index_scan_items_on_scan_session_id"
  end

  create_table "scan_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "family_id", null: false
    t.integer "source", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["family_id"], name: "index_scan_sessions_on_family_id"
    t.index ["status"], name: "index_scan_sessions_on_status"
    t.index ["user_id"], name: "index_scan_sessions_on_user_id"
  end

  create_table "telegram_conversations", force: :cascade do |t|
    t.string "chat_id"
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.string "flow"
    t.integer "scan_session_id"
    t.json "state"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["expires_at"], name: "index_telegram_conversations_on_expires_at"
    t.index ["scan_session_id"], name: "index_telegram_conversations_on_scan_session_id"
    t.index ["user_id", "flow"], name: "index_telegram_conversations_on_user_id_and_flow"
    t.index ["user_id"], name: "index_telegram_conversations_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.integer "failed_attempts", default: 0, null: false
    t.integer "family_id"
    t.string "locale", default: "en", null: false
    t.datetime "locked_at"
    t.datetime "remember_created_at"
    t.datetime "reset_password_sent_at"
    t.string "reset_password_token"
    t.string "telegram_chat_id"
    t.string "telegram_link_token"
    t.string "unlock_token"
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["family_id"], name: "index_users_on_family_id"
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["telegram_chat_id"], name: "index_users_on_telegram_chat_id", unique: true, where: "telegram_chat_id IS NOT NULL"
    t.index ["unlock_token"], name: "index_users_on_unlock_token", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "api_tokens", "users"
  add_foreign_key "dose_events", "families"
  add_foreign_key "dose_events", "prescriptions"
  add_foreign_key "dose_events", "reminders"
  add_foreign_key "dose_events", "users"
  add_foreign_key "family_invites", "families"
  add_foreign_key "family_invites", "users", column: "invited_by_id"
  add_foreign_key "family_members", "families"
  add_foreign_key "inventory_adjustments", "families"
  add_foreign_key "inventory_adjustments", "remedies"
  add_foreign_key "inventory_adjustments", "users"
  add_foreign_key "prescriptions", "families"
  add_foreign_key "prescriptions", "family_members"
  add_foreign_key "prescriptions", "remedies"
  add_foreign_key "prescriptions", "users"
  add_foreign_key "push_subscriptions", "users"
  add_foreign_key "remedies", "families"
  add_foreign_key "reminders", "prescriptions"
  add_foreign_key "scan_items", "scan_sessions"
  add_foreign_key "scan_sessions", "families"
  add_foreign_key "scan_sessions", "users"
  add_foreign_key "telegram_conversations", "scan_sessions"
  add_foreign_key "telegram_conversations", "users"
  add_foreign_key "users", "families"
end
