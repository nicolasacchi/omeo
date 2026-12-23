require "test_helper"
require "api_test_helper"

class Api::V1::AskTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new

    @original_send = TelegramNotifier.method(:send_message)
    stub_telegram { |**| raise "the API must not write to Telegram" }

    @original_chat = Telegram::LlmClient.instance_method(:chat)
    @prompts = []
  end

  teardown do
    Telegram::LlmClient.define_method(:chat, @original_chat)
    TelegramNotifier.define_singleton_method(:send_message, @original_send)
    Rails.cache = @original_cache
  end

  test "a plain answer carries the reply, the action and the model" do
    ask("ciao", "reply", "text" => "Hello!")

    assert_response :ok
    assert_equal(
      { "replies" => [ { "text" => "Hello!", "choices" => [] } ], "action" => "reply", "model" => "stub/model" }, data
    )
  end

  test "a proposed prescription is created by its choice, once" do
    assert_no_difference -> { Prescription.count } do
      propose
    end
    assert_response :ok
    assert_equal "create_prescription", data["action"]
    assert_equal [ "✅ Confirm", "❌ Cancel" ], data["replies"].sole["choices"].pluck("label")
    confirm = choices.first

    assert_difference -> { Prescription.count }, 1 do
      assert_difference -> { remedies(:belladonna).reload.remaining_granules }, -27 do
        choose(confirm)
        assert_response :ok
        assert_equal [ "replies" ], data.keys
        assert_match(/Prescription created/, reply_text)

        choose(confirm)
        assert_response :ok
        assert_match(/already answered/, reply_text)
      end
    end
    assert_equal users(:marco), Prescription.order(:id).last.user
  end

  test "a proposal can be cancelled by its choice" do
    propose
    confirm, cancel = choices
    choose(cancel)
    assert_equal "Cancelled.", reply_text

    assert_no_difference(-> { Prescription.count }) { choose(confirm) }
  end

  test "the choice of a replaced proposal, or one without an id, changes nothing" do
    propose(days: 1)
    replaced = choices.first
    propose(days: 2)

    assert_no_difference -> { Prescription.count } do
      [ replaced, "confirm_prescription" ].each do |choice|
        choose(choice)
        assert_response :ok
        assert_match(/expired/, reply_text)
        assert_empty choices
      end
    end
  end

  test "a choice made after the stock changed answers with a new proposal" do
    propose
    remedies(:belladonna).update!(remaining_granules: 60)

    assert_no_difference(-> { Prescription.count }) { choose(choices.first) }
    assert_match(%r{stock has changed.*33/80}m, reply_text)

    assert_difference(-> { Prescription.count }, 1) { choose(choices.first) }
  end

  test "a proposal can be confirmed by answering si" do
    propose

    assert_difference -> { Prescription.count }, 1 do
      ask("si", "confirm_prescription")
    end
    assert_equal "confirm_prescription", data["action"]
    assert_match(/Prescription created/, reply_text)
    assert @prompts.last.any? { |m| m[:content].include?("pending_prescription=true") }, "the model must know a proposal is pending"
  end

  test "proposals of the API and of Telegram do not confirm each other" do
    sofia = users(:sofia)
    token = api_token(sofia)
    telegram = Api::ReplyCollector.new
    families(:rossi).remedies.create!(name: "Zincum Fictum", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)

    stub_llm("adjust_inventory", "remedy_name" => "Zincum Fictum", "amount" => -5)
    Telegram::AiRouter.new(sofia, sofia.telegram_chat_id, notifier: telegram).process("spilled 5")
    telegram_confirm = telegram.replies.last[:choices].first[:choice]
    propose(token: token)
    api_confirm = choices.first

    assert_no_difference [ -> { Prescription.count }, -> { InventoryAdjustment.count } ] do
      choose(telegram_confirm, token: token)
      assert_match(/expired/, reply_text)
      ask("yes", "confirm_adjustment", token: token)
      assert_match(/No pending adjustment/, reply_text)

      Telegram::Callbacks.new(sofia, sofia.telegram_chat_id, notifier: telegram).handle(api_confirm)
      assert_match(/expired/, telegram.replies.last[:text])
    end

    assert_difference [ -> { Prescription.count }, -> { InventoryAdjustment.count } ], 1 do
      choose(api_confirm, token: token)
      Telegram::Callbacks.new(sofia, sofia.telegram_chat_id, notifier: telegram).handle(telegram_confirm)
    end
  end

  test "a scan waiting for review in Telegram is neither confirmed nor cancelled by a yes or no here" do
    scan = scan_sessions(:pending_scan)
    conversation = users(:marco).telegram_conversations.create!(
      chat_id: "777", flow: "scan_correction", scan_session: scan,
      state: { "scan_session_id" => scan.id }, expires_at: 30.minutes.from_now
    )

    ask("yes", "confirm_scan")
    assert_match(/No active scan/, reply_text)
    ask("no", "cancel_pending")

    assert scan.reload.pending_review?
    assert TelegramConversation.exists?(conversation.id)
  end

  test "a user cannot confirm the proposal of another one" do
    propose
    confirm = choices.first

    assert_no_difference -> { Prescription.count } do
      choose(confirm, token: api_token(users(:sofia)))
      assert_match(/expired/, reply_text)
    end
    assert_difference(-> { Prescription.count }, 1) { choose(confirm) }
  end

  test "503 when no provider answered" do
    [ :timeout, :error ].each do |failure|
      stub_chat { failure }
      api :post, "/ask", params: { text: "hello" }

      assert_response :service_unavailable
      assert_equal "llm_unavailable", error["code"]
    end
  end

  test "429 over ten questions a minute, without asking the model" do
    10.times { ask("hello", "reply", "text" => "hi") }
    assert_response :ok

    ask("hello", "reply", "text" => "hi")
    assert_response :too_many_requests
    assert_equal "rate_limited", error["code"]
    assert_equal "60", response.headers["Retry-After"]
    assert_equal 10, @prompts.size
  end

  test "422 for a blank, too long or non-text question, without asking the model" do
    stub_llm("reply", "text" => "hi")

    [ nil, "", "  ", "a" * 501, 5, [ "hello" ], { a: 1 } ].each do |text|
      api :post, "/ask", params: { text: text }
      assert_response :unprocessable_entity, text.inspect
      assert_equal "validation_failed", error["code"]
      assert error["details"].key?("text")
    end
    assert_empty @prompts

    api :post, "/ask", params: { text: "a" * 500 }
    assert_response :ok
  end

  test "an unexpected failure is an error, not an apology" do
    stub_chat { raise "boom" }

    raised = assert_raises(RuntimeError) { api :post, "/ask", params: { text: "hello" } }
    assert_equal "boom", raised.message
  end

  test "404 for an unknown choice and for records of another family" do
    foreign = scan_sessions(:bianchi_scan)

    [ "drop_everything", "create_prescription", "scan:delete:1", "scan:add:#{foreign.id}", [ "confirm_prescription" ] ].each do |choice|
      choose(choice)
      assert_response :not_found, choice.inspect
      assert_equal "not_found", error["code"]
    end
    assert foreign.reload.pending_review?
  end

  test "400 without a choice" do
    api :post, "/ask/choice", params: {}
    assert_response :bad_request
    assert_equal "parameter_missing", error["code"]
  end

  test "a read token can neither ask nor choose" do
    token = api_token(access: :read)
    stub_llm("reply", "text" => "hi")

    [ [ "/ask", { text: "hello" } ], [ "/ask/choice", { choice: "confirm_prescription" } ] ].each do |path, params|
      api :post, path, params: params, token: token
      assert_response :forbidden
      assert_equal "read_only_token", error["code"]
    end
    assert_empty @prompts
  end

  test "replies and choices use the user's language" do
    users(:marco).update!(locale: "it")

    propose
    assert_match(/Riepilogo Prescrizione/, reply_text)
    assert_equal [ "✅ Conferma", "❌ Annulla" ], data["replies"].sole["choices"].pluck("label")

    choose(choices.first)
    assert_match(/Prescrizione creata/, reply_text)
  end

  test "names come back as plain text" do
    families(:rossi).remedies.create!(name: "Calc & Phos", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)

    ask("inventory", "show_inventory")
    assert_includes reply_text, "Calc & Phos 30CH: 80/80 granules"
  end

  test "tags are stripped while escaped text survives, unescaped only once" do
    collector = Api::ReplyCollector.new
    collector.send_message(chat_id: nil, text: "<b>Zoe</b> &lt;3 &lt;b&gt; &amp;lt;")

    assert_equal [ { text: "Zoe <3 <b> &lt;", choices: [] } ], collector.replies
  end

  test "doses logged through the API say so" do
    rx = prescriptions(:active_belladonna)

    ask("took it", "record_dose", "remedy_name" => "Belladonna")
    assert rx.dose_events.sole.api?

    reminder = rx.reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)
    choose("dose:skipped:#{reminder.id}")
    assert_response :ok
    assert reminder.reload.dose_event.api?
  end

  test "a confirmed action that empties the stock still alerts Telegram users, once" do
    propose(days: 6) # 65 - 54 = 11 of 80 granules left
    sent = []
    stub_telegram { |**message| sent << message; true }

    choose(choices.first)

    assert_match(/Prescription created/, reply_text)
    assert_equal [ users(:sofia).telegram_chat_id ], sent.pluck(:chat_id)
    assert_match(/Low stock: Belladonna 30CH/, sent.sole[:text])
  end

  private

  def stub_telegram(&block)
    TelegramNotifier.define_singleton_method(:send_message, &block)
  end

  # The block gives the model's answer; the prompts it was sent are recorded.
  def stub_chat(&answer)
    prompts = @prompts
    Telegram::LlmClient.define_method(:chat) do |messages|
      prompts << messages
      @answered_by = "stub/model"
      answer.call
    end
  end

  def stub_llm(action, params = {})
    stub_chat { { action: action, params: params }.to_json }
  end

  def ask(text, action, token: nil, **params)
    stub_llm(action, params)
    api :post, "/ask", params: { text: text }, token: token
  end

  def propose(days: 3, token: nil)
    ask("belladonna 3 granules 3 times a day", "create_prescription", token: token,
      "remedy_name" => "Belladonna", "granules_per_dose" => 3, "doses_per_day" => 3, "days" => days)
  end

  def choose(choice, token: nil)
    api :post, "/ask/choice", params: { choice: choice }, token: token
  end

  def reply_text
    data["replies"].sole["text"]
  end

  def choices
    data["replies"].sole["choices"].pluck("choice")
  end
end
