require "test_helper"

class TelegramWebhookControllerTest < ActionDispatch::IntegrationTest
  SECRET = "s3cr3t-webhook-token"

  setup do
    @original_secret = ENV["TELEGRAM_WEBHOOK_SECRET"]
    ENV["TELEGRAM_WEBHOOK_SECRET"] = SECRET

    @sent = []
    TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
    TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
      Thread.current[:_webhook_sent] ||= []
      Thread.current[:_webhook_sent] << args
    end
    Thread.current[:_webhook_sent] = @sent
  end

  teardown do
    TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    Thread.current[:_webhook_sent] = nil
    ENV["TELEGRAM_WEBHOOK_SECRET"] = @original_secret
  end

  test "rejects request when secret env var is blank" do
    ENV["TELEGRAM_WEBHOOK_SECRET"] = nil
    post "/telegram/webhook",
         params: valid_update_json,
         headers: { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => "anything" }
    assert_response :forbidden
  end

  test "rejects request with wrong secret" do
    post "/telegram/webhook",
         params: valid_update_json,
         headers: { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => "wrong" }
    assert_response :forbidden
  end

  test "rejects malformed JSON with bad request" do
    post "/telegram/webhook",
         params: "{not valid",
         headers: { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => SECRET }
    assert_response :bad_request
  end

  test "rejects oversized body" do
    oversized = "{\"x\":\"" + ("a" * (2 * 1024 * 1024)) + "\"}"
    post "/telegram/webhook",
         params: oversized,
         headers: { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => SECRET }
    assert_response :bad_request
  end

  test "accepts valid update with correct secret" do
    post "/telegram/webhook",
         params: valid_update_json,
         headers: { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => SECRET }
    assert_response :ok
  end

  private

  def valid_update_json
    {
      update_id: 1,
      message: {
        message_id: 1,
        date: Time.current.to_i,
        chat: { id: 999_999_999, type: "private" },
        from: { id: 999_999_999, is_bot: false, first_name: "Test" },
        text: "hello"
      }
    }.to_json
  end
end
