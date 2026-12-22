require "test_helper"

class PrescriptionTest < ActiveSupport::TestCase
  setup do
    @remedy = remedies(:belladonna)
    @family = families(:rossi)
    @user = users(:marco)
  end

  test "default_reminder_times gives one waking-hours time per daily dose" do
    assert_equal %w[08:00], Prescription.default_reminder_times(1)
    assert_equal %w[08:00 20:00], Prescription.default_reminder_times(2)
    assert_equal %w[08:00 14:00 20:00], Prescription.default_reminder_times(3)
    assert_equal %w[08:00 11:30 15:00 18:30 22:00], Prescription.default_reminder_times(5)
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

  test "cancel_and_restore! is idempotent: a second cancel does not double-credit" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory! # belladonna 65 -> 38

    assert rx.cancel_and_restore!
    after_first = @remedy.reload.remaining_granules
    audits_after_first = @remedy.inventory_adjustments.where(adjustment_type: :prescription_cancelled).count

    refute rx.cancel_and_restore!, "a non-active prescription cannot be cancelled again"
    assert_equal after_first, @remedy.reload.remaining_granules, "stock must not be credited twice"
    assert_equal audits_after_first,
      @remedy.inventory_adjustments.where(adjustment_type: :prescription_cancelled).count,
      "no duplicate audit row on a repeated cancel"
  end

  test "recalculate_and_reconcile_inventory! refuses a prescription cancelled concurrently (stale in-memory status)" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory!

    # Simulate a concurrent cancel committing to the DB while our in-memory copy
    # still believes it's active — the TOCTOU the locked status re-read guards.
    Prescription.where(id: rx.id).update_all(status: Prescription.statuses[:cancelled])
    assert rx.active?, "in-memory copy is intentionally stale (still active)"
    before = @remedy.reload.remaining_granules

    rx.granules_per_dose = 5
    assert_raises(Prescription::NotActive) do
      rx.recalculate_and_reconcile_inventory!(@remedy, 27)
    end
    assert_equal before, @remedy.reload.remaining_granules, "cancelled prescription must not re-deduct"
  end

  test "due_for_completion includes an active prescription whose course has fully elapsed" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.update_column(:started_at, 4.days.ago) # 3-day course, started 4 days ago

    assert_includes Prescription.due_for_completion, rx
  end

  test "due_for_completion excludes an active prescription still within its window" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 5
    )
    rx.update_column(:started_at, 1.day.ago) # 5-day course, only 1 day in

    refute_includes Prescription.due_for_completion, rx
  end

  test "due_for_completion excludes a cancelled prescription even past its window" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.update_column(:started_at, 10.days.ago)
    rx.update!(status: :cancelled)

    refute_includes Prescription.due_for_completion, rx
  end

  test "complete_course! flips status to completed without touching stock" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.deduct_from_inventory! # belladonna 65 -> 38
    remaining_before = @remedy.reload.remaining_granules
    total_deducted_before = rx.total_deducted

    rx.complete_course!

    assert rx.completed?
    assert_equal remaining_before, @remedy.reload.remaining_granules
    assert_equal total_deducted_before, rx.total_deducted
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

  test "a prescription whose creator is gone can still be cancelled" do
    rx = prescriptions(:active_belladonna)
    rx.update_column(:user_id, nil)

    assert Prescription.find(rx.id).cancel_and_restore!(acting_user: users(:sofia))
    assert rx.reload.cancelled?
  end

  test "revise! reconciles against the committed plan, not a stale copy" do
    stale = Prescription.find(prescriptions(:active_belladonna).id)
    Prescription.find(stale.id).revise!(days: 5) # 27 -> 45: belladonna 65 -> 47

    stale.revise!(days: 3)
    assert_equal 65, @remedy.reload.remaining_granules
  end

  # --- Dose adherence tracking ---

  test "total_scheduled_doses is doses_per_day times days" do
    rx = Prescription.new(granules_per_dose: 3, doses_per_day: 4, days: 5)
    assert_equal 20, rx.total_scheduled_doses
  end

  test "doses_recorded/taken/skipped count logged DoseEvents by status" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    rx.dose_events.create!(family: @family, user: @user, status: :taken, source: :web)
    rx.dose_events.create!(family: @family, user: @user, status: :taken, source: :web)
    rx.dose_events.create!(family: @family, user: @user, status: :skipped, source: :web)

    assert_equal 3, rx.doses_recorded
    assert_equal 2, rx.doses_taken
    assert_equal 1, rx.doses_skipped
  end

  test "adherence_percent is taken doses over scheduled doses, rounded" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3 # 9 scheduled
    )
    3.times { rx.dose_events.create!(family: @family, user: @user, status: :taken, source: :web) }

    assert_equal 33, rx.adherence_percent # 3/9 = 33.33% -> rounds to 33
  end

  test "adherence_percent guards the zero-scheduled edge case" do
    rx = Prescription.new(granules_per_dose: 3, doses_per_day: 0, days: 0)
    assert_equal 0, rx.total_scheduled_doses
    assert_equal 0, rx.adherence_percent
  end

  test "adherence_percent is 0 when no doses have been taken yet" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    assert_equal 0, rx.adherence_percent
  end

  test "current_dose_position starts at 1 for a course that just began" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 2, days: 5
    )
    rx.update_column(:started_at, Time.current)

    assert_equal 1, rx.current_dose_position
  end

  test "current_dose_position advances with elapsed time since started_at" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 2, days: 5 # 10 scheduled
    )
    rx.update_column(:started_at, 1.5.days.ago) # 1.5 days * 2 doses/day = 3 doses elapsed

    assert_equal 4, rx.current_dose_position
  end

  test "current_dose_position clamps at the last scheduled dose once the course has fully elapsed" do
    rx = @family.prescriptions.create!(
      remedy: @remedy, user: @user,
      granules_per_dose: 3, doses_per_day: 3, days: 3 # 9 scheduled
    )
    rx.update_column(:started_at, 30.days.ago)

    assert_equal 9, rx.current_dose_position
  end

  test "current_dose_position is 0 when started_at is absent" do
    rx = Prescription.new(granules_per_dose: 3, doses_per_day: 3, days: 3)
    assert_nil rx.started_at
    assert_equal 0, rx.current_dose_position
  end

  test "log_dose! answers today's open reminder, so its button does not count the dose twice" do
    travel_to Time.zone.local(2026, 12, 22, 14, 30) do
      rx = prescriptions(:active_belladonna)
      morning = rx.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 8), channel: :telegram)
      lunch = rx.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 14), channel: :telegram)
      evening = rx.reminders.create!(scheduled_at: Time.zone.local(2026, 12, 22, 20), channel: :telegram)

      event = rx.log_dose!(status: "taken", user: users(:sofia), source: :telegram)
      assert_equal lunch, event.reminder
      lunch.reload.record_outcome!(status: "taken", user: users(:sofia), source: :telegram)
      assert_equal 1, rx.doses_taken

      assert_equal morning, rx.log_dose!(status: "taken", user: users(:sofia), source: :web).reminder
      assert_nil rx.log_dose!(status: "taken", user: users(:sofia), source: :web).reminder
      assert_nil evening.reload.dose_event
      assert_equal 3, rx.doses_taken
    end
  end
end
