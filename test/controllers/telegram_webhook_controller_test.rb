require "test_helper"

class TelegramWebhookControllerTest < ActionDispatch::IntegrationTest
  SECRET = "s3cr3t-webhook-token"

  setup do
    @original_secret = ENV["TELEGRAM_WEBHOOK_SECRET"]
    ENV["TELEGRAM_WEBHOOK_SECRET"] = SECRET

    # MemoryStore so the per-user/photo/link rate limiters can actually count
    # (the test env default is null_store).
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    Rails.cache.clear

    @sent = []
    TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
    TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
      Thread.current[:_webhook_sent] ||= []
      Thread.current[:_webhook_sent] << args
    end
    Thread.current[:_webhook_sent] = @sent

    # Stub the Bot API so callback handling (answer_callback_query) never makes a
    # real HTTP call.
    @fake_api = Object.new
    def @fake_api.answer_callback_query(**_); end
    TelegramNotifier.singleton_class.define_method(:_orig_api, TelegramNotifier.method(:api))
    fake = @fake_api
    TelegramNotifier.singleton_class.define_method(:api) { fake }
  end

  teardown do
    TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    TelegramNotifier.singleton_class.define_method(:api, TelegramNotifier.method(:_orig_api))
    Thread.current[:_webhook_sent] = nil
    Rails.cache = @original_cache
    ENV["TELEGRAM_WEBHOOK_SECRET"] = @original_secret
  end

  test "rejects request when secret env var is blank" do
    ENV["TELEGRAM_WEBHOOK_SECRET"] = nil
    post "/telegram/webhook",
         params: valid_update_json,
         headers: json_headers("anything")
    assert_response :forbidden
  end

  test "rejects request with wrong secret" do
    post "/telegram/webhook", params: valid_update_json, headers: json_headers("wrong")
    assert_response :forbidden
  end

  test "rejects malformed JSON with bad request" do
    post "/telegram/webhook", params: "{not valid", headers: json_headers(SECRET)
    assert_response :bad_request
  end

  test "rejects oversized body" do
    oversized = "{\"x\":\"" + ("a" * (2 * 1024 * 1024)) + "\"}"
    post "/telegram/webhook", params: oversized, headers: json_headers(SECRET)
    assert_response :bad_request
  end

  test "accepts valid update with correct secret" do
    post "/telegram/webhook", params: valid_update_json, headers: json_headers(SECRET)
    assert_response :ok
  end

  # --- /link account binding (the bot's auth bridge) ---

  test "valid /link token binds the chat to the user and clears the token" do
    user = User.create!(email: "linkme@test.com", password: "password123", family: families(:rossi))
    user.update!(telegram_link_token: "goodtoken123")

    post_message(chat_id: 555_001, text: "/link goodtoken123")

    assert_response :ok
    user.reload
    assert_equal "555001", user.telegram_chat_id
    assert_nil user.telegram_link_token
    assert_match(/linked/i, last_sent_text)
  end

  test "re-linking a chat already bound to another user moves the binding" do
    chat = "999111"
    prior = User.create!(email: "prior@test.com", password: "password123", family: families(:rossi), telegram_chat_id: chat)
    newcomer = User.create!(email: "newcomer@test.com", password: "password123", family: families(:bianchi))
    newcomer.update!(telegram_link_token: "movetoken123")

    post_message(chat_id: chat, text: "/link movetoken123")

    assert_response :ok
    assert_nil prior.reload.telegram_chat_id, "prior owner must be released so one chat_id maps to one user"
    assert_equal chat, newcomer.reload.telegram_chat_id
  end

  test "blank, bare, oversized, and unknown /link tokens bind nothing" do
    user = User.create!(email: "noлink@test.com".tr("л", "l"), password: "password123", family: families(:rossi))
    user.update!(telegram_link_token: "goodtoken123")

    [ "/link", "/link   ", "/link " + ("x" * 65), "/link wrongtoken" ].each do |text|
      post_message(chat_id: 555_002, text: text)
      assert_response :ok
      user.reload
      assert_nil user.telegram_chat_id, "no chat should be bound for #{text.inspect}"
      assert_equal "goodtoken123", user.telegram_link_token, "token must remain unused for #{text.inspect}"
    end
  end

  # --- unlinked-chat flood throttle (S4) ---

  test "unknown chat_id is throttled after 10 messages: the 11th gets no reply and still returns ok" do
    chat_id = "777001"
    10.times do |i|
      post_message(chat_id: chat_id, text: "hello #{i}")
      assert_response :ok
    end
    assert_equal 10, Thread.current[:_webhook_sent].size

    post_message(chat_id: chat_id, text: "hello 11")
    assert_response :ok
    assert_equal 10, Thread.current[:_webhook_sent].size,
      "11th message must be dropped silently (no outbound reply) once throttled"
  end

  test "/start shares the unlinked-chat throttle budget with the unlinked-reply branch" do
    chat_id = "777002"
    5.times { post_message(chat_id: chat_id, text: "/start") }
    5.times { |i| post_message(chat_id: chat_id, text: "random #{i}") }
    assert_equal 10, Thread.current[:_webhook_sent].size

    post_message(chat_id: chat_id, text: "/start")
    assert_response :ok
    assert_equal 10, Thread.current[:_webhook_sent].size,
      "the 11th hit (a /start) must be dropped once the shared budget is exhausted"
  end

  # --- callback query whitelist ---

  test "unknown callback data mutates no pending state" do
    conv = users(:sofia).telegram_conversations.create!(
      chat_id: users(:sofia).telegram_chat_id, flow: "ai_chat",
      state: { "pending_prescription" => { "remedy_id" => 1 } }, expires_at: 30.minutes.from_now
    )

    post_callback(chat_id: users(:sofia).telegram_chat_id, data: "drop_everything")

    assert_response :ok
    assert_equal({ "remedy_id" => 1 }, conv.reload.state_data["pending_prescription"])
  end

  test "cancel_prescription callback clears pending only for the acting user" do
    sofia_conv = users(:sofia).telegram_conversations.create!(
      chat_id: users(:sofia).telegram_chat_id, flow: "ai_chat",
      state: { "pending_prescription" => { "remedy_id" => 1 } }, expires_at: 30.minutes.from_now
    )
    luigi = users(:luigi)
    luigi.update!(telegram_chat_id: "67890")
    luigi_conv = luigi.telegram_conversations.create!(
      chat_id: luigi.telegram_chat_id, flow: "ai_chat",
      state: { "pending_prescription" => { "remedy_id" => 9 } }, expires_at: 30.minutes.from_now
    )

    post_callback(chat_id: users(:sofia).telegram_chat_id, data: "cancel_prescription")

    assert_response :ok
    assert_nil sofia_conv.reload.state_data["pending_prescription"]
    assert_equal({ "remedy_id" => 9 }, luigi_conv.reload.state_data["pending_prescription"]) # untouched
  end

  # --- cancel_adjustment / confirm_adjustment: extended whitelist entries ---

  test "cancel_adjustment callback clears pending adjustment only for the acting user" do
    sofia_conv = users(:sofia).telegram_conversations.create!(
      chat_id: users(:sofia).telegram_chat_id, flow: "ai_chat",
      state: { "pending_adjustment" => { "remedy_id" => 1 } }, expires_at: 30.minutes.from_now
    )
    luigi = users(:luigi)
    luigi.update!(telegram_chat_id: "67899")
    luigi_conv = luigi.telegram_conversations.create!(
      chat_id: luigi.telegram_chat_id, flow: "ai_chat",
      state: { "pending_adjustment" => { "remedy_id" => 9 } }, expires_at: 30.minutes.from_now
    )

    post_callback(chat_id: users(:sofia).telegram_chat_id, data: "cancel_adjustment")

    assert_response :ok
    assert_nil sofia_conv.reload.state_data["pending_adjustment"]
    assert_equal({ "remedy_id" => 9 }, luigi_conv.reload.state_data["pending_adjustment"]) # untouched
    assert_match(/cancelled/i, last_sent_text)
  end

  test "confirm_adjustment callback with nothing pending replies gracefully instead of erroring" do
    post_callback(chat_id: users(:sofia).telegram_chat_id, data: "confirm_adjustment")

    assert_response :ok
    assert_match(/no pending adjustment/i, last_sent_text)
  end

  private

  def json_headers(secret)
    { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => secret }
  end

  def post_message(chat_id:, text:)
    body = {
      update_id: 1,
      message: { message_id: 1, date: Time.current.to_i, chat: { id: chat_id, type: "private" }, text: text }
    }.to_json
    post "/telegram/webhook", params: body, headers: json_headers(SECRET)
  end

  def post_callback(chat_id:, data:)
    body = {
      update_id: 1,
      callback_query: { id: "cb1", data: data, message: { message_id: 1, chat: { id: chat_id, type: "private" } } }
    }.to_json
    post "/telegram/webhook", params: body, headers: json_headers(SECRET)
  end

  def last_sent_text
    Thread.current[:_webhook_sent].last[:text]
  end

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
