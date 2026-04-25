require "test_helper"
require "ostruct"

module Telegram
  class AiRouterTest < ActiveSupport::TestCase
    setup do
      @user = users(:sofia) # has telegram_chat_id 12345
      @family = @user.family
      @chat_id = @user.telegram_chat_id
      @router = AiRouter.new(@user, @chat_id)

      @original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      Rails.cache.clear

      Thread.current[:_sent] = []
      TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
      TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
        Thread.current[:_sent] ||= []
        Thread.current[:_sent] << args
      end
    end

    teardown do
      TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
      Rails.cache = @original_cache
      Thread.current[:_sent] = nil
    end

    def stub_llm(action)
      @router.define_singleton_method(:call_llm) { |*_args| action }
    end

    test "show_inventory escapes LIKE wildcards so % does not match all remedies" do
      stub_llm({ "action" => "show_inventory", "params" => { "query" => "%" } })
      @router.process("show me remedies with %")
      msg = Thread.current[:_sent].last[:text]
      assert_match(/No remedies matching/, msg)
    end

    test "rate limit kicks in after 10 calls per user" do
      stub_llm({ "action" => "reply", "params" => { "text" => "hi" } })
      11.times { @router.process("hello") }
      last = Thread.current[:_sent].last[:text]
      assert_match(/slow down/i, last)
    end

    test "unknown LLM action falls through to safe reply" do
      stub_llm({ "action" => "drop_database", "params" => {} })
      @router.process("delete everything")
      msg = Thread.current[:_sent].last[:text]
      assert_match(/can't do that|didn't understand/i, msg)
    end

    test "create_prescription on ambiguous remedy name asks for potency" do
      @family.remedies.create!(name: "TestRemedy", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)
      @family.remedies.create!(name: "TestRemedy", potency: "200", scale: "CH", total_granules: 80, remaining_granules: 80)

      stub_llm({ "action" => "create_prescription", "params" => { "remedy_name" => "TestRemedy", "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3 } })
      @router.process("take testremedy")
      msg = Thread.current[:_sent].last[:text]
      assert_match(/specify potency and scale|Multiple matches/i, msg)
    end

    test "call_llm sends extra_body thinking disabled when AI_ROUTER_THINKING=disabled" do
      original = ENV["AI_ROUTER_THINKING"]
      ENV["AI_ROUTER_THINKING"] = "disabled"
      ENV["AI_ROUTER_API_KEY"] = "test-key"

      captured_body = nil
      fake_response = OpenStruct.new(
        success?: true,
        body: { "choices" => [ { "message" => { "content" => '{"action":"reply","params":{"text":"ok"}}' } } ] }
      )
      fake_conn = Object.new
      fake_conn.define_singleton_method(:post) do |&block|
        req = OpenStruct.new(headers: {}, body: nil)
        block.call(req)
        captured_body = req.body
        fake_response
      end

      Faraday.singleton_class.alias_method :_real_new, :new
      Faraday.singleton_class.define_method(:new) { |*_args, **_kwargs, &_blk| fake_conn }
      begin
        @router.process("hello")
      ensure
        Faraday.singleton_class.alias_method :new, :_real_new
      end

      assert_equal "disabled", captured_body.dig(:extra_body, :thinking, :type)
      assert_equal AiRouter::DEFAULT_MODEL, captured_body[:model]
    ensure
      ENV["AI_ROUTER_THINKING"] = original
      ENV.delete("AI_ROUTER_API_KEY")
    end

    test "build_messages drops assistant role to avoid inventory leakage" do
      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id,
        flow: "ai_chat",
        state: { "messages" => [
          { "role" => "user", "content" => "show inventory" },
          { "role" => "assistant", "content" => "Belladonna 30CH: 65g" }
        ] },
        expires_at: 30.minutes.from_now
      )
      built = @router.send(:build_messages, conv)
      contents = built.map { |m| m[:content] }
      refute contents.any? { |c| c.include?("Belladonna 30CH: 65g") },
             "assistant inventory text must not be re-fed to LLM"
    end
  end
end
