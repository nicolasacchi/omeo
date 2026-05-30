require "test_helper"

class TelegramNotifierTest < ActiveSupport::TestCase
  test "escape_html escapes only the three Telegram-significant characters" do
    assert_equal "a &amp; b &lt;c&gt;", TelegramNotifier.escape_html("a & b <c>")
  end

  test "escape_html leaves apostrophes intact (Telegram has no numeric-entity support)" do
    assert_equal "it's a 30% match", TelegramNotifier.escape_html("it's a 30% match")
  end

  test "send_message logs and swallows API errors instead of raising" do
    with_failing_api(:send_message) do
      io = capture_log do
        assert_nothing_raised { TelegramNotifier.send_message(chat_id: "1", text: "hi") }
      end
      assert_match(/send_message failed/, io)
    end
  end

  test "send_chat_action swallows API errors instead of raising" do
    with_failing_api(:send_chat_action) do
      assert_nothing_raised { TelegramNotifier.send_chat_action(chat_id: "1") }
    end
  end

  private

  def with_failing_api(method_name)
    fake = Object.new
    fake.define_singleton_method(method_name) { |*_args, **_kwargs| raise "boom" }
    TelegramNotifier.singleton_class.define_method(:_orig_api, TelegramNotifier.method(:api))
    TelegramNotifier.singleton_class.define_method(:api) { fake }
    yield
  ensure
    TelegramNotifier.singleton_class.define_method(:api, TelegramNotifier.method(:_orig_api))
  end

  def capture_log
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = original
  end
end
