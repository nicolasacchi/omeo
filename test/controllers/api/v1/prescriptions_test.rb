require "test_helper"
require "api_test_helper"

class Api::V1::PrescriptionsTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    travel_to Time.zone.local(2026, 12, 22, 12)
    @remedy = remedies(:belladonna) # 65 of 80 left
    @prescription = prescriptions(:active_belladonna) # 3 x 3 x 3 = 27
    @prescription.update_columns(started_at: Time.current)
    @foreign = Prescription.create!(
      family: families(:bianchi), user: users(:luigi), remedy: remedies(:bianchi_arnica),
      granules_per_dose: 1, doses_per_day: 1, days: 1
    )
  end

  test "index lists the family's prescriptions, newest first, with filters" do
    @prescription.update_columns(created_at: 1.hour.ago)
    prescriptions(:completed_nux).update_columns(created_at: 1.day.ago)

    api :get, "/prescriptions"
    assert_response :ok
    assert_equal [ @prescription.id, prescriptions(:completed_nux).id ], data.pluck("id")
    assert_equal 2, response.parsed_body["meta"]["total"]

    { status: "completed", remedy_id: remedies(:nux_vomica).id }.each do |filter, value|
      api :get, "/prescriptions", params: { filter => value }
      assert_equal [ prescriptions(:completed_nux).id ], data.pluck("id"), "filtered by #{filter}"
    end
    api :get, "/prescriptions", params: { member_id: family_members(:marco_member).id }
    assert_equal [ @prescription.id ], data.pluck("id")
  end

  test "index refuses an unknown status and filters of another family" do
    api :get, "/prescriptions", params: { status: "paused" }
    assert_response :unprocessable_entity
    assert_equal [ "status" ], error["details"].keys

    api :get, "/prescriptions", params: { member_id: family_members(:luigi_member).id }
    assert_response :not_found
    api :get, "/prescriptions", params: { remedy_id: remedies(:bianchi_arnica).id }
    assert_response :not_found
  end

  test "index counts progress of every row in one query" do
    2.times { record_dose(@prescription, :taken) }
    record_dose(@prescription, :skipped)
    record_dose(prescriptions(:completed_nux), :taken)

    assert_queries_match(/FROM "dose_events"/, count: 1) { api :get, "/prescriptions" }
    progress = data.to_h { |row| [ row["id"], row["progress"] ] }
    assert_equal({ "taken" => 2, "skipped" => 1, "scheduled" => 9, "adherence_percent" => 22 }, progress[@prescription.id])
    assert_equal({ "taken" => 1, "skipped" => 0, "scheduled" => 4, "adherence_percent" => 25 }, progress[prescriptions(:completed_nux).id])
    assert_equal({ @prescription.id => 6, prescriptions(:completed_nux).id => 8 }, data.to_h { |row| row.values_at("id", "used_granules") })
  end

  test "index counts the reminders of every row in one query" do
    2.times { |hours| @prescription.reminders.create!(scheduled_at: hours.hours.from_now) }

    assert_queries_match(/FROM "reminders"/, count: 1) { api :get, "/prescriptions" }
    assert_equal({ @prescription.id => 2, prescriptions(:completed_nux).id => 0 }, data.to_h { |row| row.values_at("id", "reminders_scheduled") })
  end

  test "show returns the whole prescription with its reminders" do
    reminder = @prescription.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 20))

    api :get, "/prescriptions/#{@prescription.id}"
    assert_response :ok
    assert_equal({
      "id" => @prescription.id, "status" => "active",
      "remedy" => { "id" => @remedy.id, "display_name" => "Belladonna 30CH", "remaining_granules" => 65, "total_granules" => 80 },
      "member" => { "id" => family_members(:marco_member).id, "name" => "Marco" },
      "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3, "total_granules" => 27, "used_granules" => 0,
      "started_at" => "2026-12-22T12:00:00+01:00", "ends_at" => "2026-12-25T12:00:00+01:00",
      "reminders_enabled" => false, "reminder_times" => [], "reminders_scheduled" => 1,
      "progress" => { "taken" => 0, "skipped" => 0, "scheduled" => 9, "adherence_percent" => 0 },
      "created_by" => "marco@test.com", "via" => nil
    }, data.except("created_at", "reminders"))
    assert_equal [ reminder.id ], data["reminders"].pluck("id")
  end

  test "create without members books the course at once" do
    assert_difference -> { Prescription.count }, 1 do
      create_prescription
    end
    assert_response :created
    assert_nil data.sole["member"]
    assert_equal "test", data.sole["via"]
    assert_equal 30, data.sole["total_granules"]
    assert_equal false, data.sole["reminders_enabled"]
    assert_equal 35, @remedy.reload.remaining_granules
  end

  test "create prescribes once per distinct member" do
    marco, sofia = family_members(:marco_member), family_members(:sofia_member)
    create_prescription(days: 4, member_ids: [ marco.id, sofia.id, marco.id ])

    assert_response :created
    assert_equal [ "Marco", "Sofia" ], data.map { |row| row["member"]["name"] }
    assert_equal 17, @remedy.reload.remaining_granules
  end

  test "create for several members is all or nothing" do
    assert_no_difference [ "Prescription.count", "Reminder.count" ] do
      create_prescription(days: 6, member_ids: [ family_members(:marco_member).id, family_members(:sofia_member).id ], reminders: true)
    end
    assert_response :conflict
    assert_equal "insufficient_stock", error["code"]
    assert_equal({ "available" => [ 65 ], "needed" => [ 72 ] }, error["details"])
    assert_equal 65, @remedy.reload.remaining_granules
  end

  test "create refuses remedies and members of another family" do
    assert_no_difference -> { Prescription.count } do
      create_prescription(remedy_id: remedies(:bianchi_arnica).id)
      assert_response :not_found
      create_prescription(member_ids: [ family_members(:marco_member).id, family_members(:luigi_member).id ])
      assert_response :not_found
    end
  end

  test "create names the plan field that is missing or out of range" do
    create_prescription(days: nil)
    assert_response :bad_request
    assert_equal "parameter_missing", error["code"]

    [
      [ :granules_per_dose, 0 ], [ :granules_per_dose, 51 ], [ :granules_per_dose, 2.5 ],
      [ :doses_per_day, 25 ], [ :doses_per_day, "two" ], [ :doses_per_day, -1 ],
      [ :days, 366 ], [ :days, [ 3 ] ]
    ].each do |field, value|
      create_prescription(field => value)
      assert_response :unprocessable_entity, "#{field}: #{value.inspect}"
      assert_equal [ field.to_s ], error["details"].keys
    end
    assert_equal 65, @remedy.reload.remaining_granules
  end

  test "create normalizes reminder times and schedules one reminder per dose" do
    create_prescription(days: 2, reminder_times: [ "20:00", "8:00", "08:00" ])

    assert_response :created
    assert_equal true, data.sole["reminders_enabled"]
    assert_equal [ "08:00", "20:00" ], data.sole["reminder_times"]
    scheduled = Prescription.find(data.sole["id"]).reminders.order(:scheduled_at).map { |r| r.scheduled_at.strftime("%d %H:%M") }
    assert_equal [ "22 20:00", "23 08:00", "23 20:00", "24 08:00" ], scheduled
    assert_equal 4, data.sole["reminders_scheduled"]
  end

  test "create picks sensible times for reminders without any" do
    create_prescription(reminders: true)
    assert_equal [ "08:00", "20:00" ], data.sole["reminder_times"]
    assert_equal true, data.sole["reminders_enabled"]
  end

  test "create refuses invalid reminder settings instead of dropping them" do
    [
      [ :reminder_times, [ "08:00", "25:00" ] ], [ :reminder_times, [ "8" ] ], [ :reminder_times, "08:00" ],
      [ :reminder_times, (0..10).map { |hour| "#{hour}:00" } ], [ :reminders, "maybe" ]
    ].each do |field, value|
      assert_no_difference(-> { Prescription.count }) { create_prescription(field => value) }
      assert_response :unprocessable_entity, "#{field}: #{value.inspect}"
      assert_equal [ field.to_s ], error["details"].keys
    end
  end

  test "a create retried with the same key deducts once" do
    original_cache, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
    headers = { "Idempotency-Key" => "course-1" }

    create_prescription(headers: headers)
    first = data
    assert_no_difference(-> { Prescription.count }) { create_prescription(headers: headers) }

    assert_response :created
    assert_equal "true", response.headers["Idempotency-Replayed"]
    assert_equal first, data
    assert_equal 35, @remedy.reload.remaining_granules
  ensure
    Rails.cache = original_cache
  end

  test "update of days alone reconciles stock and keeps the rest" do
    @prescription.update!(reminders_enabled: true, reminder_times: [ "20:00" ])
    patch_prescription(days: 5)

    assert_response :ok
    assert_equal 45, data["total_granules"]
    assert_equal [ true, [ "20:00" ], "Marco" ], [ data["reminders_enabled"], data["reminder_times"], data["member"]["name"] ]
    assert_equal 5, @prescription.reminders.count
    assert_equal 47, @remedy.reload.remaining_granules

    patch_prescription(days: 2)
    assert_equal 74, @remedy.reload.remaining_granules
  end

  test "update moves the member and the remedy" do
    patch_prescription(member_id: nil)
    assert_response :ok
    assert_nil data["member"]
    patch_prescription(member_id: family_members(:sofia_member).id)
    assert_equal "Sofia", data["member"]["name"]
    assert_equal 65, @remedy.reload.remaining_granules

    arnica = families(:rossi).remedies.create!(name: "Arnica Montana", potency: "9", scale: "CH", total_granules: 80, remaining_granules: 80)
    patch_prescription(remedy_id: arnica.id)
    assert_equal "Arnica Montana 9CH", data["remedy"]["display_name"]
    assert_equal 53, arnica.reload.remaining_granules
    assert_equal 80, @remedy.reload.remaining_granules, "the returned granules are capped at the capacity"
  end

  test "update turns reminders off and on" do
    [ { reminder_times: [] }, { reminders: false }, { reminders: nil }, { reminder_times: nil } ].each do |change|
      patch_prescription(reminder_times: [ "21:00" ])
      assert_equal 3, @prescription.reminders.count
      patch_prescription(change)
      assert_equal false, data["reminders_enabled"], change.inspect
      assert_equal 0, @prescription.reminders.count
    end

    patch_prescription(reminders: true)
    assert_equal [ "08:00", "14:00", "20:00" ], data["reminder_times"]
  end

  test "update keeps recorded doses, and does not ask again for a dose taken early" do
    @prescription.update!(reminders_enabled: true, reminder_times: [ "12:30", "20:00" ])
    @prescription.schedule_reminders!
    early = @prescription.reminders.order(:scheduled_at).first
    api :post, "/prescriptions/#{@prescription.id}/doses", params: { status: "taken" }
    assert_equal early.id, data["dose"]["reminder_id"]

    patch_prescription(days: 4)
    assert_equal 1, data["progress"]["taken"]
    api :get, "/prescriptions/#{@prescription.id}"
    assert_equal 8, data["reminders"].size
    assert_equal [ early.id, "taken" ], data["reminders"].first.values_at("id", "outcome")
  end

  test "update reports the extra granules needed and writes nothing" do
    patch_prescription(days: 20, member_id: nil)
    assert_response :conflict
    assert_equal "insufficient_stock", error["code"]
    assert_equal({ "available" => [ 65 ], "needed" => [ 153 ] }, error["details"])

    patch_prescription(remedy_id: remedies(:nux_vomica).id)
    assert_response :conflict
    assert_equal({ "available" => [ 12 ], "needed" => [ 27 ] }, error["details"])

    @prescription.reload
    assert_equal [ 3, 27, @remedy, family_members(:marco_member) ],
      [ @prescription.days, @prescription.total_deducted, @prescription.remedy, @prescription.family_member ]
    assert_equal 65, @remedy.reload.remaining_granules
    assert_equal 12, remedies(:nux_vomica).reload.remaining_granules
  end

  test "update of a running course books only what is still to be taken" do
    travel 1.day # 9 used, 18 booked
    patch_prescription(granules_per_dose: 5)
    assert_equal [ 39, 9, 5 ], data.values_at("total_granules", "used_granules", "granules_per_dose")
    assert_equal 53, data["remedy"]["remaining_granules"]

    patch_prescription(remedy_id: remedies(:nux_vomica).id)
    assert_response :conflict
    assert_equal({ "available" => [ 12 ], "needed" => [ 30 ] }, error["details"])

    travel 1.day
    patch_prescription(days: 1)
    assert_response :unprocessable_entity
    assert_equal [ "must be at least 2: 24 granules of this course are already used" ], error["details"]["days"]
  end

  test "update validates like create and stays inside the family" do
    patch_prescription(days: nil)
    assert_response :unprocessable_entity
    assert_equal [ "days" ], error["details"].keys
    patch_prescription(reminder_times: [ "noon" ])
    assert_response :unprocessable_entity
    patch_prescription(member_id: family_members(:luigi_member).id)
    assert_response :not_found
    patch_prescription(remedy_id: remedies(:bianchi_arnica).id)
    assert_response :not_found
  end

  test "cancel returns the unused granules, once" do
    api :post, "/prescriptions/#{@prescription.id}/cancel"
    assert_response :ok
    assert_equal "cancelled", data["status"]
    assert_equal 12, data["used_granules"], "only 15 of the 27 granules fit back"
    assert_equal 80, @remedy.reload.remaining_granules
    assert_equal users(:marco), @remedy.inventory_adjustments.prescription_cancelled.last.user

    api :post, "/prescriptions/#{@prescription.id}/cancel"
    assert_response :conflict
    assert_equal "prescription_not_active", error["code"]
    assert_equal 80, @remedy.reload.remaining_granules
  end

  test "a completed prescription can be neither changed nor cancelled" do
    completed = prescriptions(:completed_nux)
    api :patch, "/prescriptions/#{completed.id}", params: { days: 3 }
    assert_response :conflict
    assert_equal "prescription_not_active", error["code"]
    api :post, "/prescriptions/#{completed.id}/cancel"
    assert_response :conflict
    assert_equal 12, remedies(:nux_vomica).reload.remaining_granules
  end

  test "prescriptions of another family do not exist" do
    api :get, "/prescriptions/#{@foreign.id}"
    assert_response :not_found
    api :patch, "/prescriptions/#{@foreign.id}", params: { days: 2 }
    assert_response :not_found
    api :post, "/prescriptions/#{@foreign.id}/cancel"
    assert_response :not_found
    assert @foreign.reload.active?
  end

  private

  def create_prescription(headers: {}, **overrides)
    plan = { remedy_id: @remedy.id, granules_per_dose: 3, doses_per_day: 2, days: 5 }
    api :post, "/prescriptions", params: plan.merge(overrides), headers: headers
  end

  def patch_prescription(changes)
    api :patch, "/prescriptions/#{@prescription.id}", params: changes
  end

  def record_dose(prescription, status)
    prescription.dose_events.create!(family: prescription.family, user: users(:marco), status: status, source: :web)
  end
end
