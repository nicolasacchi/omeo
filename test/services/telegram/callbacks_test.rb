require "test_helper"

module Telegram
  class CallbacksTest < ActiveSupport::TestCase
    setup do
      @sent = sent = []
      TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
      TelegramNotifier.singleton_class.define_method(:send_message) { |**args| sent << args; true }

      @sofia = users(:sofia)
      @rx = Prescription.create!(
        family: families(:rossi), remedy: remedies(:belladonna), user: @sofia,
        granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
      )
      @reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)
    end

    teardown do
      TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    end

    test "any other button says that it no longer works, and changes nothing" do
      scan = scan_sessions(:pending_scan)

      [ "scan:add:#{scan.id}", "scan:cancel:#{scan.id}", "confirm_adjustment:1f2e3d4c", "pick:1f2e3d4c:1", "" ].each do |data|
        @sent.clear
        assert_no_difference -> { families(:rossi).remedies.sum(:remaining_granules) } do
          assert press(data), data
        end
        assert_match(/no longer works/, @sent.sole[:text])
      end
      assert scan.reload.pending_review?
    end

    test "dose:taken records one dose for the reminder and replies with the progress" do
      assert_difference -> { @rx.dose_events.count }, 1 do
        2.times { assert press("dose:taken:#{@reminder.id}") }
      end

      event = @reminder.reload.dose_event
      assert event.taken?
      assert event.telegram?
      assert_equal @sofia, event.user
      assert_match(/Belladonna 30CH/, last_text)
      assert_match(%r{1/9.*11%}, last_text)
    end

    test "dose:skipped records a skipped dose, which another answer corrects" do
      press("dose:skipped:#{@reminder.id}")
      assert @reminder.reload.dose_event.skipped?
      assert_match(%r{0/9}, last_text)

      press("dose:taken:#{@reminder.id}")
      assert @reminder.reload.dose_event.taken?
      assert_equal 1, @rx.dose_events.count
    end

    test "an answered dose leaves buttons to correct it, and marks the logged outcome" do
      buttons = lambda do |data|
        callbacks = Callbacks.new(@sofia, @sofia.telegram_chat_id)
        assert callbacks.handle(data)
        callbacks.keyboard&.fetch(:inline_keyboard)&.flatten&.to_h { |button| button.values_at(:callback_data, :text) }
      end

      assert_nil buttons.call("dose:snooze:#{@reminder.id}")
      after_taken = buttons.call("dose:taken:#{@reminder.id}")
      assert_equal [ "dose:taken:#{@reminder.id}", "dose:skipped:#{@reminder.id}" ], after_taken.keys
      assert_equal [ "✅ Taken (logged)", "⏭ Skipped" ], after_taken.values
      assert_equal [ "✅ Taken", "⏭ Skipped (logged)" ], buttons.call("dose:skipped:#{@reminder.id}").values
    end

    test "dose replies use the user's language and escape names" do
      @sofia.update!(locale: "it")
      @rx.update!(family_member: families(:rossi).family_members.create!(name: "Zoe <3"))

      press("dose:taken:#{@reminder.id}")

      assert_match(/Dose presa: Belladonna 30CH per Zoe &lt;3/, last_text)
    end

    test "dose:snooze reschedules the reminder once, however often it is pressed" do
      freeze_time
      due_again = 30.minutes.from_now
      press("dose:snooze:#{@reminder.id}")
      travel 10.minutes
      press("dose:snooze:#{@reminder.id}")

      @reminder.reload
      assert_equal due_again, @reminder.scheduled_at
      assert_nil @reminder.delivered_at
      assert_includes last_text, due_again.strftime("%H:%M")
    end

    test "dose:snooze is refused once the dose is recorded" do
      @reminder.record_outcome!(status: "taken", user: @sofia, source: :web)
      press("dose:snooze:#{@reminder.id}")

      assert @reminder.reload.delivered?
      assert_match(/already logged/, last_text)
    end

    test "dose buttons change nothing once the prescription is cancelled" do
      @rx.update!(status: :cancelled)

      assert_no_difference -> { DoseEvent.count } do
        %w[taken skipped snooze].each { |action| press("dose:#{action}:#{@reminder.id}") }
      end

      assert @reminder.reload.delivered?
      assert_match(/cancelled/, last_text)
    end

    test "doses of another family are ignored without a reply" do
      foreign_rx = Prescription.create!(
        family: families(:bianchi), remedy: remedies(:bianchi_arnica), user: users(:luigi),
        granules_per_dose: 3, doses_per_day: 1, days: 3
      )
      foreign_reminder = foreign_rx.reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)

      %w[taken skipped snooze].each { |action| refute press("dose:#{action}:#{foreign_reminder.id}") }

      assert_empty @sent
      assert_nil foreign_reminder.reload.dose_event
      assert foreign_reminder.delivered?
    end

    test "malformed dose data is ignored without a reply" do
      [ "dose:", "dose:taken:", "dose:taken:#{@reminder.id}x", "dose:taken:#{@reminder.id}\n",
        "dose:eaten:#{@reminder.id}", "dose:taken:0", "dose:taken:#{"9" * 40}" ].each do |data|
        refute press(data), "#{data.inspect} must not be handled"
      end

      assert_empty @sent
      assert_nil @reminder.reload.dose_event
    end

    private

    def press(data)
      Callbacks.new(User.find(@sofia.id), @sofia.telegram_chat_id).handle(data)
    end

    def last_text
      @sent.last[:text]
    end
  end
end
