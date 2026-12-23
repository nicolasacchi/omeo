require "test_helper"

class ReminderTest < ActiveSupport::TestCase
  setup do
    @rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:sofia),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    @reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago)
  end

  test "channels_for names what reaches a user, and nothing for a deleted one" do
    assert_equal [ "telegram" ], Reminder.channels_for(users(:sofia))
    assert_empty Reminder.channels_for(users(:marco))
    assert_empty Reminder.channels_for(nil)
  end

  test "undelivered leaves out doses that were told, answered, cancelled, just due or long gone" do
    @reminder.update!(scheduled_at: 6.minutes.ago)
    @rx.reminders.create!(scheduled_at: 4.minutes.ago)
    @rx.reminders.create!(scheduled_at: 25.hours.ago)
    @rx.reminders.create!(scheduled_at: 1.hour.ago, delivered_at: 1.hour.ago)
    @rx.reminders.create!(scheduled_at: 1.hour.ago).record_outcome!(status: :taken, user: nil, source: :web)
    assert_equal [ @reminder ], Reminder.undelivered.to_a

    @rx.update!(status: :cancelled)
    assert_empty Reminder.undelivered
  end

  test "correcting an outcome keeps the time of the dose" do
    @reminder.record_outcome!(status: "skipped", user: users(:sofia), source: :web)
    recorded_at = @reminder.dose_event.recorded_at

    travel 1.day do
      event = @reminder.record_outcome!(status: "taken", user: users(:sofia), source: :web)
      assert event.reload.taken?
      assert_equal recorded_at, event.recorded_at
    end
  end

  test "due leaves out stale reminders and cancelled prescriptions" do
    stale = @rx.reminders.create!(scheduled_at: 4.hours.ago)
    assert_includes Reminder.due, @reminder
    refute_includes Reminder.due, stale

    @rx.update!(status: :cancelled)
    refute_includes Reminder.due, @reminder
  end

  test "snoozing makes a delivered reminder due again only after the period" do
    @reminder.update!(delivered_at: Time.current, delivery_attempts: 2)
    @reminder.snooze!(30.minutes)

    refute_includes Reminder.due, @reminder
    assert_equal 0, @reminder.delivery_attempts
    travel(31.minutes) { assert_includes Reminder.due, @reminder }
  end

  test "snoozing a reminder still to come counts from its own time and remembers the planned one" do
    travel_to Time.zone.local(2026, 12, 22, 18) do
      planned = Time.zone.local(2026, 12, 22, 20)
      reminder = @rx.reminders.create!(scheduled_at: planned)

      reminder.snooze!(1.hour)
      assert_equal Time.zone.local(2026, 12, 22, 21), reminder.scheduled_at
      reminder.snooze!(1.hour)
      assert_equal [ Time.zone.local(2026, 12, 22, 22), planned ], [ reminder.scheduled_at, reminder.snoozed_from ]
    end
  end
end
