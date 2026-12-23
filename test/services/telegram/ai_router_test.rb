require "test_helper"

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

    test "reply HTML-escapes dynamic remedy names so < > & cannot break Telegram parsing" do
      @family.remedies.create!(name: "Calc & <Phos>", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)
      stub_llm({ "action" => "show_inventory", "params" => {} })
      @router.process("show inventory")
      msg = Thread.current[:_sent].last[:text]
      assert_includes msg, "Calc &amp; &lt;Phos&gt;"
      refute_includes msg, "Calc & <Phos>"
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
      assert_match(/27 per person × 2 = 54 granules in total/, Thread.current[:_sent].last[:text])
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
      remedy = @family.remedies.create!(name: "TestRemedyC", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 100)

      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [], "pending_prescription" => {
          "remedy_id" => remedy.id, "member_ids" => [ m1.id, m2.id ],
          "granules_per_dose" => 5, "doses_per_day" => 3, "days" => 4,
          "stock" => 100, "created_at" => Time.current.iso8601
        } },
        expires_at: 30.minutes.from_now
      )

      before = @family.prescriptions.count
      stub_llm({ "action" => "confirm_prescription", "params" => {} })
      @router.process("confirm")

      assert_equal before, @family.prescriptions.count, "no Rx should persist on rollback"
      remedy.reload
      assert_equal 100, remedy.remaining_granules, "stock must not be partially deducted"
    end

    test "show_remedy with wrong potency lists available potencies" do
      @family.remedies.create!(name: "Wronkofreum", potency: "200", scale: "K", total_granules: 80, remaining_granules: 80)
      stub_llm({ "action" => "show_remedy", "params" => { "name" => "Wronkofreum", "potency" => "30", "scale" => "CH" } })
      @router.process("show Wronkofreum 30CH")
      msg = Thread.current[:_sent].last[:text]
      assert_match(/Available Wronkofreum: 200K/, msg)
    end

    test "show_remedy finds a high potency written as on the label" do
      @family.remedies.create!(name: "Wronkofreum", potency: "MK", scale: "K", total_granules: 80, remaining_granules: 80)
      stub_llm({ "action" => "show_remedy", "params" => { "name" => "Wronkofreum", "potency" => "1M", "scale" => "K" } })
      @router.process("wronkofreum 1mk")
      assert_match(/Wronkofreum MKK/, Thread.current[:_sent].last[:text])
    end

    test "show_remedy on unknown name suggests near-matches from family inventory" do
      stub_llm({ "action" => "show_remedy", "params" => { "name" => "Beladona" } })
      @router.process("show beladona")
      assert_match(/'Beladona'.*Did you mean Belladonna/, Thread.current[:_sent].last[:text])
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

    test "build_messages sends the current message on its own, apart from the ones already handled" do
      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [ "ho comprato un tubo di sulphur", "chi c'è in famiglia?", "grazie!" ].map { |text| { "role" => "user", "content" => text } } },
        expires_at: 30.minutes.from_now
      )

      from_user = @router.send(:build_messages, conv).select { |m| m[:role] == "user" }.map { |m| m[:content] }
      assert_equal 2, from_user.size
      assert_equal "grazie!", from_user.last
      assert_includes from_user.first, "ALREADY handled"
      assert_includes from_user.first, "- ho comprato un tubo di sulphur\n- chi c'è in famiglia?"
      refute_includes from_user.first, "grazie!"
    end

    # --- adjust_inventory / confirm_adjustment ---

    test "adjust_inventory then confirm_adjustment writes one audit row and updates stock" do
      remedy = @family.remedies.create!(name: "AdjustMe", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)

      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "AdjustMe", "potency" => "30", "scale" => "CH",
        "new_granules" => 40, "adjustment_type" => "spillage", "reason" => "spilled half"
      } })
      @router.process("I spilled some AdjustMe")

      pending = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last.state_data["pending_adjustment"]
      assert pending, "adjust_inventory should seed a pending adjustment"
      assert_equal 40, pending["new_granules"]

      before = InventoryAdjustment.count
      stub_llm({ "action" => "confirm_adjustment", "params" => {} })
      @router.process("yes")

      assert_equal before + 1, InventoryAdjustment.count
      assert_equal 40, remedy.reload.remaining_granules
      adj = InventoryAdjustment.order(:id).last
      assert_equal "spillage", adj.adjustment_type
      assert_equal(40 - 60, adj.delta)
    end

    test "confirm_adjustment rejects an expired pending adjustment and writes nothing" do
      remedy = @family.remedies.create!(name: "ExpiredAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [], "pending_adjustment" => {
          "remedy_id" => remedy.id, "new_granules" => 40, "adjustment_type" => "spillage",
          "reason" => "stale", "created_at" => 20.minutes.ago.iso8601
        } },
        expires_at: 30.minutes.from_now
      )

      before = InventoryAdjustment.count
      stub_llm({ "action" => "confirm_adjustment", "params" => {} })
      @router.process("yes")

      assert_equal before, InventoryAdjustment.count, "expired adjustment must not be applied"
      assert_match(/expired/i, Thread.current[:_sent].last[:text])
      assert_equal 60, remedy.reload.remaining_granules
    end

    test "adjust_inventory rejects new_granules exceeding tube capacity before setting pending" do
      remedy = @family.remedies.create!(name: "CapAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "CapAdj", "potency" => "30", "scale" => "CH", "new_granules" => 9999
      } })
      @router.process("set CapAdj to 9999")

      assert_match(/can't exceed tube capacity/i, Thread.current[:_sent].last[:text])
      conv = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last
      assert_nil conv&.state_data&.dig("pending_adjustment")
    end

    test "scan_correction updates the indexed item and skips out-of-bounds indices" do
      session = @family.scan_sessions.create!(user: @user, source: :telegram, status: :pending_review)
      i1 = session.scan_items.create!(remedy_name: "Belladona", potency: "30", scale: "CH")
      i2 = session.scan_items.create!(remedy_name: "Arnica", potency: "200", scale: "K")
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "scan_correction",
        state: { "scan_session_id" => session.id, "messages" => [] },
        expires_at: 30.minutes.from_now
      )

      stub_llm({ "action" => "scan_correction", "params" => { "corrections" => [
        { "index" => 1, "name" => "Sulphur" }, # 1-based -> first item
        { "index" => 99, "name" => "Ghost" }   # out of bounds, must be skipped
      ] } })
      @router.process("fix tube 1 to Sulphur")

      assert_equal "Sulphur", i1.reload.remedy_name
      assert i1.corrected?
      assert_equal "Arnica", i2.reload.remedy_name # untouched by the bad index
      assert_match(/Updated/, Thread.current[:_sent].last[:text])
    end

    test "scan_correction with no active scan conversation replies gracefully" do
      stub_llm({ "action" => "scan_correction", "params" => { "corrections" => [ { "index" => 1, "name" => "Sulphur" } ] } })
      @router.process("change tube 1")
      assert_match(/No active scan to correct/i, Thread.current[:_sent].last[:text])
    end

    test "confirm_prescription rejects an expired pending prescription" do
      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [], "pending_prescription" => {
          "remedy_id" => @family.remedies.first&.id || 1, "member_ids" => [],
          "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3, "total" => 27,
          "created_at" => 20.minutes.ago.iso8601
        } },
        expires_at: 30.minutes.from_now
      )
      stub_llm({ "action" => "confirm_prescription", "params" => {} })
      @router.process("yes")

      assert_match(/expired/i, Thread.current[:_sent].last[:text])
      assert_nil conv.reload.state_data["pending_prescription"]
    end

    test "confirm_prescription claims the pending payload once: an immediate second 'yes' finds nothing pending and creates no second prescription" do
      remedy = @family.remedies.create!(name: "DoubleConfirmRx", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 200)

      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "DoubleConfirmRx", "potency" => "30", "scale" => "CH",
        "members" => [], "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe DoubleConfirmRx")

      stub_llm({ "action" => "confirm_prescription", "params" => {} })
      @router.process("yes")
      assert_equal 1, @family.prescriptions.where(remedy: remedy).count

      @router.process("yes")
      assert_equal 1, @family.prescriptions.where(remedy: remedy).count, "second confirm must not double-create"
      assert_match(/No pending prescription/i, Thread.current[:_sent].last[:text])
    end

    test "confirm_adjustment claims the pending payload once: an immediate second 'yes' finds nothing pending and writes no second audit row" do
      remedy = @family.remedies.create!(name: "DoubleConfirmAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)

      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "DoubleConfirmAdj", "potency" => "30", "scale" => "CH",
        "new_granules" => 40, "adjustment_type" => "spillage"
      } })
      @router.process("I spilled some DoubleConfirmAdj")

      stub_llm({ "action" => "confirm_adjustment", "params" => {} })
      @router.process("yes")
      assert_equal 1, InventoryAdjustment.where(remedy: remedy).count
      assert_equal 40, remedy.reload.remaining_granules

      @router.process("yes")
      assert_equal 1, InventoryAdjustment.where(remedy: remedy).count, "second confirm must not double-adjust"
      assert_equal 40, remedy.reload.remaining_granules
      assert_match(/No pending adjustment/i, Thread.current[:_sent].last[:text])
    end

    # --- L1: pending-state visibility (booleans-only context flags) ---

    test "build_messages appends a booleans-only context flags line, with no inventory data, when a pending prescription exists" do
      remedy = @family.remedies.create!(name: "ContextRemedy", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)
      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [], "pending_prescription" => {
          "remedy_id" => remedy.id, "member_ids" => [], "granules_per_dose" => 3, "doses_per_day" => 3,
          "days" => 3, "total" => 27, "created_at" => Time.current.iso8601
        } },
        expires_at: 30.minutes.from_now
      )

      built = @router.send(:build_messages, conv)

      assert_equal AiRouter::REINFORCEMENT, built.last[:content], "reinforcement must remain the final message"
      flags_msg = built.find { |m| m[:content].start_with?("Context flags:") }
      assert_equal "system", flags_msg[:role]
      assert_match(/\AContext flags: pending_prescription=true, pending_adjustment=false, pending_scan=false\z/, flags_msg[:content])
      refute_includes flags_msg[:content], "ContextRemedy"
      refute_includes flags_msg[:content], "80"
      refute_includes flags_msg[:content], remedy.id.to_s
    end

    test "build_messages context flags reflect pending_adjustment and pending_scan independently" do
      remedy = @family.remedies.create!(name: "FlagAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [], "pending_adjustment" => {
          "remedy_id" => remedy.id, "new_granules" => 40, "adjustment_type" => "spillage", "created_at" => Time.current.iso8601
        } },
        expires_at: 30.minutes.from_now
      )
      session = @family.scan_sessions.create!(user: @user, source: :telegram, status: :pending_review)
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "scan_correction",
        state: { "scan_session_id" => session.id, "messages" => [] },
        expires_at: 30.minutes.from_now
      )

      built = @router.send(:build_messages, conv)
      flags_msg = built.find { |m| m[:content].start_with?("Context flags:") }[:content]
      assert_match(/pending_prescription=false/, flags_msg)
      assert_match(/pending_adjustment=true/, flags_msg)
      assert_match(/pending_scan=true/, flags_msg)
    end

    test "pending_scan is false while the scan session is still processing (nothing to confirm yet)" do
      session = @family.scan_sessions.create!(user: @user, source: :telegram, status: :processing)
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "scan_correction",
        state: { "scan_session_id" => session.id, "messages" => [] },
        expires_at: 30.minutes.from_now
      )
      conv = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat", state: { "messages" => [] }, expires_at: 30.minutes.from_now
      )

      flags_msg = @router.send(:build_messages, conv).find { |m| m[:content].start_with?("Context flags:") }[:content]
      assert_match(/pending_scan=false/, flags_msg)
    end

    # --- L2: adjust_inventory delta semantics (amount / fraction_remaining) ---

    test "adjust_inventory with a negative amount delta computes the absolute new_granules server-side, clamped at 0" do
      remedy = @family.remedies.create!(name: "AmountAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "AmountAdj", "potency" => "30", "scale" => "CH",
        "amount" => -70, "adjustment_type" => "spillage"
      } })
      @router.process("I spilled a lot of AmountAdj")

      pending = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last.state_data["pending_adjustment"]
      assert_equal 0, pending["new_granules"], "60 - 70 must clamp to 0, not go negative"
    end

    test "adjust_inventory with a positive amount delta clamps at tube capacity" do
      remedy = @family.remedies.create!(name: "OverAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "OverAdj", "potency" => "30", "scale" => "CH",
        "amount" => 50, "adjustment_type" => "other"
      } })
      @router.process("found more OverAdj")

      pending = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last.state_data["pending_adjustment"]
      assert_equal 80, pending["new_granules"], "60 + 50 must clamp to the 80 tube capacity"
    end

    test "adjust_inventory with fraction_remaining computes the absolute new_granules from tube capacity" do
      remedy = @family.remedies.create!(name: "FracAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "FracAdj", "potency" => "30", "scale" => "CH",
        "fraction_remaining" => 0.5, "adjustment_type" => "lost_tube"
      } })
      @router.process("il tubo di FracAdj è mezzo pieno")

      pending = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last.state_data["pending_adjustment"]
      assert_equal 40, pending["new_granules"], "80 total x 0.5 = 40"
    end

    test "adjust_inventory without any amount asks for clarification instead of defaulting to zero" do
      @family.remedies.create!(name: "NoDeltaAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "NoDeltaAdj", "potency" => "30", "scale" => "CH", "adjustment_type" => "other"
      } })
      @router.process("something changed with NoDeltaAdj")

      assert_match(/how much changed/i, Thread.current[:_sent].last[:text])
      conv = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last
      assert_nil conv&.state_data&.dig("pending_adjustment")
    end

    # --- L5: cancel_pending (text path) ---

    test "cancel_pending clears both pending prescription and adjustment; a following yes finds nothing to confirm" do
      remedy = @family.remedies.create!(name: "CancelRx", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 200)
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "ai_chat",
        state: { "messages" => [],
          "pending_prescription" => {
            "remedy_id" => remedy.id, "member_ids" => [], "granules_per_dose" => 3, "doses_per_day" => 3,
            "days" => 3, "total" => 27, "created_at" => Time.current.iso8601
          },
          "pending_adjustment" => {
            "remedy_id" => remedy.id, "new_granules" => 100, "adjustment_type" => "spillage", "created_at" => Time.current.iso8601
          } },
        expires_at: 30.minutes.from_now
      )

      stub_llm({ "action" => "cancel_pending", "params" => {} })
      @router.process("no")
      assert_match(/Cancelled/i, Thread.current[:_sent].last[:text])

      conv = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last
      assert_nil conv.state_data["pending_prescription"]
      assert_nil conv.state_data["pending_adjustment"]

      stub_llm({ "action" => "confirm_prescription", "params" => {} })
      @router.process("yes")
      assert_match(/No pending prescription/i, Thread.current[:_sent].last[:text])
      assert_equal 0, @family.prescriptions.where(remedy: remedy).count

      stub_llm({ "action" => "confirm_adjustment", "params" => {} })
      @router.process("yes")
      assert_match(/No pending adjustment/i, Thread.current[:_sent].last[:text])
      assert_equal 200, remedy.reload.remaining_granules
    end

    # --- L9: nested Array-of-Hash sanitization ---

    test "validate_action sanitizes string values nested inside array-of-hash params (scan_correction.corrections)" do
      action = { "action" => "scan_correction", "params" => { "corrections" => [
        { "index" => 1, "name" => "Belladonna<script>", "potency" => "30&", "scale" => "CH" },
        { "index" => 2, "name" => "B" * 300 }
      ] } }
      out = @router.send(:validate_action, action)
      corrections = out["params"]["corrections"]

      assert_equal "Belladonnascript", corrections[0]["name"]
      refute_includes corrections[0]["name"], "<"
      assert_equal "30", corrections[0]["potency"]
      assert_equal 1, corrections[0]["index"], "non-string values (Integer index) pass through untouched"
      assert_equal 200, corrections[1]["name"].length
    end

    test "scan_correction dispatch applies to sanitized nested correction names" do
      session = @family.scan_sessions.create!(user: @user, source: :telegram, status: :pending_review)
      item = session.scan_items.create!(remedy_name: "Placeholder", potency: "30", scale: "CH")
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "scan_correction",
        state: { "scan_session_id" => session.id, "messages" => [] },
        expires_at: 30.minutes.from_now
      )

      stub_llm({ "action" => "scan_correction", "params" => { "corrections" => [
        { "index" => 1, "name" => "Qwertyium<b>", "potency" => "30", "scale" => "CH" }
      ] } })
      @router.process("fix tube 1")

      assert_equal "Qwertyiumb", item.reload.remedy_name
    end

    # --- record_dose ---

    test "record_dose creates a telegram-sourced taken DoseEvent for the matching active prescription" do
      rx = prescriptions(:active_belladonna)
      before = DoseEvent.count

      stub_llm({ "action" => "record_dose", "params" => { "remedy_name" => "Belladonna", "status" => "taken" } })
      @router.process("ho preso la belladonna")

      assert_equal before + 1, DoseEvent.count
      event = DoseEvent.last
      assert_equal rx, event.prescription
      assert event.taken?
      assert_equal "telegram", event.source
      assert_equal @user, event.user
      msg = Thread.current[:_sent].last[:text]
      assert_match(/Logged as taken/i, msg)
      assert_match(/Belladonna/, msg)
    end

    test "record_dose records a skipped dose when status is skipped" do
      stub_llm({ "action" => "record_dose", "params" => { "remedy_name" => "Belladonna", "status" => "skipped" } })
      @router.process("ho saltato la belladonna oggi")

      assert DoseEvent.last.skipped?
      assert_match(/Logged as skipped/i, Thread.current[:_sent].last[:text])
    end

    test "record_dose defaults to taken status when status param is omitted" do
      stub_llm({ "action" => "record_dose", "params" => { "remedy_name" => "Belladonna" } })
      @router.process("presa la belladonna")

      assert DoseEvent.last.taken?
    end

    test "record_dose without a remedy_name falls back to the single active prescription in the family" do
      before = DoseEvent.count
      stub_llm({ "action" => "record_dose", "params" => { "status" => "taken" } })
      @router.process("preso")

      assert_equal before + 1, DoseEvent.count
      assert_equal prescriptions(:active_belladonna), DoseEvent.last.prescription
    end

    test "record_dose is a no-op with a helpful reply when no matching active prescription exists" do
      before = DoseEvent.count
      stub_llm({ "action" => "record_dose", "params" => { "remedy_name" => "Nonexistentia", "status" => "taken" } })
      @router.process("took the nonexistentia")

      assert_equal before, DoseEvent.count
      assert_match(/No active prescription found for 'Nonexistentia'/i, Thread.current[:_sent].last[:text])
    end

    test "record_dose asks which prescription when multiple active prescriptions match the remedy" do
      @family.prescriptions.create!(
        remedy: remedies(:belladonna), user: @user, family_member: family_members(:sofia_member),
        granules_per_dose: 3, doses_per_day: 3, days: 3
      )
      before = DoseEvent.count

      stub_llm({ "action" => "record_dose", "params" => { "remedy_name" => "Belladonna", "status" => "taken" } })
      @router.process("ho preso la belladonna")

      assert_equal before, DoseEvent.count, "ambiguous match must not guess which prescription"
      msg = Thread.current[:_sent].last[:text]
      assert_match(/Which prescription/i, msg)
      assert_match(/Marco/, msg)
      assert_match(/Sofia/, msg)
    end

    test "show_inventory caps the listing and notes the remainder" do
      45.times { |i| @family.remedies.create!(name: "Remedy#{format('%03d', i)}", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80) }
      stub_llm({ "action" => "show_inventory", "params" => {} })
      @router.process("show inventory")

      msg = Thread.current[:_sent].last[:text]
      rendered = msg.lines.count { |l| l =~ %r{\d+/\d+ granules \(\d+%\)} }
      assert_equal AiRouter::MAX_INVENTORY_LINES, rendered, "body must be capped at MAX_INVENTORY_LINES rows"
      assert_match(/more/i, msg)
    end

    # --- I18n: per-user reply locale ---

    test "a user with locale it receives an Italian reply" do
      @user.update!(locale: "it")
      router = AiRouter.new(@user, @chat_id)
      router.define_singleton_method(:call_llm) { |*_args| { "action" => "cancel_pending", "params" => {} } }

      router.process("annulla")

      assert_equal "Annullato.", Thread.current[:_sent].last[:text]
    end

    test "a user with the default locale en still receives an English reply" do
      stub_llm({ "action" => "cancel_pending", "params" => {} })
      @router.process("cancel")

      assert_equal "Cancelled.", Thread.current[:_sent].last[:text]
    end

    test "an unrecognized locale on the user row falls back to English rather than raising" do
      @user.update_column(:locale, "xx") # bypass the en/it inclusion validation to simulate stale data
      router = AiRouter.new(@user, @chat_id)
      router.define_singleton_method(:call_llm) { |*_args| { "action" => "cancel_pending", "params" => {} } }

      router.process("cancel")

      assert_equal "Cancelled.", Thread.current[:_sent].last[:text]
    end

    # --- Inline keyboards on pending-confirmation summaries ---

    test "create_prescription pending summary attaches a localized confirm/cancel inline keyboard" do
      @family.remedies.create!(name: "KeyboardRx", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 200)
      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "KeyboardRx", "potency" => "30", "scale" => "CH",
        "members" => [], "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe KeyboardRx")

      markup = Thread.current[:_sent].last[:reply_markup]
      assert markup, "pending prescription summary must carry an inline keyboard"
      buttons = markup[:inline_keyboard].flatten
      id = ai_chat_state["pending_prescription"]["id"]
      assert_equal [ "confirm_prescription:#{id}", "cancel_prescription:#{id}" ], buttons.map { |b| b[:callback_data] }
      assert_equal [ "✅ Confirm", "❌ Cancel" ], buttons.map { |b| b[:text] }
    end

    test "adjust_inventory pending summary attaches a confirm/cancel inline keyboard" do
      @family.remedies.create!(name: "KeyboardAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "KeyboardAdj", "potency" => "30", "scale" => "CH",
        "new_granules" => 40, "adjustment_type" => "spillage"
      } })
      @router.process("spilled some KeyboardAdj")

      id = ai_chat_state["pending_adjustment"]["id"]
      assert_equal [ "confirm_adjustment:#{id}", "cancel_adjustment:#{id}" ], last_buttons
    end

    test "scan_correction re-prompt attaches buttons naming the corrected scan" do
      session = @family.scan_sessions.create!(user: @user, source: :telegram, status: :pending_review)
      session.scan_items.create!(remedy_name: "Belladona", potency: "30", scale: "CH")
      @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "scan_correction",
        state: { "scan_session_id" => session.id, "messages" => [] },
        expires_at: 30.minutes.from_now
      )

      stub_llm({ "action" => "scan_correction", "params" => { "corrections" => [ { "index" => 1, "name" => "Belladonna" } ] } })
      @router.process("fix tube 1 to Belladonna")

      markup = Thread.current[:_sent].last[:reply_markup]
      buttons = markup[:inline_keyboard].flatten
      assert_equal [ "scan:add:#{session.id}", "scan:cancel:#{session.id}" ], buttons.map { |b| b[:callback_data] }
    end

    # --- Inline-keyboard callback dispatch (bypasses the LLM) ---

    test "dispatch_callback! rejects an action outside the whitelist without sending anything" do
      before = Thread.current[:_sent].size
      refute @router.dispatch_callback!("drop_everything")
      assert_equal before, Thread.current[:_sent].size
    end

    test "dispatch_callback! confirm_prescription executes once; a second callback is a safe no-op" do
      remedy = @family.remedies.create!(name: "CallbackRx", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 200)
      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "CallbackRx", "potency" => "30", "scale" => "CH",
        "members" => [], "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe CallbackRx")

      confirm = last_buttons.first
      assert @router.dispatch_callback!(confirm)
      assert_equal 1, @family.prescriptions.where(remedy: remedy).count

      assert @router.dispatch_callback!(confirm)
      assert_equal 1, @family.prescriptions.where(remedy: remedy).count, "second callback must not double-create"
      assert_match(/already answered/, Thread.current[:_sent].last[:text])
    end

    test "dispatch_callback! cancel_prescription clears the pending prescription without creating it" do
      remedy = @family.remedies.create!(name: "CancelRxCB", potency: "30", scale: "CH", total_granules: 200, remaining_granules: 200)
      stub_llm({ "action" => "create_prescription", "params" => {
        "remedy_name" => "CancelRxCB", "potency" => "30", "scale" => "CH",
        "members" => [], "granules_per_dose" => 3, "doses_per_day" => 3, "days" => 3
      } })
      @router.process("prescribe CancelRxCB")

      assert @router.dispatch_callback!(last_buttons.last)

      conv = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last
      assert_nil conv.state_data["pending_prescription"]
      assert_equal 0, @family.prescriptions.where(remedy: remedy).count
      assert_match(/Cancelled/i, Thread.current[:_sent].last[:text])
    end

    test "dispatch_callback! confirm_adjustment executes once; a second callback is a safe no-op" do
      remedy = @family.remedies.create!(name: "CallbackAdj", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "CallbackAdj", "potency" => "30", "scale" => "CH",
        "new_granules" => 40, "adjustment_type" => "spillage"
      } })
      @router.process("spilled some CallbackAdj")

      before = InventoryAdjustment.count
      confirm = last_buttons.first
      assert @router.dispatch_callback!(confirm)
      assert_equal before + 1, InventoryAdjustment.count
      assert_equal 40, remedy.reload.remaining_granules

      assert @router.dispatch_callback!(confirm)
      assert_equal before + 1, InventoryAdjustment.count, "second callback must not double-adjust"
      assert_equal 40, remedy.reload.remaining_granules
      assert_match(/already answered/, Thread.current[:_sent].last[:text])
    end

    test "dispatch_callback! cancel_adjustment clears the pending adjustment without touching stock" do
      remedy = @family.remedies.create!(name: "CancelAdjCB", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 60)
      stub_llm({ "action" => "adjust_inventory", "params" => {
        "remedy_name" => "CancelAdjCB", "potency" => "30", "scale" => "CH",
        "new_granules" => 40, "adjustment_type" => "spillage"
      } })
      @router.process("spilled some CancelAdjCB")

      conv = @user.telegram_conversations.where(flow: "ai_chat").order(:id).last
      assert conv.state_data["pending_adjustment"], "must have a pending adjustment before cancelling"

      before = InventoryAdjustment.count
      assert @router.dispatch_callback!(last_buttons.last)

      assert_nil conv.reload.state_data["pending_adjustment"]
      assert_equal before, InventoryAdjustment.count, "cancel must not write an audit row"
      assert_equal 60, remedy.reload.remaining_granules, "cancel must not mutate stock"
      assert_match(/Cancelled/i, Thread.current[:_sent].last[:text])
    end

    # --- Proposals and their buttons ---

    test "confirming under an older message neither executes nor drops the newer proposal" do
      ask("adjust_inventory", "remedy_name" => "Belladonna", "amount" => -5)
      older = last_buttons
      ask("adjust_inventory", "remedy_name" => "Nux Vomica", "amount" => -2)

      assert_no_difference -> { InventoryAdjustment.count } do
        older.each do |button|
          assert @router.dispatch_callback!(button)
          assert_match(/expired/, last_message[:text])
        end
      end

      ask("confirm_adjustment")
      assert_equal 10, remedies(:nux_vomica).reload.remaining_granules
      assert_equal 65, remedies(:belladonna).reload.remaining_granules
    end

    test "buttons sent before proposals had an id answer expired and change nothing" do
      ask("adjust_inventory", "remedy_name" => "Belladonna", "amount" => -5)

      %w[confirm_adjustment cancel_adjustment confirm_prescription cancel_prescription].each do |button|
        assert @router.dispatch_callback!(button)
        assert_match(/expired/, last_message[:text])
      end
      assert_equal 65, remedies(:belladonna).reload.remaining_granules
      assert ai_chat_state["pending_adjustment"]
    end

    test "a typed yes can only mean the newest proposal, whatever its kind" do
      prescribe
      ask("adjust_inventory", "remedy_name" => "Belladonna", "amount" => -5)

      assert_no_difference -> { Prescription.count } do
        assert_match(/No pending prescription/, ask("confirm_prescription"))
      end
      ask("confirm_adjustment")
      assert_equal 60, remedies(:belladonna).reload.remaining_granules
    end

    test "a stock change is proposed again when the stock moved in between" do
      ask("adjust_inventory", "remedy_name" => "Belladonna", "amount" => -5)
      remedies(:belladonna).update!(remaining_granules: 40)

      assert_no_difference -> { InventoryAdjustment.count } do
        assert_match(/stock has changed.*40 → 35 granules/m, ask("confirm_adjustment"))
      end
      assert_equal 40, remedies(:belladonna).reload.remaining_granules

      @router.dispatch_callback!(last_buttons.first)
      assert_equal 35, remedies(:belladonna).reload.remaining_granules
    end

    test "new tubes and prescriptions are proposed again too when the stock moved" do
      ask("add_tube", "remedy_name" => "Belladonna", "granules" => 80, "tubes" => 2)
      remedies(:belladonna).update!(remaining_granules: 40)
      assert_match(/40 → 200 granules/, ask("confirm_adjustment"))
      assert_equal 40, remedies(:belladonna).reload.remaining_granules

      prescribe("reminder_times" => [ "08:00" ])
      remedies(:belladonna).update!(remaining_granules: 30)
      assert_no_difference -> { Prescription.count } do
        assert_match(%r{stock has changed.*Remaining after: 26/80.*08:00}m, ask("confirm_prescription"))
      end
      assert_difference(-> { Prescription.count }, 1) { ask("confirm_prescription") }
    end

    test "a prescription for two is not created for one when the other left the family" do
      other = @family.family_members.create!(name: "Giulia")
      prescribe("members" => [ "Marco", "Giulia" ])
      other.destroy!

      assert_no_difference -> { Prescription.count } do
        assert_match(/Not everyone is in the family/, ask("confirm_prescription"))
      end
    end

    # --- Remedies whose name contains another one's ---

    test "sulphur never means Hepar Sulphuris, the only one in stock" do
      hepar = @family.remedies.create!(name: "Hepar Sulphuris Calcareum", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)
      @family.prescriptions.create!(remedy: hepar, user: @user, granules_per_dose: 1, doses_per_day: 1, days: 3)
      before = hepar.reload.attributes

      assert_no_difference -> { DoseEvent.count } do
        %w[add_tube finish_remedy set_location add_to_shopping_list create_prescription adjust_inventory show_remedy record_dose].each do |action|
          text = ask(action, "remedy_name" => "sulphur", "name" => "sulphur", "location" => "drawer", "amount" => -5)
          refute_match(/Hepar/, text, action)
        end
      end
      assert_nil ai_chat_state["pending_adjustment"]
      assert_nil ai_chat_state["pending_prescription"]
      assert_equal before, hepar.reload.attributes
    end

    test "Sulphur can be chosen when Hepar Sulphuris is in stock as well" do
      [ "Hepar Sulphuris Calcareum", "Sulphur" ].each do |name|
        @family.remedies.create!(name: name, potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)
      end

      ask("set_location", "remedy_name" => "sulphur", "location" => "drawer")
      assert_equal [ "Sulphur" ], @family.remedies.where(location: "drawer").pluck(:name)
    end

    # --- Finished remedies ---

    test "a finished remedy goes to zero after the confirmation and is on the shopping list" do
      remedy = remedies(:belladonna)
      prescriptions(:active_belladonna).completed!
      assert_match(/65 → 0 granules/, ask("finish_remedy", "remedy_name" => "Belladonna"))
      assert_equal 65, remedy.reload.remaining_granules

      assert_match(/on the shopping list/, ask("confirm_adjustment"))
      assert_equal [ 80, 0 ], remedy.reload.slice(:total_granules, :remaining_granules).values
      assert_includes @family.remedies.to_restock(20), remedy
      assert_equal(-65, remedy.inventory_adjustments.finished.sole.delta)

      assert_match(/already finished/, ask("finish_remedy", "remedy_name" => "Belladonna"))
    end

    test "a finished remedy that won't be bought again leaves the shopping list" do
      remedy = remedies(:nux_vomica)
      assert_match(/won't be on the shopping list/i, ask("finish_remedy", "remedy_name" => "Nux Vomica", "buy_again" => "false"))
      ask("confirm_adjustment")

      assert_equal [ 0, 0 ], remedy.reload.slice(:total_granules, :remaining_granules).values
      refute_includes @family.remedies.to_restock(20), remedy
      assert_equal 1, remedy.prescriptions.count
    end

    test "a remedy with a running course can't be finished, bought again or not, even at zero" do
      [ 65, 0 ].each do |stock|
        remedies(:belladonna).update!(remaining_granules: stock)
        [ true, false ].each do |buy_again|
          assert_match(/Cancel it in the web app first/, ask("finish_remedy", "remedy_name" => "Belladonna", "buy_again" => buy_again))
          assert_nil ai_chat_state["pending_adjustment"]
        end
      end
    end

    test "a course started after the proposal still stops finishing the remedy" do
      ask("finish_remedy", "remedy_name" => "Nux Vomica")
      course_for_sofia(remedies(:nux_vomica))

      assert_match(/Cancel it in the web app first/, ask("confirm_adjustment"))
      assert_equal 12, remedies(:nux_vomica).reload.remaining_granules
    end

    # --- Fractions ---

    test "losing half counts from what is left, a half full tube from its capacity" do
      remedies(:nux_vomica).update!(remaining_granules: 20)

      assert_match(/20 → 10 granules/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_lost" => 0.5))
      assert_match(/20 → 40 granules/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_remaining" => 0.5))
      assert_match(/20 → 0 granules/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_lost" => 3))
    end

    test "losing half of a tube with granules booked for a course leaves what half full would" do
      remedies(:nux_vomica).update!(remaining_granules: 50)
      @family.prescriptions.create!(remedy: remedies(:nux_vomica), user: @user, granules_per_dose: 5, doses_per_day: 2, days: 3)

      assert_match(/50 → 10 granules/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_lost" => 0.5))
      assert_match(/50 → 10 granules/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_remaining" => 0.5))
      assert_match(/A course still uses/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_lost" => 0.9))
      assert_match(/A course still uses/, ask("adjust_inventory", "remedy_name" => "Nux Vomica", "fraction_remaining" => 0.1))
    end

    # --- Which course a dose belongs to ---

    def course_for_sofia(remedy = remedies(:belladonna))
      @family.prescriptions.create!(remedy: remedy, user: @user, family_member: family_members(:sofia_member),
        granules_per_dose: 3, doses_per_day: 3, days: 3)
    end

    test "record_dose is logged for the named person" do
      rx = course_for_sofia

      assert_match(/for Sofia/, ask("record_dose", "remedy_name" => "Belladonna", "member" => "sofia"))
      assert_equal 1, rx.dose_events.count
      assert_equal 0, prescriptions(:active_belladonna).dose_events.count
    end

    test "record_dose is logged for the stated dilution" do
      other = @family.remedies.create!(name: "Belladonna", potency: "200", scale: "K", total_granules: 80, remaining_granules: 80)
      rx = course_for_sofia(other)

      ask("record_dose", "remedy_name" => "Belladonna", "potency" => "200", "scale" => "K")
      assert_equal 1, rx.dose_events.count

      assert_no_difference -> { DoseEvent.count } do
        assert_match(/'Belladonna 9CH'/, ask("record_dose", "remedy_name" => "Belladonna", "potency" => "9", "scale" => "CH"))
      end
    end

    test "record_dose for somebody unknown logs nothing and names the members" do
      assert_no_difference -> { DoseEvent.count } do
        assert_match(/couldn't find: Luigi.*Marco/, ask("record_dose", "remedy_name" => "Belladonna", "member" => "Luigi"))
      end
    end

    test "the question which course is answered by one button, once" do
      rx = course_for_sofia
      ask("record_dose", "remedy_name" => "Belladonna", "status" => "skipped")
      assert_equal [ "Belladonna 30CH (Marco)", "Belladonna 30CH (Sofia)" ].sort,
        last_message[:reply_markup][:inline_keyboard].flatten.pluck(:text).sort
      button = last_buttons.find { |data| data.end_with?(":#{rx.id}") }

      assert_difference -> { DoseEvent.count }, 1 do
        assert @router.dispatch_callback!(button)
        assert_match(/Logged as skipped: Belladonna 30CH for Sofia/, last_message[:text])
        assert @router.dispatch_callback!(button)
        assert_match(/already answered/, last_message[:text])
      end
      assert rx.dose_events.sole.skipped?
    end

    test "the question which course can't be answered with another family's, or too late" do
      foreign = Prescription.create!(family: families(:bianchi), remedy: remedies(:bianchi_arnica), user: users(:luigi),
        granules_per_dose: 3, doses_per_day: 1, days: 3)
      rx = course_for_sofia
      ask("record_dose", "remedy_name" => "Belladonna")
      id = ai_chat_state["pending_choice"]["id"]

      assert_no_difference -> { DoseEvent.count } do
        @router.dispatch_callback!("pick:#{id}:#{foreign.id}")
        travel 11.minutes
        @router.dispatch_callback!("pick:#{id}:#{rx.id}")
      end
      assert_match(/expired/, last_message[:text])
    end

    test "a dose that answered a reminder comes with the buttons to correct it" do
      travel_to Time.zone.local(2026, 12, 22, 12, 0) do
        reminder = prescriptions(:active_belladonna).reminders.create!(scheduled_at: 5.minutes.ago, delivered_at: 5.minutes.ago)
        ask("record_dose", "remedy_name" => "Belladonna")

        assert reminder.reload.dose_event.taken?
        assert_equal [ "dose:taken:#{reminder.id}", "dose:skipped:#{reminder.id}" ], last_buttons
      end
    end

    # --- Unclear tubes ---

    def confirmed_scan_with(*items)
      session, conversation = pending_scan_with(*items)
      conversation.destroy!
      session.confirmed!
      session
    end

    test "show_unclear_tubes lists what is known of each, and no other family's" do
      assert_match(/no unclear tubes/, ask("show_unclear_tubes"))

      scan_sessions(:bianchi_scan).scan_items.create!(remedy_name: "Zincum", unclear: true)
      confirmed_scan_with({ remedy_name: "Natrum", potency: nil, brand: "Boiron", note: "blue cap" }, { remedy_name: "Aurum Fictum" })

      text = ask("show_unclear_tubes")
      assert_match(/1 tube to identify/, text)
      assert_match(/^- Natrum \? CH \(Boiron\) — blue cap$/, text)
      refute_match(/Zincum|Aurum/, text)
    end

    test "identify_tube puts a tube of a confirmed scan into the stock and tells the new level" do
      scan = confirmed_scan_with({ remedy_name: "Bryonia", potency: nil, scale: nil }, { remedy_name: "Sepia", potency: nil })

      text = ask("identify_tube", "name" => "bryonia", "potency" => "15", "scale" => "CH")

      assert_match(%r{Bryonia 15CH: added 50 granules.*50/50 granules}m, text)
      assert_equal 50, @family.remedies.find_by!(name: "Bryonia", potency: "15", scale: "CH").remaining_granules
      assert_equal [ "Sepia" ], scan.reload.unclear_items.pluck(:remedy_name)
    end

    test "identify_tube finds a tube by the full name of what its label shows only in part" do
      scan = confirmed_scan_with({ remedy_name: "Natrum", potency: nil, scale: nil }, { remedy_name: "Sepia", potency: nil })

      assert_match(/Natrum Muriaticum 200K: added/, ask("identify_tube", "name" => "Natrum Muriaticum", "potency" => "200", "scale" => "K"))
      assert @family.remedies.exists?(name: "Natrum Muriaticum", potency: "200", scale: "K")
      assert_equal [ "Sepia" ], scan.reload.unclear_items.pluck(:remedy_name)
    end

    test "identify_tube finds a tube with a full name by a part of it, and keeps the full name" do
      confirmed_scan_with({ remedy_name: "Natrum Muriaticum", potency: nil, scale: nil }, { remedy_name: "Nux Vomica", potency: nil, scale: nil })

      ask("identify_tube", "name" => "natrum", "potency" => "200", "scale" => "K")
      ask("identify_tube", "name" => "vomica", "potency" => "30", "scale" => "CH")

      assert @family.remedies.exists?(name: "Natrum Muriaticum", potency: "200", scale: "K")
      assert @family.remedies.exists?(name: "Nux Vomica", potency: "30", scale: "CH")
    end

    test "identify_tube asks when one label shows the full name and another one a part of it" do
      scan = confirmed_scan_with({ remedy_name: "Natrum", potency: nil }, { remedy_name: "Natrum Muriaticum", potency: nil }, { remedy_name: "Natrum Carbonicum", potency: nil })
      fragment, full, = scan.scan_items.order(:id).to_a

      assert_no_difference -> { @family.remedies.count } do
        ask("identify_tube", "name" => "Natrum Muriaticum", "potency" => "200", "scale" => "K")
      end
      assert_equal [ fragment.id, full.id ], last_buttons.map { |data| data[/\d+\z/].to_i }

      @router.dispatch_callback!(last_buttons.first)
      assert_equal [ "Natrum Muriaticum", "200", "K" ], fragment.reload.slice(:remedy_name, :potency, :scale).values
      assert full.reload.unclear?
    end

    test "identify_tube asks for what it does not know instead of guessing" do
      scan = confirmed_scan_with({ remedy_name: "Natrum", potency: nil })

      assert_no_difference -> { @family.remedies.count } do
        assert_match(/full name, potency and scale/, ask("identify_tube", "name" => "natrum", "potency" => "30", "scale" => "CH"))
        assert_match(/full name, potency and scale/, ask("identify_tube", "name" => "Natrum Muriaticum"))
      end
      assert scan.scan_items.sole.unclear?
    end

    test "identify_tube in a scan under review leaves adding it to the confirm" do
      session, = pending_scan_with({ remedy_name: "Bryonia", potency: nil })

      assert_no_difference -> { @family.remedies.count } do
        assert_match(/Bryonia 15CH.*when you confirm/, ask("identify_tube", "name" => "Bryonia", "potency" => "15", "scale" => "CH"))
      end
      refute session.scan_items.sole.unclear?
      assert_includes last_buttons, "scan:add:#{session.id}"
    end

    test "identify_tube asks which one when several fit, and a button completes it once" do
      scan = confirmed_scan_with({ remedy_name: "Bryonia", potency: nil, note: "blue cap" }, { remedy_name: "Bryonia", potency: nil }, { remedy_name: "Sepia", potency: nil })
      first, second, = scan.scan_items.order(:id).to_a

      assert_match(/Which tube/, ask("identify_tube", "name" => "Bryonia", "potency" => "15", "scale" => "CH"))
      assert_equal [ first.id, second.id ], last_buttons.map { |data| data[/\d+\z/].to_i }

      button = last_buttons.first
      2.times { @router.dispatch_callback!(button) }
      assert_match(/already answered/, last_message[:text])
      assert_equal 50, @family.remedies.find_by!(name: "Bryonia", potency: "15").remaining_granules
      refute first.reload.unclear?
      assert second.reload.unclear?
    end

    test "identify_tube with a name on no tube offers the nameless ones first and never guesses" do
      scan = confirmed_scan_with({ remedy_name: "Hepar Sulphuris Calcareum", potency: nil }, { remedy_name: "?", potency: nil })

      assert_no_difference -> { @family.remedies.count } do
        assert_match(/None of the unclear tubes is called 'Sulphur'/, ask("identify_tube", "name" => "Sulphur", "potency" => "30", "scale" => "CH"))
      end
      nameless = scan.scan_items.find_by!(remedy_name: "?")
      assert last_buttons.first.end_with?(":#{nameless.id}")

      @router.dispatch_callback!(last_buttons.first)
      assert @family.remedies.exists?(name: "Sulphur", potency: "30", scale: "CH")
    end

    test "a tube of another family can't be identified" do
      foreign = scan_sessions(:bianchi_scan).scan_items.create!(remedy_name: "Bryonia", unclear: true)
      confirmed_scan_with({ remedy_name: "Sepia", potency: nil })

      ask("identify_tube", "name" => "Bryonia", "potency" => "15", "scale" => "CH")
      refute(last_buttons.any? { |data| data.end_with?(":#{foreign.id}") })
      @router.dispatch_callback!("pick:#{ai_chat_state["pending_choice"]["id"]}:#{foreign.id}")

      assert foreign.reload.unclear?
    end

    # --- Several photos ---

    test "typed corrections go to the newest photo in review and say which one it is" do
      older, = pending_scan_with({ remedy_name: "Aurum Fictum" })
      newer, = pending_scan_with({ remedy_name: "Zincum Fictum" })
      processing, = pending_scan_with
      processing.processing!

      text = ask("scan_correction", "corrections" => [ { "index" => 1, "potency" => "9", "scale" => "CH" } ])
      assert_match(/\A📷 Photo 2 of today\n/, text)
      assert_equal "9", newer.scan_items.sole.potency
      assert_equal "30", older.scan_items.sole.potency

      assert_match(/Photo 2 of today/, ask("confirm_scan"))
      assert newer.reload.confirmed?
      assert_match(/Photo 1 of today/, ask("cancel_pending"))
      assert older.reload.cancelled?
    end

    # --- Italian ---

    test "Italian answers have no English labels, dates or abbreviated granules" do
      @user.update!(locale: "it")
      @router = AiRouter.new(@user, @chat_id)

      text = ask("adjust_inventory", "remedy_name" => "Belladonna", "amount" => -5, "adjustment_type" => "lost_tube")
      assert_match(/65 → 60 granuli \(-5\)\nMotivo: Tubo perso/, text)

      prescriptions(:active_belladonna).update!(created_at: Time.zone.local(2026, 12, 22, 12))
      assert_match(%r{^22/12/2026 \| Belladonna 30CH per Marco \| 3 granuli, .*\[Attiva\]$}, ask("show_history"))
      assert_match(%r{Belladonna 30CH: 65/80 granuli}, ask("show_inventory"))
    end

    # --- Logging ---

    test "the model's answer is logged by its action only" do
      client = Object.new
      def client.chat(_messages) = '{"action":"show_remedy","params":{"name":"Belladonna"}}'
      @router.instance_variable_set(:@llm_client, client)
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)

      @router.process("quanta belladonna ho?")

      assert_match(/action: show_remedy$/, io.string)
      refute_match(/params/, io.string)
    ensure
      Rails.logger = original
    end

    # --- Scan confirmation by text ---

    def last_buttons
      last_message[:reply_markup][:inline_keyboard].flatten.pluck(:callback_data)
    end

    def pending_scan_with(*items)
      session = @family.scan_sessions.create!(user: @user, source: :telegram, status: :pending_review)
      items.each { |attrs| session.scan_items.create!(estimated_granules: 50, scale: "CH", potency: "30", **attrs) }
      conversation = @user.telegram_conversations.create!(
        chat_id: @chat_id, flow: "scan_correction", scan_session: session,
        state: { "scan_session_id" => session.id, "messages" => [] },
        expires_at: 30.minutes.from_now
      )
      [ session, conversation ]
    end

    def last_message
      Thread.current[:_sent].last
    end

    def ask(action, params = {})
      stub_llm({ "action" => action, "params" => params })
      @router.process("message")
      last_message[:text]
    end

    def ai_chat_state
      @user.telegram_conversations.where(flow: "ai_chat").order(:id).last.state_data
    end

    test "confirm_scan merges a scan of new remedies once and reports how many were merged" do
      session, = pending_scan_with({ remedy_name: "Zincum Fictum" }, { remedy_name: "Aurum Fictum" })

      assert_difference -> { @family.remedies.count }, 2 do
        assert_match(/2 tubes added/, ask("confirm_scan"))
      end
      assert session.reload.confirmed?

      assert_no_difference -> { @family.remedies.sum(:remaining_granules) } do
        ask("confirm_scan")
      end
    end

    test "confirm_scan with remedies already in inventory merges nothing and offers the choice" do
      session, conversation = pending_scan_with({ remedy_name: "Belladonna" }, { remedy_name: "Zincum Fictum" })

      assert_no_difference [ -> { @family.remedies.count }, -> { @family.remedies.sum(:remaining_granules) } ] do
        assert_match(/1 of the 2 scanned remedies are already in your inventory/, ask("confirm_scan"))
      end

      assert session.reload.pending_review?
      assert TelegramConversation.exists?(conversation.id), "the scan must stay open for the button press"
      assert_equal [ "scan:new:#{session.id}", "scan:add:#{session.id}", "scan:cancel:#{session.id}" ],
        last_message[:reply_markup][:inline_keyboard].flatten.map { |b| b[:callback_data] }
    end

    test "confirm_scan while the photo is still processing keeps the conversation for the results" do
      session, conversation = pending_scan_with
      session.processing!

      assert_match(/still analyzing/, ask("confirm_scan"))
      assert TelegramConversation.exists?(conversation.id)
    end

    test "confirm_scan never touches another family's scan" do
      _, conversation = pending_scan_with
      conversation.update_state!("scan_session_id" => scan_sessions(:bianchi_scan).id)

      assert_match(/No active scan/, ask("confirm_scan"))
      assert scan_sessions(:bianchi_scan).reload.pending_review?
    end

    test "scan_correction does not edit a scan that was already confirmed" do
      session, = pending_scan_with({ remedy_name: "Zincum Fictum" })
      session.confirmed!

      ask("scan_correction", "corrections" => [ { "index" => 1, "name" => "Sulphur" } ])
      assert_equal "Zincum Fictum", session.scan_items.first.remedy_name
    end

    test "scan_correction completes an unclear tube by its number, which then can be added" do
      session, = pending_scan_with({ remedy_name: "Aurum Fictum" }, { remedy_name: "Zincum Fictum", potency: nil, scale: nil }, { remedy_name: "Ferrum Fictum" })

      ask("scan_correction", "corrections" => [ { "index" => 2, "potency" => "200", "scale" => "K" } ])

      item = session.scan_items.order(:id).second
      assert_equal [ "Zincum Fictum", "200", "K", false ], [ item.remedy_name, item.potency, item.scale, item.unclear ]
      assert_match(/^2\. Zincum Fictum 200K$/, last_message[:text])
      assert_includes last_message[:reply_markup][:inline_keyboard].flatten.pluck(:text), "➕ Add all (3)"
    end

    test "scan_correction with an unusable potency changes nothing and names the tube" do
      session, = pending_scan_with({ remedy_name: "Aurum Fictum" }, { remedy_name: "Zincum Fictum", potency: nil, scale: nil })

      text = ask("scan_correction", "corrections" => [ { "index" => 2, "potency" => "abc", "scale" => "CH" } ])

      assert_match(/couldn't use the correction for number 2/, text)
      assert_match(/1 tube is unclear.*^2\. Zincum Fictum \? \?$/m, text)
      assert session.scan_items.order(:id).second.unclear?
    end

    test "scan_correction settles a doubtful name, but a tube named ? stays unclear until it has one" do
      session, = pending_scan_with({ remedy_name: "Vomica", unclear: true }, { remedy_name: "?", potency: nil, scale: nil })

      ask("scan_correction", "corrections" => [ { "index" => 1, "name" => "Nux Vomica" }, { "index" => 2, "potency" => "30", "scale" => "CH" } ])

      doubtful, nameless = session.scan_items.order(:id).to_a
      assert_equal [ "Nux Vomica", false ], [ doubtful.remedy_name, doubtful.unclear ]
      assert_equal [ "?", "30", true ], [ nameless.remedy_name, nameless.potency, nameless.unclear ]
    end

    test "scan_correction does not promise to add anything while every tube is unclear" do
      pending_scan_with({ remedy_name: "Aurum Fictum", potency: nil, scale: nil }, { remedy_name: "Zincum Fictum", potency: nil })

      text = ask("scan_correction", "corrections" => [ { "index" => 1, "scale" => "CH" } ])

      assert_match(/Nothing can be added yet/, text)
      assert_match(/^1\. Aurum Fictum \? CH$/, text)
      refute_match(/Say 'confirm'/, text)
    end

    test "confirm_scan adds the clear tubes and says how many stayed out" do
      session, = pending_scan_with({ remedy_name: "Aurum Fictum" }, { remedy_name: "Zincum Fictum", potency: nil })

      assert_difference -> { @family.remedies.count }, 1 do
        text = ask("confirm_scan")
        assert_match(/1 tube added/, text)
        assert_match(/1 unclear tube was not added/, text)
      end
      assert session.reload.confirmed?
    end

    test "confirm_scan counts only the clear tubes when some are already in inventory" do
      pending_scan_with({ remedy_name: "Belladonna" }, { remedy_name: "Aurum Fictum" }, { remedy_name: "Belladonna", scale: nil })

      assert_match(/1 of the 2 scanned remedies/, ask("confirm_scan"))
      assert_equal [ "🆕 Add only the new ones (1)", "➕ Add all (2)", "❌ Discard" ],
        last_message[:reply_markup][:inline_keyboard].flatten.pluck(:text)
    end

    test "scan buttons are not router callbacks" do
      refute @router.dispatch_callback!("confirm_scan")
      refute @router.dispatch_callback!("cancel_scan")
    end

    test "cancel_pending drops the pending adjustment first and the scan only when nothing else is pending" do
      session, conversation = pending_scan_with({ remedy_name: "Zincum Fictum" })
      ask("adjust_inventory", "remedy_name" => "Belladonna", "amount" => -5)

      assert_equal "Cancelled.", ask("cancel_pending")
      assert_nil ai_chat_state["pending_adjustment"]
      assert session.reload.pending_review?

      assert_match(/Scan discarded/, ask("cancel_pending"))
      assert session.reload.cancelled?
      refute TelegramConversation.exists?(conversation.id)
    end

    test "cancel_pending leaves an already confirmed scan confirmed" do
      session, = pending_scan_with({ remedy_name: "Zincum Fictum" })
      session.confirmed!

      assert_equal "Cancelled.", ask("cancel_pending")
      assert session.reload.confirmed?
    end

    # --- Reminders from chat ---

    def prescribe(extra = {})
      ask("create_prescription", {
        "remedy_name" => "Belladonna", "granules_per_dose" => 1, "doses_per_day" => 2, "days" => 2
      }.merge(extra))
    end

    test "requested reminder times are summarized, then scheduled on confirm" do
      travel_to Time.zone.local(2026, 12, 22, 12, 0) do
        summary = prescribe("reminder_times" => [ "20:00", "8:00", "25:00", "alle 9", "08:00" ])
        assert_match(/Reminders at: 08:00, 20:00$/, summary)

        assert_match(/remind you at: 08:00, 20:00/, ask("confirm_prescription"))

        rx = @family.prescriptions.order(:id).last
        assert rx.reminders_enabled?
        assert_equal %w[08:00 20:00], rx.reminder_times
        assert_equal [ "22 20:00", "23 08:00", "23 20:00", "24 08:00" ],
          rx.reminders.order(:scheduled_at).map { |r| r.scheduled_at.strftime("%d %H:%M") }
      end
    end

    test "reminders without a valid time fall back to the defaults for the daily doses" do
      prescribe("reminders" => true, "reminder_times" => [ "24:00", "8" ])
      assert_equal %w[08:00 20:00], ai_chat_state["pending_prescription"]["reminder_times"]
    end

    test "a prescription without a reminder request gets no reminders" do
      refute_match(/remind/i, prescribe("reminders" => false, "reminder_times" => []))

      assert_no_difference -> { Reminder.count } do
        refute_match(/remind/i, ask("confirm_prescription"))
      end
      refute @family.prescriptions.order(:id).last.reminders_enabled?
    end

    # --- Shopping list ---

    test "add_to_shopping_list puts a well-stocked remedy on the list next to the low ones" do
      refute_match(/Belladonna/, ask("show_shopping_list"))

      assert_match(/Belladonna 30CH added/, ask("add_to_shopping_list", "remedy_name" => "Belladonna"))

      list = ask("show_shopping_list")
      assert_match(%r{Belladonna 30CH: 65/80 granules}, list)
      assert_match(%r{Nux Vomica 200K: 12/80 granules}, list)
    end

    test "show_shopping_list says so when there is nothing to buy" do
      remedies(:nux_vomica).update!(remaining_granules: 80)
      assert_match(/Nothing to buy/, ask("show_shopping_list"))
    end

    # --- New tubes ---

    test "add_tube changes stock only after confirm, and only once" do
      remedy = remedies(:belladonna)
      remedy.update!(restock_requested_at: Time.current)

      assert_match(/65 → 145 granules/, ask("add_tube", "remedy_name" => "Belladonna"))
      assert_equal [ 80, 65 ], remedy.reload.slice(:total_granules, :remaining_granules).values

      assert_match(%r{145/160 granules \(\+80\)}, ask("confirm_adjustment"))
      assert_equal [ 160, 145 ], remedy.reload.slice(:total_granules, :remaining_granules).values
      assert_nil remedy.restock_requested_at

      assert_match(/No pending adjustment/, ask("confirm_adjustment"))
      assert_equal 145, remedy.reload.remaining_granules
    end

    test "add_tube multiplies the stated granules by the tubes and caps the total" do
      ask("add_tube", "remedy_name" => "Belladonna", "granules" => "100", "tubes" => 3)
      assert_equal 300, ai_chat_state["pending_adjustment"]["granules"]

      ask("add_tube", "remedy_name" => "Belladonna", "granules" => 1500, "tubes" => 5)
      assert_equal 2000, ai_chat_state["pending_adjustment"]["granules"]
    end

    test "add_tube for a remedy not in inventory points to a photo or the web app" do
      assert_match(/send me a photo/, ask("add_tube", "remedy_name" => "Zincum Fictum"))
      assert_nil ai_chat_state["pending_adjustment"]
    end

    # --- Location and expiry ---

    test "set_location is stored and shown by show_remedy" do
      assert_match(/is now in: travel kit/, ask("set_location", "remedy_name" => "Belladonna", "location" => " travel  kit "))
      assert_equal "travel kit", remedies(:belladonna).reload.location
      assert_match(/📍 travel kit/, ask("show_remedy", "name" => "Belladonna"))
    end

    test "set_location without a place asks for it and keeps the current one" do
      remedies(:belladonna).update!(location: "drawer")
      assert_match(/Where do you keep/, ask("set_location", "remedy_name" => "Belladonna", "location" => " "))
      assert_equal "drawer", remedies(:belladonna).reload.location
    end

    test "show_remedy distinguishes an expired remedy from one that will expire" do
      remedies(:belladonna).update!(expires_on: Date.current + 1.year)
      remedies(:nux_vomica).update!(expires_on: Date.current - 1.day)

      assert_match(/Expires on/, ask("show_remedy", "name" => "Belladonna"))
      assert_match(/Expired on/, ask("show_remedy", "name" => "Nux Vomica"))
    end

    test "another family's remedy is never reachable" do
      foreign = remedies(:bianchi_arnica)
      before = foreign.attributes

      %w[add_tube finish_remedy set_location add_to_shopping_list create_prescription adjust_inventory].each do |action|
        text = ask(action, "remedy_name" => foreign.name, "potency" => "9", "scale" => "CH", "location" => "drawer", "amount" => -5)
        assert_match(/not found in inventory/, text, action)
      end
      assert_match(/No 'Arnica Montana' found/, ask("show_remedy", "name" => foreign.name))

      # Even a pending payload that names a foreign id must not reach it.
      @user.telegram_conversations.where(flow: "ai_chat").order(:id).last.update_state!(
        "pending_adjustment" => {
          "remedy_id" => foreign.id, "stock" => 80, "kind" => "tube", "tube_size" => 80, "granules" => 80, "created_at" => Time.current.iso8601
        }
      )
      assert_match(/no longer available/, ask("confirm_adjustment"))
      assert_equal before, foreign.reload.attributes
    end

    # --- parse_action ---

    test "a JSON action wrapped in prose or a late code fence is still executed" do
      json = '{"action":"show_remedy","params":{"name":"Belladonna"}}'
      [ json, "```json\n#{json}\n```", "Sure, here it is:\n```json\n#{json}\n```\nAnything else?", "Ecco: #{json} fatto." ].each do |content|
        assert_equal JSON.parse(json), @router.send(:parse_action, content)
      end
    end

    test "a JSON action with a repeated key and a comment is still executed" do
      content = '{"action":"reply","action":"show_remedy", /* stock question */ "params":{"name":"Belladonna"}}'
      assert_equal({ "action" => "show_remedy", "params" => { "name" => "Belladonna" } }, @router.send(:parse_action, content))
    end

    test "unparseable model output is never echoed to the user" do
      [ "SECRET prompt text", "SECRET {not json}", '["SECRET"]' ].each do |content|
        action = @router.send(:parse_action, content)
        assert_equal "reply", action["action"]
        refute_match(/SECRET/, action["params"]["text"])
      end
    end
  end
end
