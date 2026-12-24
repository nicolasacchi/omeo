require "test_helper"

class DoseEventTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @prescription = prescriptions(:active_belladonna)
    @user = users(:marco)
  end

  test "valid dose event saves successfully" do
    event = DoseEvent.new(
      prescription: @prescription, family: @family, user: @user,
      status: :taken, source: :web
    )
    assert event.valid?
  end

  test "recorded_at defaults to now when not given" do
    event = DoseEvent.new(prescription: @prescription, family: @family, status: :taken, source: :web)
    assert event.valid?
    assert_in_delta Time.current, event.recorded_at, 5.seconds
  end

  test "recorded_at explicit value is preserved" do
    ts = 2.days.ago
    event = DoseEvent.new(prescription: @prescription, family: @family, status: :taken, source: :web, recorded_at: ts)
    assert event.valid?
    assert_in_delta ts, event.recorded_at, 1.second
  end

  test "user and reminder are optional" do
    event = DoseEvent.new(prescription: @prescription, family: @family, status: :taken, source: :web, user: nil, reminder: nil)
    assert event.valid?
  end

  test "status enum accepts taken and skipped" do
    assert_equal %w[taken skipped], DoseEvent.statuses.keys
  end

  test "taken and skipped scopes filter by status" do
    taken = @prescription.dose_events.create!(family: @family, user: @user, status: :taken, source: :web)
    skipped = @prescription.dose_events.create!(family: @family, user: @user, status: :skipped, source: :web)

    assert_includes DoseEvent.taken, taken
    refute_includes DoseEvent.taken, skipped
    assert_includes DoseEvent.skipped, skipped
    refute_includes DoseEvent.skipped, taken
  end

  test "for_family scope filters by family" do
    other_family = families(:bianchi)
    other_prescription = @family.prescriptions.create!(
      remedy: remedies(:belladonna), user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    mine = other_prescription.dose_events.create!(family: @family, user: @user, status: :taken, source: :web)

    assert_includes DoseEvent.for_family(@family), mine
    refute_includes DoseEvent.for_family(other_family), mine
  end

  test "recent scope orders newest first" do
    old = @prescription.dose_events.create!(family: @family, user: @user, status: :taken, source: :web, recorded_at: 2.days.ago)
    newest = @prescription.dose_events.create!(family: @family, user: @user, status: :taken, source: :web, recorded_at: 1.second.from_now)

    assert_equal newest, @prescription.dose_events.recent.first
  end

  test "a corrected answer belongs to whoever corrected it" do
    reminder = @prescription.reminders.create!(scheduled_at: Time.current)
    dose = Current.set(via: "Muse") { reminder.record_outcome!(status: :taken, user: @user, source: :api) }
    assert_equal "Muse", dose.reload.via

    reminder.record_outcome!(status: :skipped, user: @user, source: :web)
    assert_nil dose.reload.via
    assert dose.web?

    Current.set(via: "Muse") { reminder.record_outcome!(status: :taken, user: @user, source: :api) }
    assert_equal "Muse", dose.reload.via
  end

  test "belongs to prescription and family" do
    event = @prescription.dose_events.create!(family: @family, user: @user, status: :taken, source: :web)
    assert_equal @prescription, event.prescription
    assert_equal @family, event.family
  end
end
