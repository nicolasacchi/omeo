require "test_helper"

class PrescriptionConcurrencyTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @user = users(:marco)
    @remedy = remedies(:belladonna)
  end

  test "save_and_deduct! raises InsufficientStock instead of over-deducting" do
    @remedy.update!(remaining_granules: 5)

    ok = @family.prescriptions.build(remedy: @remedy, user: @user, granules_per_dose: 1, doses_per_day: 1, days: 5)
    ok.save_and_deduct!
    @remedy.reload
    assert_equal 0, @remedy.remaining_granules

    over = @family.prescriptions.build(remedy: @remedy, user: @user, granules_per_dose: 1, doses_per_day: 1, days: 1)
    assert_raises(Prescription::InsufficientStock) do
      over.save_and_deduct!
    end

    @remedy.reload
    assert_equal 0, @remedy.remaining_granules
    refute over.persisted?, "prescription must not persist when stock is insufficient"
  end

  test "cancel_and_restore credits unused granules and writes audit" do
    @remedy.update!(remaining_granules: 80, total_granules: 80)

    rx = @family.prescriptions.build(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 8
    )
    rx.started_at = 1.day.ago
    rx.save_and_deduct!
    @remedy.reload
    assert_equal 80 - 72, @remedy.remaining_granules

    adjustments_before = InventoryAdjustment.count
    assert rx.cancel_and_restore!(acting_user: @user)

    @remedy.reload
    # ~7 days remaining × 9 granules/day = 63 unused, capped at total (80).
    assert_operator @remedy.remaining_granules, :>, 8, "expected credited remaining to exceed post-deduction stock"
    assert_equal adjustments_before + 1, InventoryAdjustment.count
    audit = InventoryAdjustment.order(:id).last
    assert_equal "prescription_cancelled", audit.adjustment_type
    rx.reload
    assert_equal "cancelled", rx.status
  end
end
