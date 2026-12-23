require "test_helper"
require "api_test_helper"

class Api::V1::MetaTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  test "the root lists every endpoint with a description" do
    api(:get, "/")
    assert_response :success
    assert_equal "Remedium", data["name"]
    assert_equal "1", data["version"]

    endpoints = data["endpoints"]
    assert_empty endpoints.select { |endpoint| endpoint["description"].blank? }

    listed = endpoints.map { |endpoint| "#{endpoint["method"]} #{endpoint["path"]}" }
    assert_equal listed.uniq, listed
    [ "GET /", "GET /me", "PATCH /family", "DELETE /members/:id", "PUT /remedies/:remedy_id/restock", "POST /ask/choice",
      "GET /scans/:scan_id/image", "POST /scans/:scan_id/items/:id/identify", "GET /unclear-tubes",
      "POST /remedies/:id/finish", "DELETE /prescriptions/:prescription_id/doses/:id" ].each do |endpoint|
      assert_includes listed, endpoint
    end
    assert_not_includes listed, "PUT /family"
    assert_not_includes listed, "PATCH /remedies/:remedy_id/restock"
    assert_empty listed.grep(/\*/)
  end

  test "me describes the user, the family, the token and what needs attention" do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    remedies(:belladonna).update!(expires_on: Date.yesterday, restock_requested_at: Time.current)
    remedies(:bianchi_arnica).update!(expires_on: Date.yesterday)
    course = prescriptions(:active_belladonna)
    noon = Time.current.noon
    course.reminders.create!(scheduled_at: noon, channel: :telegram)
    course.reminders.create!(scheduled_at: noon - 1.day, channel: :telegram)
    course.reminders.create!(scheduled_at: noon, channel: :telegram)
      .record_outcome!(status: :taken, user: users(:marco), source: :web)
    cancelled = prescriptions(:completed_nux)
    cancelled.update!(status: :cancelled)
    cancelled.reminders.create!(scheduled_at: noon, channel: :telegram)

    scan_sessions(:pending_scan).scan_items.create!(remedy_name: "?")
    scan_sessions(:bianchi_scan).scan_items.create!(remedy_name: "?")

    api(:get, "/me", token: api_token(access: :read))

    assert_response :success
    family = families(:rossi)
    assert_equal({ "id" => users(:marco).id, "email" => "marco@test.com", "locale" => "en" }, data["user"])
    assert_equal({ "id" => family.id, "name" => "Rossi Family", "low_stock_threshold_percent" => 20 }, data["family"])
    assert_equal({ "name" => "test", "access" => "read" }, data["token"])
    assert_equal [], data["reminder_channels"]
    assert_equal(
      { "remedies" => 2, "low_stock" => 1, "to_restock" => 2, "expiring" => 1,
        "active_prescriptions" => 1, "scans_to_review" => 1, "unclear_tubes" => 1, "doses_open_today" => 1,
        "reminders_undelivered" => 1 },
      data["counts"]
    )

    api(:get, "/me", token: api_token(users(:sofia)))
    assert_equal [ "telegram" ], data["reminder_channels"]
    api(:get, "/me", token: api_token(users(:luigi)))
    assert_equal 0, data["counts"]["reminders_undelivered"]
  end

  test "activity merges the family's events, newest first, pointing at their records" do
    scan = scan_sessions(:pending_scan)
    course = prescriptions(:active_belladonna)
    adjustment = remedies(:nux_vomica).adjust_stock!(new_granules: 10, adjustment_type: :spillage, user: users(:marco))
    scan.update_column(:created_at, 1.hour.from_now)
    course.update_column(:created_at, 2.hours.from_now)
    adjustment.update_column(:created_at, 3.hours.from_now)

    api(:get, "/activity", params: { limit: 3 })

    assert_response :success
    assert_equal %w[inventory_adjustment prescription_created scan_session], data.map { |event| event["kind"] }
    assert_equal [
      { "type" => "remedy", "id" => remedies(:nux_vomica).id },
      { "type" => "prescription", "id" => course.id },
      { "type" => "scan", "id" => scan.id }
    ], data.map { |event| event["record"] }
    assert_includes data.first["description"], "Nux Vomica 200K"
    assert_equal scan.reload.created_at.iso8601, data.last["at"]
  end

  test "activity reports a cancelled prescription and speaks the user's language" do
    users(:marco).update!(locale: "it")
    course = prescriptions(:active_belladonna)
    course.update!(status: :cancelled)
    course.update_column(:updated_at, 1.hour.from_now)

    api(:get, "/activity", params: { limit: 1 })

    event = data.sole
    assert_equal "prescription_cancelled", event["kind"]
    assert_equal I18n.t("dashboard.activity_items.prescription_cancelled_for", locale: :it, remedy: "Belladonna 30CH", member: "Marco"),
      event["description"]
  end

  test "activity never shows another family's events" do
    api(:get, "/activity", params: { limit: 9999 }, token: api_token(users(:luigi)))
    assert_response :success
    assert_equal [ scan_sessions(:bianchi_scan).id ], data.map { |event| event["record"]["id"] }
  end
end
