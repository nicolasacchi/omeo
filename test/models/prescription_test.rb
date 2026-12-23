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

  test "protocol_summary reads as a sentence in both languages" do
    rx = Prescription.new(granules_per_dose: 3, doses_per_day: 2, days: 5, total_deducted: 30)
    assert_equal "3 granules, 2 times a day for 5 days (30 in all)", rx.protocol_summary
    assert_equal "3 granuli, 2 volte al giorno per 5 giorni (30 in tutto)", rx.protocol_summary(locale: :it)

    single = Prescription.new(granules_per_dose: 1, doses_per_day: 1, days: 1, total_deducted: 1)
    assert_equal "1 granule, once a day for 1 day (1 in all)", single.protocol_summary
    assert_equal "1 granulo, una volta al giorno per 1 giorno (1 in tutto)", single.protocol_summary(locale: :it)
  end

  test "a course has one reminder per deducted dose, whenever it starts and across clock changes" do
    @remedy.update!(total_granules: 500, remaining_granules: 500)
    starts = [ [ 2026, 12, 22 ], [ 2026, 10, 24 ], [ 2027, 3, 27 ] ].product([ 7, 15, 21 ])
    starts.each do |date, hour|
      travel_to Time.zone.local(*date, hour) do
        rx = prescribe(granules_per_dose: 1, reminder_times: %w[08:00 14:00 20:00])

        times = rx.reminders.order(:scheduled_at).pluck(:scheduled_at)
        assert_equal 9, times.uniq.size, rx.started_at.to_s
        assert_equal 9, times.size
        assert_equal({ "08:00" => 3, "14:00" => 3, "20:00" => 3 }, times.map { |time| time.strftime("%H:%M") }.tally)
        assert_operator times.first, :>, rx.started_at
        assert_operator times.last, :<=, rx.started_at + 3.days
      end
    end
  end

  test "revise! keeps the reminders in use and rebuilds the others" do
    travel_to Time.zone.local(2026, 12, 22, 7)
    rx = prescribe(days: 2, reminder_times: %w[08:00 14:00 20:00]) # 65 -> 47
    morning, lunch, evening, *later = rx.reminders.order(:scheduled_at).to_a

    travel_to Time.zone.local(2026, 12, 22, 14, 10)
    morning.update!(delivered_at: morning.scheduled_at)
    lunch.update!(delivered_at: lunch.scheduled_at)
    lunch.snooze!(6.hours) # to 20:10
    evening.snooze!(1.hour) # to 21:00

    rx.revise!(days: 3)

    in_use = [ morning, lunch, evening ].map(&:id)
    assert_equal in_use, rx.reminders.where(id: in_use).order(:id).ids
    assert_empty rx.reminders.where(id: later.map(&:id))
    assert_equal [ "22 08:00", "22 20:10", "22 21:00", "23 08:00", "23 14:00", "23 20:00", "24 08:00", "24 14:00", "24 20:00" ],
      reminder_times_of(rx), "the planned times of the snoozed ones are not scheduled again"
  end

  test "moving a reminder time leaves one reminder per dose, whatever became of today's" do
    {
      delivered: ->(reminder) { reminder.update!(delivered_at: reminder.scheduled_at) },
      snoozed: ->(reminder) { reminder.snooze!(30.minutes) },
      answered: ->(reminder) { reminder.record_outcome!(status: "taken", user: @user, source: :telegram) }
    }.each do |state, change|
      travel_to Time.zone.local(2026, 12, 22, 7)
      rx = prescribe(doses_per_day: 1, granules_per_dose: 1, reminder_times: %w[08:00])
      travel_to Time.zone.local(2026, 12, 22, 8, 5)
      change.call(rx.reminders.order(:scheduled_at).first)
      rx.revise!(reminder_times: %w[09:00])

      today = state == :answered ? "22 08:00" : "22 09:00"
      assert_equal [ today, "23 09:00", "24 09:00" ], reminder_times_of(rx), state
    end
  end

  test "a dose answered at a dropped time takes the place of one new time only" do
    travel_to Time.zone.local(2026, 12, 22, 7)
    rx = prescribe(doses_per_day: 1, days: 1, reminder_times: %w[08:00])
    travel_to Time.zone.local(2026, 12, 22, 8, 5)
    rx.reminders.sole.record_outcome!(status: "taken", user: @user, source: :telegram)

    rx.revise!(doses_per_day: 2, reminder_times: %w[09:00 20:00])
    assert_equal [ "22 08:00", "22 20:00" ], reminder_times_of(rx)
  end

  test "moving the times after the evening dose does not ask for it again" do
    travel_to Time.zone.local(2026, 12, 22, 7)
    rx = prescribe(doses_per_day: 2, days: 1, reminder_times: %w[08:00 20:00])
    travel_to Time.zone.local(2026, 12, 22, 20, 5)
    rx.reminders.order(:scheduled_at).last.record_outcome!(status: "taken", user: @user, source: :telegram)

    travel_to Time.zone.local(2026, 12, 22, 20, 10)
    rx.revise!(reminder_times: %w[09:00 21:00])
    assert_equal [ "22 20:00" ], reminder_times_of(rx)
  end

  test "a dose answered late counts for the day it was planned for" do
    travel_to Time.zone.local(2026, 12, 22, 8, 30)
    rx = prescribe(granules_per_dose: 1, doses_per_day: 2, days: 3, reminder_times: %w[08:00 20:00])
    next_morning = rx.reminders.order(:scheduled_at).second # 23 08:00, the last dose of the first day

    travel_to Time.zone.local(2026, 12, 23, 8, 40)
    assert_equal 4, rx.reload.unused_granules_estimate
    next_morning.record_outcome!(status: "taken", user: @user, source: :telegram)
    assert_equal 4, rx.reload.unused_granules_estimate
  end

  test "revise! drops a reminder delivered on an earlier day" do
    travel_to Time.zone.local(2026, 12, 22, 7)
    rx = prescribe(days: 2, reminder_times: %w[20:00])
    old = rx.reminders.order(:scheduled_at).first
    old.update!(delivered_at: old.scheduled_at)

    travel_to Time.zone.local(2026, 12, 23, 9)
    rx.revise!(days: 3)
    refute Reminder.exists?(old.id)
    assert_equal [ "23 20:00", "24 20:00" ], reminder_times_of(rx)
  end

  test "switching reminders off removes snoozed ones, not those waiting for an answer" do
    travel_to Time.zone.local(2026, 12, 22, 7)
    rx = prescribe(days: 1, reminder_times: %w[08:00 14:00 20:00])
    morning, lunch, = rx.reminders.order(:scheduled_at).to_a

    travel_to Time.zone.local(2026, 12, 22, 14, 10)
    morning.update!(delivered_at: morning.scheduled_at)
    lunch.snooze!(30.minutes)
    rx.revise!(reminders_enabled: false)

    assert_equal [ morning ], rx.reminders.to_a
  end

  test "cancelling on the first day keeps what the recorded doses used" do
    @remedy.update!(total_granules: 120)
    rx = prescribe # 65 -> 38
    2.times { rx.log_dose!(status: "taken", user: @user, source: :web) }
    rx.log_dose!(status: "skipped", user: @user, source: :web)
    assert_equal [ 21, 6 ], [ rx.unused_granules_estimate, rx.used_granules ]

    assert rx.cancel_and_restore!
    assert_equal 59, @remedy.reload.remaining_granules
    assert_equal 6, rx.reload.used_granules
    travel(2.days) { assert_equal 6, Prescription.find(rx.id).used_granules }
  end

  test "whole days gone by count as used, and today's recorded doses on top" do
    travel_to Time.zone.local(2026, 12, 22, 12)
    rx = prescribe
    rx.log_dose!(status: "taken", user: @user, source: :web)

    travel_to Time.zone.local(2026, 12, 23, 13)
    rx = Prescription.find(rx.id)
    assert_equal 18, rx.unused_granules_estimate
    rx.log_dose!(status: "taken", user: @user, source: :web)
    assert_equal 15, Prescription.find(rx.id).unused_granules_estimate

    travel_to Time.zone.local(2026, 12, 26)
    assert_equal 0, Prescription.find(rx.id).unused_granules_estimate
  end

  test "used_granules of a cancelled course counts what did not fit back into the tubes" do
    rx = prescribe # 65 -> 38 of 80
    @remedy.reload.update!(remaining_granules: 70)

    rx.cancel_and_restore!
    assert_equal 80, @remedy.reload.remaining_granules
    assert_equal 17, rx.reload.used_granules
  end

  test "revise! books or returns the difference on the first day" do
    rx = prescribe # 65 -> 38
    rx.revise!(granules_per_dose: 5)
    assert_equal [ 20, 45 ], [ @remedy.reload.remaining_granules, rx.total_deducted ]

    rx.revise!(granules_per_dose: 1, doses_per_day: 1, days: 1)
    assert_equal [ 64, 1 ], [ @remedy.reload.remaining_granules, rx.total_deducted ]

    other = remedies(:nux_vomica) # 12 left
    rx.revise!(remedy: other)
    assert_equal [ 65, 11 ], [ @remedy.reload.remaining_granules, other.reload.remaining_granules ]
  end

  test "revise! refuses a course cancelled meanwhile" do
    rx = prescribe
    Prescription.find(rx.id).cancel_and_restore!

    assert_raises(Prescription::NotActive) { rx.revise!(granules_per_dose: 5) }
    assert_equal 65, @remedy.reload.remaining_granules
  end

  # 3 granules twice a day for 10 days from a tube of 80, on the seventh day:
  # 36 used, 24 booked, 20 in stock.
  test "editing a running course changes neither what is used nor what the tube holds" do
    [
      [ { days: 6 }, 36, 0, 44 ],
      [ { days: 8 }, 48, 12, 32 ],
      [ { days: 12 }, 72, 36, 8 ],
      [ { granules_per_dose: 5 }, 76, 40, 4 ],
      [ { granules_per_dose: 1 }, 44, 8, 36 ],
      [ { doses_per_day: 1 }, 48, 12, 32 ],
      [ { granules_per_dose: 6, doses_per_day: 1 }, 60, 24, 20 ]
    ].each do |change, total, booked, stock|
      [ false, true ].each do |recorded|
        rx = running_course(recorded: recorded)
        rx.revise!(change)

        rx = Prescription.find(rx.id)
        assert_equal [ total, 36, booked, stock ],
          [ rx.total_deducted, rx.used_granules, rx.unused_granules_estimate, @remedy.reload.remaining_granules ], [ change, recorded ].inspect

        rx.cancel_and_restore!
        assert_equal [ 44, 36 ], [ @remedy.reload.remaining_granules, rx.reload.used_granules ], "cancelled after #{change}"
        travel_back
      end
    end
  end

  test "an edited course goes on with the new plan, and today's doses count once" do
    rx = running_course
    rx.log_dose!(status: "taken", user: @user, source: :web) # 41 left in the tube
    rx.revise!(granules_per_dose: 5)
    assert_equal [ 39, 35, 6 ], [ rx.used_granules, rx.unused_granules_estimate, @remedy.reload.remaining_granules ]

    rx.log_dose!(status: "taken", user: @user, source: :web)
    assert_equal [ 44, 30 ], [ rx.used_granules, rx.unused_granules_estimate ]
    travel 4.days
    assert_equal [ 74, 0 ], [ rx.used_granules, rx.unused_granules_estimate ]
  end

  test "revise! refuses fewer days than have gone by" do
    rx = running_course
    error = assert_raises(ActiveRecord::RecordInvalid) { rx.revise!(days: 5) }

    assert_equal [ "Days must be at least 6: 36 granules of this course are already used" ], error.record.errors.full_messages
    assert_equal [ 10, 60 ], rx.reload.values_at(:days, :total_deducted)
    assert_equal 20, @remedy.reload.remaining_granules
  end

  test "moving a running course to another remedy returns and charges only what is still to be taken" do
    rx = running_course
    other = @family.remedies.create!(name: "Arnica Montana", potency: "9", scale: "CH", total_granules: 80, remaining_granules: 80)
    rx.revise!(remedy: other)

    assert_equal [ 44, 0 ], [ @remedy.reload.remaining_granules, @remedy.booked_granules ]
    assert_equal [ 56, 24 ], [ other.reload.remaining_granules, other.booked_granules ]
    assert_equal [ 60, 36 ], [ rx.total_deducted, rx.used_granules ]

    rx.cancel_and_restore!
    assert_equal [ 44, 80, 36 ], [ @remedy.reload.remaining_granules, other.reload.remaining_granules, rx.used_granules ]
  end

  test "extending a course after more doses than it had keeps the stock right" do
    @remedy.update!(remaining_granules: 40)
    rx = prescribe(doses_per_day: 1, days: 1) # 37 left, 3 booked
    2.times { rx.log_dose!(status: "taken", user: @user, source: :web) }

    rx.revise!(days: 4) # 4 doses, 2 of them taken
    assert_equal [ 6, 6, 31 ], [ rx.used_granules, rx.unused_granules_estimate, @remedy.reload.remaining_granules ]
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

  private

  # A 3 x 3 x 3 course of belladonna, with reminders when it is given times.
  def prescribe(reminder_times: [], **plan)
    Prescription.prescribe!(family: @family, user: @user, remedy: @remedy,
      granules_per_dose: 3, doses_per_day: 3, days: 3, **plan,
      reminders_enabled: reminder_times.any?, reminder_times: reminder_times).sole
  end

  # The seventh day of 3 x 2 x 10, alone on a tube of 80.
  def running_course(recorded: false)
    travel_to Time.zone.local(2026, 12, 12, 7)
    prescriptions(:active_belladonna).completed!
    @remedy.reload.update!(total_granules: 80, remaining_granules: 80)
    rx = prescribe(doses_per_day: 2, days: 10)
    12.times do |i|
      break unless recorded
      travel_to Time.zone.local(2026, 12, 12 + i / 2, i.even? ? 8 : 20)
      rx.log_dose!(status: "taken", user: @user, source: :web)
    end
    travel_to Time.zone.local(2026, 12, 18, 7, 30)
    Prescription.find(rx.id)
  end

  def reminder_times_of(prescription)
    prescription.reminders.order(:scheduled_at).pluck(:scheduled_at).map { |time| time.strftime("%d %H:%M") }
  end
end
