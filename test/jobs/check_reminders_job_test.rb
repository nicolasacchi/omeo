require "test_helper"

class CheckRemindersJobTest < ActiveJob::TestCase
  setup do
    Reminder.delete_all # isolate from any other fixtures
    PushSubscription.delete_all

    @sent = []
    TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
    TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
      Thread.current[:_rem_sent] ||= []
      Thread.current[:_rem_sent] << args
    end
    Thread.current[:_rem_sent] = @sent

    # Stub the WebPush wire calls so tests never hit the network. Configured
    # state and any injected failure are read from Thread.current so each
    # test can opt in independently (default: unconfigured, matching a real
    # deployment with no VAPID keys set).
    @push_sent = []
    WebPushConfig.singleton_class.define_method(:_orig_configured?, WebPushConfig.method(:configured?))
    WebPushConfig.singleton_class.define_method(:configured?) { Thread.current[:_push_configured] == true }
    WebPushConfig.singleton_class.define_method(:_orig_vapid_options, WebPushConfig.method(:vapid_options))
    WebPushConfig.singleton_class.define_method(:vapid_options) { { subject: "mailto:test@example.com", public_key: "pub", private_key: "priv" } }
    Thread.current[:_push_configured] = false

    WebPush.singleton_class.define_method(:_orig_payload_send, WebPush.method(:payload_send))
    WebPush.singleton_class.define_method(:payload_send) do |**args|
      Thread.current[:_push_sent] ||= []
      Thread.current[:_push_sent] << args
      raise Thread.current[:_push_raise] if Thread.current[:_push_raise]
    end
    Thread.current[:_push_sent] = @push_sent
    Thread.current[:_push_raise] = nil

    # sofia is telegram-linked (chat_id 12345); belladonna belongs to rossi.
    @rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:sofia),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
  end

  teardown do
    TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    WebPushConfig.singleton_class.define_method(:configured?, WebPushConfig.method(:_orig_configured?))
    WebPushConfig.singleton_class.define_method(:vapid_options, WebPushConfig.method(:_orig_vapid_options))
    WebPush.singleton_class.define_method(:payload_send, WebPush.method(:_orig_payload_send))
    Thread.current[:_rem_sent] = nil
    Thread.current[:_push_sent] = nil
    Thread.current[:_push_configured] = nil
    Thread.current[:_push_raise] = nil
  end

  test "delivers a due telegram reminder once and marks it delivered" do
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_equal 1, @sent.length
    assert_equal users(:sofia).telegram_chat_id, @sent.first[:chat_id]
    assert_match(/Belladonna/, @sent.first[:text])
    assert reminder.reload.delivered_at.present?
  end

  test "an Italian user gets the reminder in Italian with the dose buttons" do
    users(:sofia).update!(locale: "it")
    reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_equal "💊 È ora di prendere Belladonna 30CH — 3 granuli", @sent.first[:text]
    buttons = @sent.first[:reply_markup][:inline_keyboard].flatten.map { |button| button[:callback_data] }
    assert_equal %w[taken skipped snooze].map { |action| "dose:#{action}:#{reminder.id}" }, buttons
  end

  test "a snoozed reminder is delivered again once the snooze is over" do
    reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago, channel: :telegram)
    CheckRemindersJob.new.perform
    reminder.reload.snooze!(30.minutes)

    CheckRemindersJob.new.perform
    assert_equal 1, @sent.length

    travel(31.minutes) { CheckRemindersJob.new.perform }
    assert_equal 2, @sent.length
  end

  test "a dose that was already answered is not reminded" do
    reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago, channel: :telegram)
    reminder.record_outcome!(status: "taken", user: users(:sofia), source: :web)

    CheckRemindersJob.new.perform

    assert_empty @sent
  end

  test "a reminder whose creator deleted their account does not stop the later ones" do
    orphan_rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    orphan = orphan_rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)
    orphan_rx.update_column(:user_id, nil)
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_equal 1, @sent.length
    assert reminder.reload.delivered?
    refute orphan.reload.delivered?
    assert_equal 0, orphan.delivery_attempts
  end

  test "a reminder that raises while being sent does not stop the later ones" do
    calls = 0
    TelegramNotifier.singleton_class.define_method(:send_message) do |**_args|
      calls += 1
      raise "boom" if calls == 1
      true
    end
    2.times { @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram) }

    CheckRemindersJob.new.perform

    assert_equal 2, calls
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

  test "a reminder for a user with NEITHER telegram nor web push stays unclaimed and due" do
    # marco (rossi) has no telegram_chat_id and (by default in this suite) no
    # push subscription and web push isn't configured either -- zero channels.
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_empty @sent, "must not attempt to send an undeliverable reminder"
    assert_empty @push_sent
    reminder.reload
    assert_nil reminder.delivered_at, "must not be claimed as delivered"
    assert_equal 0, reminder.delivery_attempts, "must not burn a delivery attempt on an undeliverable reminder"
  end

  test "a user with push subscriptions but web push not configured server-side still has zero channels" do
    Thread.current[:_push_configured] = false
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    PushSubscription.create!(user: users(:marco), endpoint: "https://push.example.com/marco-unconfigured", p256dh_key: "p256dh", auth_key: "auth")
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_empty @push_sent
    reminder.reload
    assert_nil reminder.delivered_at
    assert_equal 0, reminder.delivery_attempts
  end

  test "a user with web push configured server-side but no subscriptions still has zero channels" do
    Thread.current[:_push_configured] = true
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_empty @push_sent
    reminder.reload
    assert_nil reminder.delivered_at
    assert_equal 0, reminder.delivery_attempts
  end

  test "the channel enum does not gate delivery -- a channel: web_push reminder still delivers via the user's linked telegram" do
    # sofia is telegram-linked; delivery fans out per-user-channel, not per the
    # reminder's own `channel` value (which prescriptions currently always set
    # to :telegram anyway -- this guards against that field ever mattering).
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :web_push)

    CheckRemindersJob.new.perform

    assert_equal 1, @sent.length
    assert reminder.reload.delivered_at.present?
  end

  test "delivers a due reminder via web push to a push-only user (no telegram link) when web push is configured" do
    Thread.current[:_push_configured] = true
    users(:marco).update!(locale: "it")
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 2, doses_per_day: 2, days: 2, reminders_enabled: true
    )
    sub = PushSubscription.create!(user: users(:marco), endpoint: "https://push.example.com/marco-push-only", p256dh_key: "p256dh", auth_key: "auth")
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_empty @sent, "marco has no telegram link"
    assert_equal 1, @push_sent.length
    assert_equal sub.endpoint, @push_sent.first[:endpoint]
    assert_equal(
      { "title" => "Promemoria dose", "body" => "È ora di prendere Belladonna 30CH — 2 granuli", "data" => { "url" => "/prescriptions/#{rx.id}" } },
      JSON.parse(@push_sent.first[:message])
    )
    assert reminder.reload.delivered_at.present?
  end

  test "deletes a push subscription when the push service reports it gone (410 ExpiredSubscription)" do
    Thread.current[:_push_configured] = true
    Thread.current[:_push_raise] = WebPush::ExpiredSubscription.new(Struct.new(:body).new("gone"), "push.example.com")
    rx = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: users(:marco),
      granules_per_dose: 2, doses_per_day: 2, days: 2, reminders_enabled: true
    )
    sub = PushSubscription.create!(user: users(:marco), endpoint: "https://push.example.com/marco-expired", p256dh_key: "p256dh", auth_key: "auth")
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    refute PushSubscription.exists?(sub.id), "an expired (410) subscription must be deleted"
    reminder.reload
    assert_nil reminder.delivered_at, "total failure (only channel, and it failed) must release the claim like any other total failure"
    assert_equal 1, reminder.delivery_attempts
  end

  test "during an outage the retries grow apart until the reminder is stale, and it never looks delivered" do
    freeze_time
    TelegramNotifier.singleton_class.define_method(:send_message) { |**_a| false }
    start = Time.current
    reminder = @rx.reminders.create!(scheduled_at: start, channel: :telegram)

    attempted_at = (0..200).select do |minute|
      travel_to start + minute.minutes
      attempts = reminder.reload.delivery_attempts
      CheckRemindersJob.new.perform
      refute reminder.reload.delivered?
      reminder.delivery_attempts > attempts
    end

    assert_equal [ 0, 1, 3, 7, 15, 31, 63, 127 ], attempted_at
  end

  test "a reminder goes out once Telegram is back after a long outage" do
    reminder = @rx.reminders.create!(scheduled_at: 40.minutes.ago, channel: :telegram, delivery_attempts: 5)

    CheckRemindersJob.new.perform

    assert_equal 1, @sent.length
    assert reminder.reload.delivered?
  end

  test "a send that raises releases the claim too" do
    TelegramNotifier.singleton_class.define_method(:send_message) { |**_a| raise "boom" }
    reminder = @rx.reminders.create!(scheduled_at: 1.hour.ago, channel: :telegram)

    CheckRemindersJob.new.perform

    assert_equal [ nil, 1 ], reminder.reload.values_at(:delivered_at, :delivery_attempts)
  end
end
