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

  test "an error page from Telegram never puts the bot token in the error or the log" do
    api = TelegramNotifier::Api.new("123456:secret-token")
    page = ->(_env) { [ 502, { "content-type" => "text/html" }, "<h1>Bad Gateway</h1>" ] }
    api.define_singleton_method(:connection) do
      @connection ||= Faraday.new(url: url) do |f|
        f.request :url_encoded
        f.adapter(:test) { |stub| stub.post("/bot123456:secret-token/sendMessage", &page) }
      end
    end

    error = assert_raises(Telegram::Bot::Exceptions::ResponseError) { api.send_message(chat_id: "1", text: "hi") }
    assert_no_match(/secret-token/, error.full_message)
    assert_match(/502/, error.message)
    assert_equal 502, error.error_code

    previous = TelegramNotifier.instance_variable_get(:@api)
    TelegramNotifier.instance_variable_set(:@api, api)
    log = capture_log { assert_not TelegramNotifier.send_message(chat_id: "1", text: "hi") }
    assert_match(/send_message failed.*502/, log)
    assert_no_match(/secret-token/, log)
  ensure
    TelegramNotifier.instance_variable_set(:@api, previous)
  end

  test "send_chat_action swallows API errors instead of raising" do
    with_failing_api(:send_chat_action) do
      assert_nothing_raised { TelegramNotifier.send_chat_action(chat_id: "1") }
    end
  end

  test "a text of exactly the maximum length is sent as one message" do
    sent = capture_messages { assert TelegramNotifier.send_message(chat_id: "1", text: "a" * 4000) }
    assert_equal [ 4000 ], sent.map { |m| m[:text].length }
  end

  test "one long line is cut hard, with the buttons only on the last message" do
    keyboard = { inline_keyboard: [ [ { text: "OK", callback_data: "ok" } ] ] }
    sent = capture_messages do
      assert TelegramNotifier.send_message(chat_id: "1", text: "a" * 4001, reply_markup: keyboard)
    end

    assert_equal [ 4000, 1 ], sent.map { |m| m[:text].length }
    assert_nil sent.first[:reply_markup]
    assert_equal keyboard, sent.last[:reply_markup]
  end

  test "a long text is split between lines and loses none of them" do
    text = Array.new(100) { |i| "#{i} ".ljust(99, "x") }.join("\n")
    sent = capture_messages { TelegramNotifier.send_message(chat_id: "1", text: text) }.map { |m| m[:text] }

    assert_operator sent.size, :>, 1
    assert sent.all? { |chunk| chunk.length <= 4000 }
    assert_equal text, sent.join("\n")
  end

  test "a first line of exactly the maximum length is kept whole" do
    sent = capture_messages { TelegramNotifier.send_message(chat_id: "1", text: "#{"a" * 4000}\nb") }
    assert_equal [ "a" * 4000, "b" ], sent.map { |m| m[:text] }
  end

  test "a hard cut never splits an HTML entity" do
    sent = capture_messages { TelegramNotifier.send_message(chat_id: "1", text: "#{"a" * 3998}&amp;bbb") }
    assert_equal [ "a" * 3998, "&amp;bbb" ], sent.map { |m| m[:text] }
  end

  test "returns false and sends no buttons when part of a long text is rejected" do
    sent = capture_messages(fail_on: 1) do
      refute TelegramNotifier.send_message(chat_id: "1", text: "a" * 8001, reply_markup: { inline_keyboard: [] })
    end
    assert_equal 2, sent.size
    assert sent.none? { |m| m.key?(:reply_markup) }
  end

  test "replace_keyboard swallows API errors instead of raising" do
    with_failing_api(:edit_message_reply_markup) do
      assert_nothing_raised { TelegramNotifier.replace_keyboard(chat_id: "1", message_id: 2) }
    end
  end

  private

  # Collects the messages handed to the Bot API; the one at index +fail_on+ is rejected.
  def capture_messages(fail_on: nil)
    sent = []
    fake = Object.new
    fake.define_singleton_method(:send_message) do |params|
      sent << params
      raise "rejected" if fail_on == sent.size - 1
    end
    with_api(fake) { yield }
    sent
  end

  def with_failing_api(method_name, &block)
    fake = Object.new
    fake.define_singleton_method(method_name) { |*_args, **_kwargs| raise "boom" }
    with_api(fake, &block)
  end

  def with_api(fake)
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
