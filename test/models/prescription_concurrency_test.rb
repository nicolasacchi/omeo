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

  test "save_and_deduct! checks stock AFTER acquiring the row lock, so a drain at lock time is respected" do
    @remedy.update!(remaining_granules: 10, total_granules: 80)
    rx = @family.prescriptions.build(remedy: @remedy, user: @user, granules_per_dose: 10, doses_per_day: 1, days: 1)

    # Drain the stock at the moment the row is locked. lock! reloads the record,
    # so the stock check that follows must see the drained value and refuse —
    # proving the check reads post-lock state, not a stale pre-lock snapshot.
    # (The drain and the refusal both live in save_and_deduct!'s transaction,
    # which rolls back on raise; the invariant under test is the refusal, and
    # that stock is never driven negative or the Rx persisted.)
    def @remedy.lock!(*)
      self.class.where(id: id).update_all(remaining_granules: 0)
      super
    end

    assert_raises(Prescription::InsufficientStock) { rx.save_and_deduct! }

    @remedy.reload
    assert_operator @remedy.remaining_granules, :>=, 0, "stock must never go negative"
    refute rx.persisted?, "prescription must not persist when the locked stock check fails"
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
