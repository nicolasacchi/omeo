require "test_helper"

class CheckRemindersJobTest < ActiveJob::TestCase
  setup do
    Reminder.delete_all # isolate from any other fixtures

    @sent = []
    TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
    TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
      Thread.current[:_rem_sent] ||= []
      Thread.current[:_rem_sent] << args
    end
    Thread.current[:_rem_sent] = @sent

    # sofia is telegram-linked (chat_id 12345); belladonna belongs to rossi.
    @rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:sofia),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
  end

  teardown do
    TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    Thread.current[:_rem_sent] = nil
  end

  test "delivers a due telegram reminder once and marks it delivered" do
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_equal 1, @sent.length
    assert_equal users(:sofia).telegram_chat_id, @sent.first[:chat_id]
    assert_match(/Belladonna/, @sent.first[:text])
    assert reminder.reload.delivered_at.present?
  end

  test "at-most-once: a second run does not re-fire an already-delivered reminder" do
    @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform
    CheckRemindersJob.new.perform

    assert_equal 1, @sent.length, "reminder must be delivered exactly once across runs"
  end

  test "does not deliver reminders scheduled in the future" do
    @rx.reminders.create!(scheduled_at: 1.hour.from_now, channel: :telegram)
    CheckRemindersJob.new.perform
    assert_empty @sent
  end

  test "HTML-escapes member and remedy names in the reminder text" do
    member = families(:rossi).family_members.create!(name: "Mar<co> & Co")
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:sofia),
      family_member: member, granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_includes @sent.last[:text], "Mar&lt;co&gt; &amp; Co"
    refute_includes @sent.last[:text], "<co>"
  end

  test "a failed send releases the claim and bumps attempts so a later run retries" do
    TelegramNotifier.singleton_class.define_method(:send_message) { |**_a| false }
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    reminder.reload
    assert_nil reminder.delivered_at, "claim must be released for a transient send failure"
    assert_equal 1, reminder.delivery_attempts
  end

  test "an undeliverable telegram reminder (user has no linked chat_id) stays unclaimed and due" do
    # marco (rossi) has no telegram_chat_id.
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_empty @sent, "must not attempt to send an undeliverable reminder"
    reminder.reload
    assert_nil reminder.delivered_at, "must not be claimed as delivered"
    assert_equal 0, reminder.delivery_attempts, "must not burn a delivery attempt on an undeliverable reminder"
  end

  test "a web_push reminder is not claimed or attempted (channel not yet implemented)" do
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :web_push)

    CheckRemindersJob.new.perform

    assert_empty @sent
    reminder.reload
    assert_nil reminder.delivered_at
    assert_equal 0, reminder.delivery_attempts
  end

  test "gives up (keeps the claim) after the final delivery attempt" do
    TelegramNotifier.singleton_class.define_method(:send_message) { |**_a| false }
    reminder = @rx.reminders.create!(
      scheduled_at: 1.hour.ago, channel: :telegram,
      delivery_attempts: CheckRemindersJob::MAX_DELIVERY_ATTEMPTS - 1
    )

    CheckRemindersJob.new.perform

    reminder.reload
    assert reminder.delivered_at.present?, "must stop retrying after the cap (no infinite loop)"
    assert_equal CheckRemindersJob::MAX_DELIVERY_ATTEMPTS, reminder.delivery_attempts
  end
end
