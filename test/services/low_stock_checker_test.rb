require "test_helper"

class LowStockCheckerTest < ActiveSupport::TestCase
  setup do
    @sent = []
    TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
    TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
      Thread.current[:_lsc_sent] ||= []
      Thread.current[:_lsc_sent] << args
    end
    Thread.current[:_lsc_sent] = @sent
  end

  teardown do
    TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    Thread.current[:_lsc_sent] = nil
  end

  test "notifies only telegram-linked family users when a remedy is low" do
    # nux_vomica is 12/80 = 15%, below rossi's 20% threshold.
    LowStockChecker.new(remedies(:nux_vomica)).check!

    assert_equal 1, @sent.length, "should message exactly the one telegram-linked rossi user (sofia)"
    assert_equal users(:sofia).telegram_chat_id, @sent.first[:chat_id]
    assert_match(/Nux Vomica/, @sent.first[:text])
  end

  test "alerts each member in their own language and points to the shopping list" do
    users(:sofia).update!(locale: "it")
    users(:marco).update!(telegram_chat_id: "67890")

    LowStockChecker.new(remedies(:nux_vomica)).check!

    texts = @sent.to_h { |message| [ message[:chat_id], message[:text] ] }
    assert_match(/12 granuli rimasti \(15%\).*lista della spesa/m, texts["12345"])
    assert_match(/12 granules remaining \(15%\).*shopping list/m, texts["67890"])
  end

  test "sends nothing when the remedy is above the low-stock threshold" do
    # bianchi_arnica is 80/80 = 100%.
    LowStockChecker.new(remedies(:bianchi_arnica)).check!
    assert_empty @sent
  end

  test "HTML-escapes the remedy name for Telegram HTML parse mode" do
    remedy = families(:rossi).remedies.create!(
      name: "Calc & <Phos>", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 1
    )
    LowStockChecker.new(remedy).check!

    assert_equal 1, @sent.length
    assert_includes @sent.first[:text], "Calc &amp; &lt;Phos&gt;"
    refute_includes @sent.first[:text], "<Phos>"
  end

  test "sends nothing when a low remedy's family has no telegram-linked users" do
    # bianchi's only user (luigi) is not telegram-linked.
    remedy = families(:bianchi).remedies.create!(
      name: "LowBianchi", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 1
    )
    LowStockChecker.new(remedy).check!
    assert_empty @sent
  end

  test "a second check within the 24h cooldown sends nothing more" do
    remedy = remedies(:nux_vomica)
    LowStockChecker.new(remedy).check!
    assert_equal 1, @sent.length

    LowStockChecker.new(remedy.reload).check!
    assert_equal 1, @sent.length, "must not re-alert within the cooldown window"
    assert remedy.last_low_stock_alert_at.present?
  end

  test "re-alerts once the 24h cooldown has elapsed" do
    remedy = remedies(:nux_vomica)
    LowStockChecker.new(remedy).check!
    assert_equal 1, @sent.length

    travel 25.hours do
      LowStockChecker.new(remedy.reload).check!
    end

    assert_equal 2, @sent.length, "must re-alert once the cooldown has expired"
  end

  test "recovering above threshold resets the cooldown so a fresh drop alerts immediately" do
    remedy = remedies(:nux_vomica) # 12/80 = 15%, below rossi's 20% threshold
    LowStockChecker.new(remedy).check!
    assert_equal 1, @sent.length
    assert remedy.reload.last_low_stock_alert_at.present?

    remedy.update!(remaining_granules: 80) # 100%, back above threshold
    LowStockChecker.check_after_change(remedy)
    assert_equal 1, @sent.length, "no alert while above threshold"
    assert_nil remedy.reload.last_low_stock_alert_at, "recovery must clear the cooldown"

    remedy.update!(remaining_granules: 12) # drop below threshold again, still within 24h
    LowStockChecker.check_after_change(remedy)
    assert_equal 2, @sent.length, "a fresh drop after recovery must alert immediately, not wait out the old cooldown"
  end

  test "a lost compare-and-swap (concurrent claim) sends nothing" do
    remedy = remedies(:nux_vomica)
    fake_relation = Object.new
    fake_relation.define_singleton_method(:where) { |*_args| fake_relation }
    fake_relation.define_singleton_method(:update_all) { |*_args| 0 } # simulates another process winning the race

    Remedy.define_singleton_method(:where) { |*_args| fake_relation }
    begin
      LowStockChecker.new(remedy).check!
    ensure
      Remedy.singleton_class.send(:remove_method, :where)
    end

    assert_empty @sent, "must not notify when the CAS update_all matched zero rows"
  end
end
