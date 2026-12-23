require "test_helper"

module Telegram
  class CallbacksTest < ActiveSupport::TestCase
    setup do
      @sent = sent = []
      TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
      TelegramNotifier.singleton_class.define_method(:send_message) { |**args| sent << args; true }

      @sofia = users(:sofia)
      @scan = scan_sessions(:pending_scan) # two items, neither in inventory
      @rx = Prescription.create!(
        family: families(:rossi), remedy: remedies(:belladonna), user: @sofia,
        granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
      )
      @reminder = @rx.reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)
    end

    teardown do
      TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    end

    test "scan:new merges only what the inventory does not have yet" do
      add_belladonna_item(@scan)

      assert_no_difference -> { remedies(:belladonna).reload.remaining_granules } do
        assert_difference -> { families(:rossi).remedies.count }, 2 do
          assert press("scan:new:#{@scan.id}")
        end
      end

      assert @scan.reload.confirmed?
      assert_match(/2 tubes added/, last_text)
    end

    test "scan:new with nothing new confirms the scan and says nothing was added" do
      @scan.scan_items.destroy_all
      add_belladonna_item(@scan)

      assert_no_difference -> { remedies(:belladonna).reload.remaining_granules } do
        press("scan:new:#{@scan.id}")
      end

      assert @scan.reload.confirmed?
      assert_match(/Nothing was added/, last_text)
    end

    test "scan:add merges everything, and a double press does not add it twice" do
      add_belladonna_item(@scan)

      assert_difference -> { remedies(:belladonna).reload.remaining_granules }, 80 do
        2.times { press("scan:add:#{@scan.id}") }
      end

      assert_match(/3 tubes added/, @sent.first[:text])
      assert_match(/already added/, last_text)
    end

    test "confirming says how many unclear tubes stayed out, and keeps them on the scan" do
      unclear = @scan.scan_items.create!(remedy_name: "Sulphur", scale: "CH", unclear: true)

      assert_difference -> { families(:rossi).remedies.count }, 2 do
        press("scan:add:#{@scan.id}")
      end

      assert_match(/2 tubes added/, last_text)
      assert_match(/1 unclear tube was not added/, last_text)
      assert_equal [ unclear ], @scan.reload.unclear_items
    end

    test "confirming a scan with only unclear tubes says nothing was added" do
      @scan.scan_items.destroy_all
      2.times { @scan.scan_items.create!(remedy_name: "?", unclear: true) }

      assert_no_difference -> { families(:rossi).remedies.count } do
        press("scan:add:#{@scan.id}")
      end

      assert @scan.reload.confirmed?
      assert_match(/Nothing was added.*2 unclear tubes were not added/m, last_text)
    end

    test "scan:cancel discards a pending scan and a later add changes nothing" do
      press("scan:cancel:#{@scan.id}")
      assert @scan.reload.cancelled?

      assert_no_difference -> { families(:rossi).remedies.count } do
        press("scan:add:#{@scan.id}")
      end
      assert @scan.reload.cancelled?
      assert_match(/already discarded/, last_text)
    end

    test "scan:cancel cannot undo a confirmed scan" do
      @scan.update!(status: :confirmed)
      press("scan:cancel:#{@scan.id}")

      assert @scan.reload.confirmed?
      assert_match(/already added/, last_text)
    end

    test "a processed scan drops its own correction conversation and no other" do
      other_scan = families(:rossi).scan_sessions.create!(user: @sofia, source: :telegram, status: :processing)
      own = scan_conversation(@scan)
      other = scan_conversation(other_scan)

      press("scan:add:#{@scan.id}")

      refute TelegramConversation.exists?(own.id)
      assert TelegramConversation.exists?(other.id)
    end

    test "a scan that is being analyzed again keeps its status and conversation" do
      @scan.update!(status: :processing)
      conversation = scan_conversation(@scan)

      %w[add cancel].each { |action| press("scan:#{action}:#{@scan.id}") }

      assert @scan.reload.processing?
      assert TelegramConversation.exists?(conversation.id)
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

    test "records of another family are ignored without a reply" do
      foreign_scan = scan_sessions(:bianchi_scan)
      foreign_rx = Prescription.create!(
        family: families(:bianchi), remedy: remedies(:bianchi_arnica), user: users(:luigi),
        granules_per_dose: 3, doses_per_day: 1, days: 3
      )
      foreign_reminder = foreign_rx.reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)

      %w[new add cancel].each { |action| refute press("scan:#{action}:#{foreign_scan.id}") }
      %w[taken skipped snooze].each { |action| refute press("dose:#{action}:#{foreign_reminder.id}") }

      assert_empty @sent
      assert foreign_scan.reload.pending_review?
      assert_nil foreign_reminder.reload.dose_event
      assert foreign_reminder.delivered?
    end

    test "malformed or unknown data is ignored without a reply" do
      [ "", "scan", "scan:add:", "scan:add:#{@scan.id}x", "scan:add:#{@scan.id}\n", "scan:delete:#{@scan.id}",
        "dose:eaten:#{@reminder.id}", "dose:taken:0", "dose:taken:#{"9" * 40}" ].each do |data|
        refute press(data), "#{data.inspect} must not be handled"
      end

      assert_empty @sent
      assert @scan.reload.pending_review?
      assert_nil @reminder.reload.dose_event
    end

    private

    def press(data)
      Callbacks.new(User.find(@sofia.id), @sofia.telegram_chat_id).handle(data)
    end

    def last_text
      @sent.last[:text]
    end

    def add_belladonna_item(scan)
      scan.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH", confidence: 0.9, estimated_granules: 80)
    end

    def scan_conversation(scan)
      @sofia.telegram_conversations.create!(
        chat_id: @sofia.telegram_chat_id, flow: "scan_correction", scan_session_id: scan.id,
        state: { "scan_session_id" => scan.id }, expires_at: 30.minutes.from_now
      )
    end
  end
end
