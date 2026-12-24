require "test_helper"

class RecordedViaTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @user = users(:marco)
    @remedy = remedies(:belladonna)
  end

  test "what an API token writes carries its name, what a person writes doesn't" do
    assert_equal [ "Muse" ], Current.set(via: "Muse") { write_everything }.map { |record| record.reload.via }.uniq
    assert_equal [ nil ], write_everything.map { |record| record.reload.via }.uniq
  end

  test "a prescription keeps the name of who created it when somebody else edits it" do
    course = Current.set(via: "Muse") { prescribe }
    course.revise!(days: 2)
    assert_equal "Muse", course.reload.via
  end

  test "the granules a cancelled course gives back are recorded under who cancelled it" do
    course = prescribe
    Current.set(via: "Muse") { course.cancel_and_restore!(acting_user: @user) }

    assert_nil course.reload.via
    assert_equal "Muse", @remedy.inventory_adjustments.prescription_cancelled.sole.via
  end

  private

  def write_everything
    course = prescribe
    [
      course,
      course.log_dose!(status: :taken, user: @user, source: :api),
      @remedy.adjust_stock!(new_granules: 60, adjustment_type: :recount, user: @user),
      @family.scan_sessions.create!(user: @user, status: :pending_review)
    ]
  end

  def prescribe
    Prescription.prescribe!(family: @family, user: @user, remedy: @remedy, granules_per_dose: 1, doses_per_day: 1, days: 1).sole
  end
end
