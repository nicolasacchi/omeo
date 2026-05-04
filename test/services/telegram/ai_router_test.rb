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

      assert_equal "disabled", captured_body.dig(:thinking, :type)
      assert_equal AiRouter::DEFAULT_MODEL, captured_body[:model]
    ensure
      ENV["AI_ROUTER_THINKING"] = original
      ENV.delete("AI_ROUTER_API_KEY")
    end

    test "create_prescription with members:[a,b] resolves both and stores member_ids array" do
      member_a = @family.family_members.create!(name: "Alice")
      member_b = @family.family_members.create!(name: "Bob")
      remedy = @family.remedies.create!(name: "MultiTestRx", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 200)

      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "MultiTestRx", "potency" => "30", "scale" => "CH",
        "members" => [ "Alice", "Bob" ], "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe MultiTestRx for alice and bob")

      conv = @user.telegram_conversations.active.last
      pending = conv.state_data["pending_prescription"]
      assert_equal [ member_a.id, member_b.id ].sort, pending["member_ids"].sort
      assert_match(/per person × 2 = 54g total/, Thread.current[:_sent].last[:text])
    end

    test "create_prescription falls back to legacy member string" do
      member = @family.family_members.create!(name: "Carla")
      @family.remedies.create!(name: "TestRemedyA", potency: "30", scale: "CH", total_granules: 100, remaining_granules: 100)

      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "TestRemedyA", "potency" => "30", "scale" => "CH",
        "member" => "Carla", "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe for carla")

      conv = @user.telegram_conversations.active.last
      pending = conv.state_data["pending_prescription"]
      assert_equal [ member.id ], pending["member_ids"]
    end

    test "create_prescription replies with available members when one is unresolved" do
      @family.family_members.create!(name: "Davide")
      @family.remedies.create!(name: "TestRemedyB", potency: "30", scale: "CH", total_granules: 100, remaining_granules: 100)

      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "TestRemedyB", "potency" => "30", "scale" => "CH",
        "members" => [ "Davide", "Eleonora" ], "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe for davide and eleonora")

      msg = Thread.current[:_sent].last[:text]
      assert_match(/couldn't find: Eleonora/, msg)
      assert_match(/Davide/, msg)
    end

    test "confirm_prescription rolls back ALL prescriptions when stock insufficient mid-loop" do
      m1 = @family.family_members.create!(name: "Persona1")
      m2 = @family.family_members.create!(name: "Persona2")
      remedy = @family.remedies.create!(name: "TestRemedyC", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 50)

      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [], "pending_prescription" => {
          "remedy_id" => remedy.id, "member_ids" => [ m1.id, m2.id ],
          "granules_per_dose" => 5, "doses_per_day" => 3, "days" => 4,
          "total" => 120, "created_at" => Time.current.iso8601
        } },
        expires_at: 30.minutes.from_now
      )

      before = @family.prescriptions.count
      stub_llm({ "action" => "confirm_prescription", "params" => {} })
      @router.process("confirm")

      assert_equal before, @family.prescriptions.count, "no Rx should persist on rollback"
      remedy.reload
      assert_equal 50, remedy.remaining_granules, "stock must not be partially deducted"
    end

    test "show_remedy with wrong potency lists available potencies" do
      @family.remedies.create!(name: "Wronkofreum", potency: "200", scale: "K", total_granules: 80, remaining_granules: 80)
      stub_llm({ "action" => "show_remedy", "params" => { "name" => "Wronkofreum", "potency" => "30", "scale" => "CH" } })
      @router.process("show Wronkofreum 30CH")
      msg = Thread.current[:_sent].last[:text]
      assert_match(/Available Wronkofreum: 200K/, msg)
    end

    test "show_remedy on unknown name suggests near-matches from family inventory" do
      # Family already has Belladonna via fixtures; ensure it's there for the suggestion path
      assert @family.remedies.where(name: "Belladonna").exists?
      stub_llm({ "action" => "show_remedy", "params" => { "name" => "Belladona" } })
      @router.process("show belladona")
      msg = Thread.current[:_sent].last[:text]
      assert_match(/Did you mean/, msg)
      assert_match(/Belladonna/, msg)
    end

    test "validate_action sanitizes string entries inside arrays" do
      action = { "action" => "create_prescription", "params" => { "members" => [ "Alice<script>", "B" * 300 ] } }
      out = @router.send(:validate_action, action)
      # Sanitization strips < > & but keeps the content between (matching the Hash-string path).
      assert_equal "Alicescript", out["params"]["members"][0]
      refute_includes out["params"]["members"][0], "<"
      assert_equal 200, out["params"]["members"][1].length
    end

    test "reply logs user/action/bytes" do
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      stub_llm({ "action" => "reply", "params" => { "text" => "hi" } })
      @router.process("hello")
      assert_match(/AiRouter reply user=#{@user.id} action=reply bytes=\d+/, io.string)
    ensure
      Rails.logger = original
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
