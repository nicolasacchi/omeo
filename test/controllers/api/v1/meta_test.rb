require "test_helper"
require "api_test_helper"

class Api::V1::MetaTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup { @cli_release = CliRelease.current }
  teardown { CliRelease.current = @cli_release }

  test "the root lists every endpoint with a description" do
    api(:get, "/")
    assert_response :success
    assert_equal "Remedium", data["name"]
    assert_equal "1", data["version"]

    endpoints = data["endpoints"]
    assert_empty endpoints.select { |endpoint| endpoint["description"].blank? }

    listed = endpoints.map { |endpoint| "#{endpoint["method"]} #{endpoint["path"]}" }
    assert_equal listed.uniq, listed
    [ "GET /", "GET /me", "PATCH /family", "DELETE /members/:id", "PUT /remedies/:remedy_id/restock",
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
        "active_prescriptions" => 1, "photos_to_read" => 0, "scans_to_review" => 1, "unclear_tubes" => 1, "doses_open_today" => 1,
        "reminders_undelivered" => 1 },
      data["counts"]
    )

    api(:get, "/me", token: api_token(users(:sofia)))
    assert_equal [ "telegram" ], data["reminder_channels"]
    api(:get, "/me", token: api_token(users(:luigi)))
    assert_equal 0, data["counts"]["reminders_undelivered"]
  end

  test "me shows what waits, so that nobody has to ask for it one by one" do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    photo = unread_photo(created_at: 1.hour.ago, source: :telegram)
    scan = scan_sessions(:pending_scan)
    scan.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH")
    unclear = scan.scan_items.create!(remedy_name: "Natrum", scale: "CH", brand: "Boiron", note: "green cap")
    course = prescriptions(:active_belladonna)
    evening = course.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 20))
    morning = prescriptions(:completed_nux).reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 8))
    belladonna, nux = remedies(:belladonna), remedies(:nux_vomica)
    belladonna.update!(restock_requested_at: Time.current, expires_on: "2027-01-31")
    nux.update!(expires_on: "2026-12-01")

    api(:get, "/me")

    assert_response :success
    assert_equal({
      "photos_to_read" => [ { "scan_id" => photo.id, "source" => "telegram", "created_at" => "2026-12-22T13:30:00+01:00" } ],
      "scans_to_review" => [
        { "scan_id" => scan.id, "item_count" => 4, "known_count" => 1, "unclear_count" => 1, "created_at" => scan.created_at.iso8601 }
      ],
      "unclear_tubes" => [
        { "scan_id" => scan.id, "item_id" => unclear.id, "remedy_name" => "Natrum", "potency" => nil, "scale" => "CH",
          "brand" => "Boiron", "note" => "green cap" }
      ],
      "open_doses" => [
        { "reminder_id" => morning.id, "prescription_id" => prescriptions(:completed_nux).id, "remedy" => "Nux Vomica 200K",
          "member" => nil, "granules" => 2, "scheduled_at" => "2026-12-22T08:00:00+01:00" },
        { "reminder_id" => evening.id, "prescription_id" => course.id, "remedy" => "Belladonna 30CH",
          "member" => "Marco", "granules" => 3, "scheduled_at" => "2026-12-22T20:00:00+01:00" }
      ],
      "to_restock" => [
        { "remedy_id" => nux.id, "display_name" => "Nux Vomica 200K", "remaining_granules" => 12 },
        { "remedy_id" => belladonna.id, "display_name" => "Belladonna 30CH", "remaining_granules" => 65 }
      ],
      "expiring" => [
        { "remedy_id" => nux.id, "display_name" => "Nux Vomica 200K", "expires_on" => "2026-12-01" },
        { "remedy_id" => belladonna.id, "display_name" => "Belladonna 30CH", "expires_on" => "2027-01-31" }
      ]
    }, data["attention"])
  end

  test "me lists the ten most pressing of each kind and counts them all" do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    scan_sessions(:pending_scan).cancelled!
    remedies(:nux_vomica).update!(remaining_granules: 80)
    fill_attention(1..12)

    api(:get, "/me")

    attention = data["attention"]
    assert_equal [ 10 ] * 6, attention.values.map(&:size)
    assert_equal({ "photos_to_read" => 12, "scans_to_review" => 12, "unclear_tubes" => 12, "doses_open_today" => 12,
      "to_restock" => 12, "expiring" => 12 },
      data["counts"].slice("photos_to_read", "scans_to_review", "unclear_tubes", "doses_open_today", "to_restock", "expiring"))

    pressing = (1..10).to_a
    newest = pressing.map { |n| n.minutes.ago.iso8601 }
    assert_equal newest, attention["photos_to_read"].map { |scan| scan["created_at"] }
    assert_equal newest, attention["scans_to_review"].map { |scan| scan["created_at"] }
    assert_equal attention["scans_to_review"].map { |scan| scan["scan_id"] }, attention["unclear_tubes"].map { |tube| tube["scan_id"] }
    assert_equal pressing.map { |n| Time.zone.local(2026, 12, 22, 8, n).iso8601 }, attention["open_doses"].map { |dose| dose["scheduled_at"] }
    assert_equal pressing, attention["to_restock"].map { |remedy| remedy["remaining_granules"] }
    assert_equal pressing.map { |n| n.days.from_now.to_date.iso8601 }, attention["expiring"].map { |remedy| remedy["expires_on"] }
  end

  test "me never shows what waits in another family" do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    fill_attention(1..2)

    api(:get, "/me", token: api_token(users(:luigi)))

    assert_equal [ scan_sessions(:bianchi_scan).id ], data["attention"]["scans_to_review"].map { |scan| scan["scan_id"] }
    assert_equal [ [] ] * 5, data["attention"].except("scans_to_review").values
    assert_equal [ 0, 1, 0, 0, 0, 0 ],
      data["counts"].values_at("photos_to_read", "scans_to_review", "unclear_tubes", "doses_open_today", "to_restock", "expiring")
  end

  test "me takes the same number of queries however much there is" do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    fill_attention(1..1)
    api(:get, "/me") # notes that the token was used
    before = count_queries { api(:get, "/me") }

    fill_attention(2..12)
    assert_equal before, count_queries { api(:get, "/me") }
    assert_equal 12, data["counts"]["photos_to_read"]
  end

  test "me names the CLI this app hands out, if it has one" do
    CliRelease.current = Struct.new(:version).new("0123456789ab")
    api(:get, "/me")
    assert_equal({ "version" => "0123456789ab", "install" => "curl -fsSL http://www.example.com/cli/install.sh | sh" }, data["cli"])

    CliRelease.current = nil
    api(:get, "/me")
    assert_nil data.fetch("cli")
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

  test "activity tells an agent's work from a person's" do
    api(:post, "/remedies/#{remedies(:belladonna).id}/adjustments", params: { type: "recount", new_granules: 60 })
    api(:get, "/activity")

    assert_equal "test", data.first["via"]
    assert_includes data.first["description"], "marco@test.com via test"
    assert_equal [ nil ], data.drop(1).map { |event| event["via"] }.uniq
  end

  private

  # One of everything that can wait for each number, more pressing the lower it is.
  def fill_attention(numbers)
    family = families(:rossi)
    numbers.each do |n|
      unread_photo(created_at: n.minutes.ago)
      review = family.scan_sessions.create!(user: users(:marco), status: :pending_review, created_at: n.minutes.ago)
      review.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH")
      review.scan_items.create!(remedy_name: "?")
      remedy = family.remedies.create!(name: "Remedy #{n}", potency: "30", scale: "CH",
        total_granules: 100, remaining_granules: n, expires_on: n.days.from_now)
      course = family.prescriptions.create!(remedy: remedy, user: users(:marco), family_member: family_members(:marco_member),
        granules_per_dose: 1, doses_per_day: 1, days: 1)
      course.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 8, n))
    end
  end

  def unread_photo(**attributes)
    families(:rossi).scan_sessions.create!(user: users(:marco), status: :pending_review, **attributes).tap do |scan|
      scan.image.attach(io: StringIO.new("fake-jpeg"), filename: "tray.jpg", content_type: "image/jpeg")
    end
  end

  def count_queries(&block)
    count = 0
    ActiveSupport::Notifications.subscribed(->(*) { count += 1 }, "sql.active_record", &block)
    count
  end
end
