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
end
