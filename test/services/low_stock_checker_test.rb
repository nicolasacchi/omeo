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

  test "sends nothing when the remedy is above the low-stock threshold" do
    # bianchi_arnica is 80/80 = 100%.
    LowStockChecker.new(remedies(:bianchi_arnica)).check!
    assert_empty @sent
  end
end
