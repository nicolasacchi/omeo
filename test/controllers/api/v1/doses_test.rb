require "test_helper"
require "api_test_helper"

class Api::V1::DosesTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    @prescription = prescriptions(:active_belladonna)
    @foreign = Prescription.create!(
      family: families(:bianchi), user: users(:luigi), remedy: remedies(:bianchi_arnica),
      granules_per_dose: 1, doses_per_day: 1, days: 1
    )
  end

  test "index lists the doses, newest first" do
    old = @prescription.dose_events.create!(family: families(:rossi), user: users(:sofia), status: :skipped, source: :telegram, recorded_at: 1.day.ago)
    recent = @prescription.dose_events.create!(family: families(:rossi), status: :taken, source: :web)

    api :get, "/prescriptions/#{@prescription.id}/doses"
    assert_response :ok
    assert_equal [ recent.id, old.id ], data.pluck("id")
    assert_nil data.first["user"]
    assert_equal({
      "id" => old.id, "status" => "skipped", "recorded_at" => "2026-12-21T14:30:00+01:00",
      "source" => "telegram", "reminder_id" => nil, "user" => "sofia@test.com"
    }, data.last)
    assert_equal 2, response.parsed_body["meta"]["total"]
  end

  test "create answers today's latest open reminder" do
    @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 8))
    lunch = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 14))
    @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 20))

    record(status: "taken")
    assert_response :created
    assert_equal [ "taken", "api", lunch.id, "marco@test.com" ], data["dose"].values_at("status", "source", "reminder_id", "user")
    assert_equal({ "taken" => 1, "skipped" => 0, "scheduled" => 9, "adherence_percent" => 11 }, data["progress"])
  end

  test "create without an open reminder records a loose dose" do
    record(status: "skipped")
    assert_response :created
    assert_nil data["dose"]["reminder_id"]
    assert_equal 1, data["progress"]["skipped"]
  end

  test "create with a reminder answers that one, and corrects it when repeated" do
    morning = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 8))
    @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 14))

    record(status: "taken", reminder_id: morning.id)
    assert_equal morning.id, data["dose"]["reminder_id"]
    record(status: "skipped", reminder_id: morning.id)
    assert_equal [ 0, 1 ], data["progress"].values_at("taken", "skipped")
    assert_equal 1, @prescription.dose_events.count
  end

  test "create refuses a reminder of another prescription" do
    other = prescriptions(:completed_nux).reminders.create!(scheduled_at: Time.current)
    record(status: "taken", reminder_id: other.id)
    assert_response :not_found
    assert_equal 0, DoseEvent.count
  end

  test "create needs a known status" do
    record({})
    assert_response :bad_request
    record(status: "forgotten")
    assert_response :unprocessable_entity
    assert_equal [ "status" ], error["details"].keys
    assert_equal 0, DoseEvent.count
  end

  test "create refuses prescriptions that are over" do
    @prescription.cancelled!
    [ @prescription, prescriptions(:completed_nux) ].each do |prescription|
      api :post, "/prescriptions/#{prescription.id}/doses", params: { status: "taken" }
      assert_response :conflict
      assert_equal "prescription_not_active", error["code"]
    end
    assert_equal 0, DoseEvent.count
  end

  test "doses of another family do not exist" do
    api :get, "/prescriptions/#{@foreign.id}/doses"
    assert_response :not_found
    api :post, "/prescriptions/#{@foreign.id}/doses", params: { status: "taken" }
    assert_response :not_found
    assert_equal 0, DoseEvent.count
  end

  private

  def record(params)
    api :post, "/prescriptions/#{@prescription.id}/doses", params: params
  end
end
