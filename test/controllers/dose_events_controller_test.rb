require "test_helper"

class DoseEventsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
    @prescription = prescriptions(:active_belladonna)
  end

  test "create records a taken dose" do
    assert_difference("DoseEvent.count", 1) do
      post dose_events_url, params: { prescription_id: @prescription.id, status: "taken" }
    end
    assert_response :redirect
    event = DoseEvent.last
    assert event.taken?
    assert_equal "web", event.source
    assert_equal users(:marco), event.user
    assert_equal @prescription, event.prescription
    assert_equal @prescription.family, event.family
  end

  test "create records a skipped dose" do
    assert_difference("DoseEvent.count", 1) do
      post dose_events_url, params: { prescription_id: @prescription.id, status: "skipped" }
    end
    assert DoseEvent.last.skipped?
  end

  test "create rejects an invalid status without creating a record" do
    assert_no_difference("DoseEvent.count") do
      post dose_events_url, params: { prescription_id: @prescription.id, status: "bogus" }
    end
    assert_response :redirect
    follow_redirect!
    assert_match(/taken|skipped/i, flash[:alert].to_s)
  end

  test "create is tenant-scoped: another family's prescription 404s and creates no event" do
    other_family = families(:bianchi)
    other_prescription = other_family.prescriptions.create!(
      remedy: remedies(:bianchi_arnica), user: users(:luigi),
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )

    assert_no_difference("DoseEvent.count") do
      post dose_events_url, params: { prescription_id: other_prescription.id, status: "taken" }
    end
    assert_response :not_found
  end

  test "create accepts a reminder_id that belongs to the prescription" do
    reminder = @prescription.reminders.create!(scheduled_at: 1.hour.from_now, channel: :telegram)

    post dose_events_url, params: { prescription_id: @prescription.id, status: "taken", reminder_id: reminder.id }

    assert_equal reminder, DoseEvent.last.reminder
  end

  test "recording a reminder twice corrects its one event" do
    reminder = @prescription.reminders.create!(scheduled_at: 1.hour.ago, delivered_at: 1.hour.ago, channel: :telegram)

    assert_difference("DoseEvent.count", 1) do
      post dose_events_url, params: { prescription_id: @prescription.id, status: "skipped", reminder_id: reminder.id }
      post dose_events_url, params: { prescription_id: @prescription.id, status: "taken", reminder_id: reminder.id }
    end

    event = reminder.reload.dose_event
    assert event.taken?
    assert event.web?
    assert_equal users(:marco), event.user
    assert_equal @prescription.family, event.family
  end

  test "a dose without a reminder is corrected in place" do
    dose = @prescription.dose_events.create!(family: @prescription.family, status: :taken, source: :web)

    assert_no_difference("DoseEvent.count") do
      post dose_events_url, params: { prescription_id: @prescription.id, status: "skipped", dose_event_id: dose.id }
    end
    assert dose.reload.skipped?
  end

  test "a dose of another prescription cannot be corrected through this one" do
    dose = prescriptions(:completed_nux).dose_events.create!(family: @prescription.family, status: :taken, source: :web)

    post dose_events_url, params: { prescription_id: @prescription.id, status: "skipped", dose_event_id: dose.id }
    assert_response :not_found
    assert dose.reload.taken?
  end

  test "create returns to the page the dose was recorded from" do
    post dose_events_url, params: { prescription_id: @prescription.id, status: "taken" }, headers: { "Referer" => dashboard_url }
    assert_redirected_to dashboard_url

    post dose_events_url, params: { prescription_id: @prescription.id, status: "taken" }
    assert_redirected_to prescription_url(@prescription)
  end

  test "create 404s when reminder_id does not belong to the prescription" do
    other_prescription = prescriptions(:completed_nux)
    foreign_reminder = other_prescription.reminders.create!(scheduled_at: 1.hour.from_now, channel: :telegram)

    assert_no_difference("DoseEvent.count") do
      post dose_events_url, params: { prescription_id: @prescription.id, status: "taken", reminder_id: foreign_reminder.id }
    end
    assert_response :not_found
  end
end
