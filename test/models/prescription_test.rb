require "test_helper"

class PrescriptionTest < ActiveSupport::TestCase
  setup do
    @remedy = remedies(:belladonna)
    @family = families(:rossi)
    @user = users(:marco)
  end

  test "calculate_total_deducted computes correctly" do
    rx = Prescription.new(granules_per_dose: 3, doses_per_day: 3, days: 5)
    rx.calculate_total_deducted
    assert_equal 45, rx.total_deducted
  end

  test "sufficient_stock? returns true when enough granules" do
    rx = Prescription.new(
      remedy: @remedy,
      granules_per_dose: 3,
      doses_per_day: 3,
      days: 3
    )
    assert rx.sufficient_stock?
  end

  test "sufficient_stock? returns false when not enough" do
    rx = Prescription.new(
      remedy: @remedy,
      granules_per_dose: 10,
      doses_per_day: 3,
      days: 10
    )
    refute rx.sufficient_stock?
  end

  test "deduct_from_inventory reduces remaining_granules" do
    rx = @family.prescriptions.create!(
      remedy: @remedy,
      user: @user,
      granules_per_dose: 3,
      doses_per_day: 3,
      days: 3
    )
    rx.deduct_from_inventory!
    @remedy.reload
    assert_equal 38, @remedy.remaining_granules
  end

  test "protocol_summary formats correctly" do
    rx = Prescription.new(granules_per_dose: 3, doses_per_day: 2, days: 5, total_deducted: 30)
    assert_equal "3g x 2/day x 5d = 30g", rx.protocol_summary
  end

  test "recalculate_and_reconcile_inventory deducts delta for same remedy" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory!
    # remaining: 65 - 27 = 38

    rx.granules_per_dose = 5
    rx.doses_per_day = 3
    rx.days = 3
    rx.recalculate_and_reconcile_inventory!(@remedy, 27)

    @remedy.reload
    # new total: 45, delta: +18, so 38 - 18 = 20
    assert_equal 20, @remedy.remaining_granules
    assert_equal 45, rx.total_deducted
  end

  test "recalculate_and_reconcile_inventory returns granules on decrease" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory!
    # remaining: 65 - 27 = 38

    rx.granules_per_dose = 1
    rx.doses_per_day = 1
    rx.days = 1
    rx.recalculate_and_reconcile_inventory!(@remedy, 27)

    @remedy.reload
    # new total: 1, delta: -26, so 38 + 26 = 64
    assert_equal 64, @remedy.remaining_granules
  end

  test "recalculate_and_reconcile_inventory swaps remedies" do
    other = remedies(:nux_vomica) # 12 remaining
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory!
    # belladonna: 65 - 27 = 38

    rx.remedy = other
    rx.granules_per_dose = 1
    rx.doses_per_day = 1
    rx.days = 1
    rx.recalculate_and_reconcile_inventory!(@remedy, 27)

    @remedy.reload
    other.reload
    assert_equal 65, @remedy.remaining_granules # returned 27
    assert_equal 11, other.remaining_granules   # deducted 1
  end
end
