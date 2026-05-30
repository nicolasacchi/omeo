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
end
