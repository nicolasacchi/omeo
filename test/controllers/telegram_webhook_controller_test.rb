require "test_helper"

class TelegramWebhookControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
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

    # Stub the Bot API so callback handling (answer_callback_query, removing the
    # pressed buttons) never makes a real HTTP call.
    @fake_api = Object.new
    def @fake_api.answer_callback_query(**_); end
    @edits = edits = []
    @fake_api.define_singleton_method(:edit_message_reply_markup) { |**args| edits << args }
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
      state: { "pending_prescription" => { "id" => "1f2e3d4c", "remedy_id" => 1 } }, expires_at: 30.minutes.from_now
    )
    luigi = users(:luigi)
    luigi.update!(telegram_chat_id: "67890")
    luigi_conv = luigi.telegram_conversations.create!(
      chat_id: luigi.telegram_chat_id, flow: "ai_chat",
      state: { "pending_prescription" => { "id" => "1f2e3d4c", "remedy_id" => 9 } }, expires_at: 30.minutes.from_now
    )

    post_callback(chat_id: users(:sofia).telegram_chat_id, data: "cancel_prescription:1f2e3d4c")

    assert_response :ok
    assert_nil sofia_conv.reload.state_data["pending_prescription"]
    assert_equal 9, luigi_conv.reload.state_data["pending_prescription"]["remedy_id"] # untouched
  end

  # --- cancel_adjustment / confirm_adjustment: extended whitelist entries ---

  test "cancel_adjustment callback clears pending adjustment only for the acting user" do
    sofia_conv = users(:sofia).telegram_conversations.create!(
      chat_id: users(:sofia).telegram_chat_id, flow: "ai_chat",
      state: { "pending_adjustment" => { "id" => "1f2e3d4c", "remedy_id" => 1 } }, expires_at: 30.minutes.from_now
    )
    luigi = users(:luigi)
    luigi.update!(telegram_chat_id: "67899")
    luigi_conv = luigi.telegram_conversations.create!(
      chat_id: luigi.telegram_chat_id, flow: "ai_chat",
      state: { "pending_adjustment" => { "id" => "1f2e3d4c", "remedy_id" => 9 } }, expires_at: 30.minutes.from_now
    )

    post_callback(chat_id: users(:sofia).telegram_chat_id, data: "cancel_adjustment:1f2e3d4c")

    assert_response :ok
    assert_nil sofia_conv.reload.state_data["pending_adjustment"]
    assert_equal 9, luigi_conv.reload.state_data["pending_adjustment"]["remedy_id"] # untouched
    assert_match(/cancelled/i, last_sent_text)
  end

  test "a button from before proposals had an id answers expired and is removed" do
    post_callback(chat_id: "12345", data: "confirm_adjustment", message_id: 42)

    assert_response :ok
    assert_match(/expired/, last_sent_text)
    assert_equal [ { chat_id: "12345", message_id: 42, reply_markup: { inline_keyboard: [] } } ], @edits
  end

  test "a dose answer leaves the buttons, so that a wrong tap can be corrected" do
    rx = prescriptions(:active_belladonna)
    reminder = rx.reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)

    post_callback(chat_id: "12345", data: "dose:taken:#{reminder.id}")
    assert_equal [ "dose:taken:#{reminder.id}", "dose:skipped:#{reminder.id}" ],
      @edits.last[:reply_markup][:inline_keyboard].flatten.pluck(:callback_data)

    post_callback(chat_id: "12345", data: "dose:skipped:#{reminder.id}")
    assert rx.dose_events.sole.skipped?
  end

  test "a handled press removes the buttons from the pressed message" do
    scan = scan_sessions(:pending_scan)
    post_callback(chat_id: "12345", data: "scan:cancel:#{scan.id}", message_id: 42)

    assert scan.reload.cancelled?
    assert_equal [ { chat_id: "12345", message_id: 42, reply_markup: { inline_keyboard: [] } } ], @edits
  end

  test "an ignored press leaves the message alone and gets no reply" do
    post_callback(chat_id: "12345", data: "scan:cancel:#{scan_sessions(:bianchi_scan).id}")

    assert_response :ok
    assert_empty @edits
    assert_empty @sent
  end

  test "failing to remove the buttons does not fail the press" do
    @fake_api.define_singleton_method(:edit_message_reply_markup) { |**_| raise "message is too old" }
    scan = scan_sessions(:pending_scan)
    post_callback(chat_id: "12345", data: "scan:cancel:#{scan.id}")

    assert_response :ok
    assert scan.reload.cancelled?
    assert_equal 1, @sent.size
  end

  # --- duplicate updates ---

  test "an update delivered twice is processed once, different updates both are" do
    with_router_spy do |received|
      2.times { post_message(chat_id: "12345", text: "ciao", update_id: 500) }
      assert_response :ok
      assert_equal [ "ciao" ], received

      post_message(chat_id: "12345", text: "ciao", update_id: 501)
      assert_equal [ "ciao", "ciao" ], received
    end
  end

  test "updates without an id are always processed" do
    with_router_spy do |received|
      2.times { post_message(chat_id: "12345", text: "ciao", update_id: nil) }
      assert_equal 2, received.size
    end
  end

  test "no message is dropped when the cache cannot store" do
    broken = ActiveSupport::Cache::MemoryStore.new
    broken.define_singleton_method(:write) { |*_args, **_opts| false } # what Solid Cache returns when its write fails
    raising = ActiveSupport::Cache::MemoryStore.new
    raising.define_singleton_method(:write) { |*_args, **_opts| raise "cache down" }

    [ ActiveSupport::Cache::NullStore.new, broken, raising ].each_with_index do |store, index|
      Rails.cache = store
      with_router_spy do |received|
        2.times { post_message(chat_id: "12345", text: "ciao", update_id: 600 + index) }
        assert_equal 2, received.size
      end
    end
  end

  # --- messages without text ---

  test "an image sent as a file starts a scan with that file" do
    document = { file_id: "doc-1", mime_type: "image/png", file_size: 15.megabytes }

    assert_difference -> { families(:rossi).scan_sessions.count }, 1 do
      post_message(chat_id: "12345", document: document)
    end

    scan = families(:rossi).scan_sessions.order(:id).last
    assert_enqueued_with(job: ProcessScanJob, args: [ scan.id, { telegram_file_id: "doc-1" } ])
  end

  test "a photo starts a scan with its largest size" do
    post_message(chat_id: "12345", photo: [ { file_id: "small" }, { file_id: "large" } ], caption: "la mia scatola")

    scan = families(:rossi).scan_sessions.order(:id).last
    assert_enqueued_with(job: ProcessScanJob, args: [ scan.id, { telegram_file_id: "large" } ])
  end

  test "every photo of an album keeps the conversation its result is sent through" do
    assert_enqueued_jobs 10, only: ProcessScanJob do
      10.times { |i| post_message(chat_id: "12345", photo: [ { file_id: "photo-#{i}" } ], media_group_id: "album") }
    end

    scans = families(:rossi).scan_sessions.telegram
    assert_equal 10, scans.count
    assert_equal scans.ids.sort, users(:sofia).telegram_conversations.where(flow: "scan_correction").pluck(:scan_session_id).sort
  end

  test "a new photo closes the correction of one already reviewed, but not its buttons" do
    post_message(chat_id: "12345", photo: [ { file_id: "first" } ])
    reviewed = users(:sofia).telegram_conversations.sole
    reviewed.update_state!("step" => "review")
    reviewed.scan_session.pending_review!

    post_message(chat_id: "12345", photo: [ { file_id: "second" } ])

    refute TelegramConversation.exists?(reviewed.id)
    assert reviewed.scan_session.reload.pending_review?
    assert_equal 1, users(:sofia).telegram_conversations.count
  end

  test "messages we cannot read get a localized hint and never reach the router" do
    users(:sofia).update!(locale: "it")

    with_router_spy do |received|
      [
        { sticker: { file_id: "s" } },
        { voice: { file_id: "v" } },
        { document: { file_id: "d", mime_type: "application/pdf", file_size: 10 } },
        { document: { file_id: "d", mime_type: "image/png", file_size: 15.megabytes + 1 } }
      ].each_with_index do |content, index|
        assert_no_enqueued_jobs { post_message(chat_id: "12345", **content) }
        assert_equal index + 1, @sent.size
        assert_match(/solo testo e foto/, last_sent_text)
      end
      assert_empty received
    end
  end

  private

  def with_router_spy
    original = Telegram::AiRouter.instance_method(:process)
    received = []
    Telegram::AiRouter.define_method(:process) { |text| received << text }
    yield received
  ensure
    Telegram::AiRouter.define_method(:process, original)
  end

  def next_update_id
    @update_id = (@update_id || 0) + 1
  end

  def json_headers(secret)
    { "Content-Type" => "application/json", "X-Telegram-Bot-Api-Secret-Token" => secret }
  end

  def post_message(chat_id:, update_id: next_update_id, **content)
    body = {
      update_id: update_id,
      message: { message_id: 1, date: Time.current.to_i, chat: { id: chat_id, type: "private" }, **content }
    }.to_json
    post "/telegram/webhook", params: body, headers: json_headers(SECRET)
  end

  def post_callback(chat_id:, data:, message_id: 1)
    body = {
      update_id: next_update_id,
      callback_query: { id: "cb1", data: data, message: { message_id: message_id, chat: { id: chat_id, type: "private" } } }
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
