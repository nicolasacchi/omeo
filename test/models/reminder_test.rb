require "test_helper"

class ReminderTest < ActiveSupport::TestCase
  setup do
    @rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:sofia),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    @reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago)
  end

  test "is deliverable to a telegram-linked creator, but not once the creator is gone" do
    assert @reminder.deliverable?

    @rx.update_column(:user_id, nil)
    refute Reminder.find(@reminder.id).deliverable?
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
end
