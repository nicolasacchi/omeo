require "test_helper"

class CompletePrescriptionsJobTest < ActiveJob::TestCase
  setup do
    @family = families(:rossi)
    @remedy = remedies(:belladonna)
    @user = users(:marco)
  end

  test "completes an active course whose prescribed length has fully elapsed" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.update_column(:started_at, 4.days.ago) # 3-day course, started 4 days ago -> elapsed

    CompletePrescriptionsJob.new.perform

    assert rx.reload.completed?
  end

  test "leaves an active course still within its prescribed window untouched" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 5
    )
    rx.update_column(:started_at, 1.day.ago) # 5-day course, only 1 day in

    CompletePrescriptionsJob.new.perform

    assert rx.reload.active?
  end

  test "does not touch an already-cancelled prescription" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.update_column(:started_at, 10.days.ago)
    rx.update!(status: :cancelled)

    CompletePrescriptionsJob.new.perform

    assert rx.reload.cancelled?
  end

  test "completing a course does not change remaining_granules or total_deducted" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory!
    remaining_before = @remedy.reload.remaining_granules
    total_deducted_before = rx.total_deducted
    rx.update_column(:started_at, 10.days.ago)

    CompletePrescriptionsJob.new.perform

    rx.reload
    assert rx.completed?
    assert_equal remaining_before, @remedy.reload.remaining_granules
    assert_equal total_deducted_before, rx.total_deducted
  end

  test "one bad row does not abort the sweep" do
    bad = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    bad.update_column(:started_at, 10.days.ago)
    good = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    good.update_column(:started_at, 10.days.ago)

    with_complete_course_raising_for(bad.id) do
      CompletePrescriptionsJob.new.perform
    end

    assert bad.reload.active?, "the record whose complete_course! raised is left untouched"
    assert good.reload.completed?, "the sweep must continue past the bad record and still complete the rest"
  end

  private

  # Monkeypatch Prescription#complete_course! to raise for one specific id,
  # for the duration of the block, restoring the original method afterward.
  def with_complete_course_raising_for(bad_id)
    original = Prescription.instance_method(:complete_course!)
    Prescription.define_method(:complete_course!) do
      raise "simulated per-record failure" if id == bad_id
      original.bind(self).call
    end
    yield
  ensure
    Prescription.define_method(:complete_course!, original)
  end
end
