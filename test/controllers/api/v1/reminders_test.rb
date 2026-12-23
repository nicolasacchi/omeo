require "test_helper"
require "api_test_helper"

class Api::V1::RemindersTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    travel_to Time.zone.local(2026, 12, 22, 14, 30)
    @prescription = prescriptions(:active_belladonna)
    @reminder = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 14), delivered_at: Time.zone.local(2026, 12, 22, 14))
    foreign = Prescription.create!(
      family: families(:bianchi), user: users(:luigi), remedy: remedies(:bianchi_arnica),
      granules_per_dose: 1, doses_per_day: 1, days: 1
    )
    @foreign = foreign.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 14))
  end

  test "index lists today's reminders of the family" do
    # 23:30 UTC of the 21st: the day is Rome's, not UTC's.
    night = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 0, 30))
    tomorrow = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 23, 0, 30))

    api :get, "/reminders"
    assert_response :ok
    assert_equal [ night.id, @reminder.id ], data.pluck("id")
    assert_equal({
      "id" => @reminder.id, "prescription_id" => @prescription.id,
      "remedy" => { "id" => remedies(:belladonna).id, "display_name" => "Belladonna 30CH", "remaining_granules" => 65, "total_granules" => 80 },
      "member" => { "id" => family_members(:marco_member).id, "name" => "Marco" },
      "granules" => 3, "scheduled_at" => "2026-12-22T14:00:00+01:00", "delivered" => true, "outcome" => nil
    }, data.last)

    api :get, "/reminders", params: { date: "2026-12-23" }
    assert_equal [ tomorrow.id ], data.pluck("id")
  end

  test "index can leave out answered reminders, and always leaves out cancelled prescriptions" do
    answered = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 8))
    answered.record_outcome!(status: "taken", user: users(:marco), source: :web)

    api :get, "/reminders"
    assert_equal [ "taken", nil ], data.pluck("outcome")
    api :get, "/reminders", params: { open: true }
    assert_equal [ @reminder.id ], data.pluck("id")
    assert_equal 1, response.parsed_body["meta"]["total"]

    @prescription.cancelled!
    api :get, "/reminders"
    assert_empty data
  end

  test "index refuses an invalid date" do
    %w[2026-02-30 tomorrow 22/12/2026].each do |date|
      api :get, "/reminders", params: { date: date }
      assert_response :unprocessable_entity, date
      assert_equal [ "date" ], error["details"].keys
    end
  end

  test "an outcome corrected from taken to skipped leaves one dose" do
    api :post, "/reminders/#{@reminder.id}/outcome", params: { status: "taken" }
    assert_response :ok
    assert_equal "taken", data["outcome"]
    api :post, "/reminders/#{@reminder.id}/outcome", params: { status: "skipped" }
    assert_equal "skipped", data["outcome"]

    dose = @prescription.dose_events.sole
    assert dose.skipped?
    assert dose.api?
    assert_equal users(:marco), dose.user
  end

  test "outcome needs a known status" do
    api :post, "/reminders/#{@reminder.id}/outcome"
    assert_response :bad_request
    api :post, "/reminders/#{@reminder.id}/outcome", params: { status: "late" }
    assert_response :unprocessable_entity
    assert_nil @reminder.reload.dose_event
  end

  test "outcome is still accepted after completion, not after cancellation" do
    @prescription.completed!
    api :post, "/reminders/#{@reminder.id}/outcome", params: { status: "taken" }
    assert_response :ok

    @prescription.cancelled!
    api :post, "/reminders/#{@reminder.id}/outcome", params: { status: "skipped" }
    assert_response :conflict
    assert_equal "reminder_closed", error["code"]
    assert @prescription.dose_events.sole.taken?
  end

  test "snooze delivers the reminder again later" do
    api :post, "/reminders/#{@reminder.id}/snooze"
    assert_response :ok
    assert_equal [ "2026-12-22T15:00:00+01:00", false ], data.values_at("scheduled_at", "delivered")

    api :post, "/reminders/#{@reminder.id}/snooze", params: { minutes: 720 }
    assert_equal "2026-12-23T03:00:00+01:00", data["scheduled_at"]
  end

  test "snooze postpones a reminder still to come from its own time" do
    evening = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 20))
    api :post, "/reminders/#{evening.id}/snooze", params: { minutes: 60 }
    assert_equal "2026-12-22T21:00:00+01:00", data["scheduled_at"]
  end

  test "snooze refuses other periods" do
    [ 0, 721, -5, 1.5, "soon" ].each do |minutes|
      api :post, "/reminders/#{@reminder.id}/snooze", params: { minutes: minutes }
      assert_response :unprocessable_entity, minutes.inspect
      assert_equal [ "minutes" ], error["details"].keys
    end
    assert @reminder.reload.delivered?
  end

  test "snooze refuses closed reminders" do
    answered = @prescription.reminders.create!(scheduled_at: 1.hour.ago)
    answered.record_outcome!(status: "taken", user: users(:marco), source: :web)
    api :post, "/reminders/#{answered.id}/snooze"
    assert_response :conflict
    assert_equal "reminder_closed", error["code"]

    [ :completed!, :cancelled! ].each do |finish|
      @prescription.public_send(finish)
      api :post, "/reminders/#{@reminder.id}/snooze"
      assert_response :conflict
      assert_equal "reminder_closed", error["code"]
    end
  end

  test "reminders of another family do not exist" do
    api :post, "/reminders/#{@foreign.id}/outcome", params: { status: "taken" }
    assert_response :not_found
    api :post, "/reminders/#{@foreign.id}/snooze"
    assert_response :not_found
    assert_equal 0, DoseEvent.count
  end
end
